#import <Foundation/Foundation.h>

@interface H264Channel : NSObject
- (id)initWithKey:(NSData *)key clientNonce:(NSString *)client serverNonce:(NSString *)server;
- (NSData *)seal:(uint8_t)type bytes:(const void *)bytes length:(uint32_t)length;
- (NSData *)open:(NSData *)record type:(uint8_t *)type;
@end

BOOL H264Hex(NSString *text, NSUInteger length);
