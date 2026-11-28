#import "Channel.h"
#import "IPSCrypto.h"
#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonHMAC.h>
#import <Security/Security.h>
#import <libkern/OSByteOrder.h>

BOOL H264Hex(NSString *text, NSUInteger length) {
    if (text.length != length) return NO;
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [text characterAtIndex:i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return NO;
    }
    return YES;
}

static NSData *derive(NSData *key, NSString *label, NSString *client, NSString *server) {
    NSString *tag = [@"ips-h264/2/" stringByAppendingString:label];
    return IPSDataFromHex(IPSProof(key, tag, client, server));
}

static void mac(NSData *key, uint64_t counter, const void *record, NSUInteger length, uint8_t *out) {
    uint64_t big = OSSwapHostToBigInt64(counter);
    CCHmacContext ctx;
    CCHmacInit(&ctx, kCCHmacAlgSHA256, key.bytes, key.length);
    CCHmacUpdate(&ctx, &big, sizeof(big));
    CCHmacUpdate(&ctx, record, length);
    CCHmacFinal(&ctx, out);
}

@implementation H264Channel {
    NSData *_sendKey, *_receiveKey, *_sendMAC, *_receiveMAC;
    uint64_t _outgoing, _incoming;
}

- (id)initWithKey:(NSData *)key clientNonce:(NSString *)client serverNonce:(NSString *)server {
    self = [super init];
    if (self) {
        _sendKey = [derive(key, @"ipad-aes", client, server) retain];
        _receiveKey = [derive(key, @"mac-aes", client, server) retain];
        _sendMAC = [derive(key, @"ipad-mac", client, server) retain];
        _receiveMAC = [derive(key, @"mac-mac", client, server) retain];
    }
    return self;
}

- (void)dealloc {
    [_sendKey release];
    [_receiveKey release];
    [_sendMAC release];
    [_receiveMAC release];
    [super dealloc];
}

- (NSData *)seal:(uint8_t)type bytes:(const void *)bytes length:(uint32_t)length {
    NSMutableData *plain = [NSMutableData dataWithBytes:&type length:1];
    if (length) [plain appendBytes:bytes length:length];
    NSMutableData *record = [NSMutableData dataWithLength:16 + plain.length + 16 + 32];
    uint8_t *out = record.mutableBytes;
    if (SecRandomCopyBytes(kSecRandomDefault, 16, out) != errSecSuccess) return nil;
    size_t written = 0;
    if (CCCrypt(kCCEncrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding, _sendKey.bytes, _sendKey.length,
        out, plain.bytes, plain.length, out + 16, plain.length + 16, &written) != kCCSuccess) return nil;
    mac(_sendMAC, _outgoing++, out, 16 + written, out + 16 + written);
    record.length = 16 + written + 32;
    return record;
}

- (NSData *)open:(NSData *)record type:(uint8_t *)type {
    NSUInteger length = record.length;
    if (length < 64 || (length % 16)) return nil;
    const uint8_t *bytes = record.bytes;
    uint8_t expected[CC_SHA256_DIGEST_LENGTH], diff = 0;
    mac(_receiveMAC, _incoming, bytes, length - sizeof(expected), expected);
    for (NSUInteger i = 0; i < sizeof(expected); i++) diff |= expected[i] ^ bytes[length - sizeof(expected) + i];
    if (diff) return nil;
    size_t written = 0, encrypted = length - 16 - sizeof(expected);
    NSMutableData *plain = [NSMutableData dataWithLength:encrypted];
    if (CCCrypt(kCCDecrypt, kCCAlgorithmAES128, kCCOptionPKCS7Padding, _receiveKey.bytes, _receiveKey.length,
        bytes, bytes + 16, encrypted, plain.mutableBytes, encrypted, &written) != kCCSuccess || !written) return nil;
    _incoming++;
    plain.length = written;
    *type = ((const uint8_t *)plain.bytes)[0];
    return [plain subdataWithRange:NSMakeRange(1, written - 1)];
}
@end
