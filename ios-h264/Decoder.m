#import "Decoder.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <stdatomic.h>

// The framework exists on this firmware with a private header. These ARMv7
// declarations match the ABI exercised by the iOS 6 decoder probe.
typedef struct OpaqueVTDecompressionSession *VTSession;
typedef void (*VTFrameCallback)(void *, void *, OSStatus, uint32_t, CVImageBufferRef, CMTime, CMTime);
typedef struct { VTFrameCallback callback; void *context; } VTCallback;
extern OSStatus VTDecompressionSessionCreate(CFAllocatorRef, CMVideoFormatDescriptionRef, CFDictionaryRef,
                                               CFDictionaryRef, const VTCallback *, VTSession *);
extern OSStatus VTDecompressionSessionDecodeFrame(VTSession, CMSampleBufferRef, uint32_t, void *, uint32_t *);
extern OSStatus VTDecompressionSessionWaitForAsynchronousFrames(VTSession);
extern void VTDecompressionSessionInvalidate(VTSession);
extern OSStatus VTSessionCopyProperty(VTSession, CFStringRef, CFAllocatorRef, CFTypeRef *);
extern const CFStringRef kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder;
extern const CFStringRef kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder;

@interface H264Decoder ()
- (void)outputBuffer:(CVPixelBufferRef)buffer status:(OSStatus)status presentationTime:(CMTime)time region:(CGRect)region;
@end

typedef struct { CMTime time; CGRect region; } FrameContext;

static void onPicture(void *ref, void *frameRef, OSStatus status, uint32_t flags, CVImageBufferRef buffer,
                      CMTime pts, CMTime duration) {
    const FrameContext *frame = frameRef;
    if (frame) [(H264Decoder *)ref outputBuffer:buffer status:status presentationTime:frame->time region:frame->region];
}

@implementation H264Decoder {
    id<H264DecoderOutput> _output;
    CMVideoFormatDescriptionRef _format;
    VTSession _session;
    BOOL _reportedHardware;
    atomic_bool _outputOK;
}

- (id)initWithConfiguration:(NSData *)avcc width:(int)width height:(int)height
                     output:(id<H264DecoderOutput>)output {
    self = [super init];
    if (!self) return nil;
    _output = output;

    const uint8_t *bytes = avcc.bytes;
    if (avcc.length < 7 || bytes[0] != 1 || (bytes[4] & 3) != 3 ||
        width < 64 || width > 1024 || height < 64 || height > 768 || (width | height) & 1) {
        [self release];
        return nil;
    }
    NSDictionary *atoms = [NSDictionary dictionaryWithObject:avcc forKey:@"avcC"];
    NSDictionary *extensions = [NSDictionary dictionaryWithObject:atoms
                                                          forKey:(id)kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms];
    OSStatus result = CMVideoFormatDescriptionCreate(kCFAllocatorDefault, kCMVideoCodecType_H264,
        width, height, (CFDictionaryRef)extensions, &_format);
    if (result != noErr) {
        NSLog(@"H264 format error %d", (int)result);
        [self release];
        return nil;
    }
    NSDictionary *image = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithUnsignedInt:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange], (id)kCVPixelBufferPixelFormatTypeKey,
        [NSDictionary dictionary], (id)kCVPixelBufferIOSurfacePropertiesKey, nil];
    NSDictionary *hardware = [NSDictionary dictionaryWithObject:@YES
                                forKey:(id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder];
    VTCallback callback = { onPicture, self };
    OSStatus strict = VTDecompressionSessionCreate(kCFAllocatorDefault, _format, (CFDictionaryRef)hardware,
                                                  (CFDictionaryRef)image, &callback, &_session);
    result = strict;
    if (strict != noErr) {
        result = VTDecompressionSessionCreate(kCFAllocatorDefault, _format, NULL,
                                              (CFDictionaryRef)image, &callback, &_session);
    }
    NSLog(@"H264 decoder %dx%d strict=%d automatic=%d", width, height, (int)strict, (int)result);
    if (result != noErr) { [self release]; return nil; }
    return self;
}

- (void)dealloc {
    if (_session) {
        VTDecompressionSessionWaitForAsynchronousFrames(_session);
        VTDecompressionSessionInvalidate(_session);
        CFRelease(_session);
    }
    if (_format) CFRelease(_format);
    [super dealloc];
}

- (void)outputBuffer:(CVPixelBufferRef)buffer status:(OSStatus)status presentationTime:(CMTime)time region:(CGRect)region {
    if (status || !buffer) return;
    atomic_store(&_outputOK, true);
    [_output decoder:self didDecode:buffer presentationTime:time region:region];
}

- (BOOL)decode:(NSData *)frame sequence:(uint32_t)sequence presentationTime:(CMTime)time
    keyframe:(BOOL)keyframe region:(CGRect)region {
    size_t size = frame.length;
    CMBlockBufferRef block = NULL;
    CMSampleBufferRef sample = NULL;
    OSStatus result = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, size, kCFAllocatorDefault,
                                                         NULL, 0, size, 0, &block);
    if (result == noErr) result = CMBlockBufferReplaceDataBytes(frame.bytes, block, 0, size);
    CMSampleTimingInfo timing = { kCMTimeInvalid, CMTimeMake(sequence, 60), kCMTimeInvalid };
    if (result == noErr) result = CMSampleBufferCreate(kCFAllocatorDefault, block, true, NULL, NULL,
                                                       _format, 1, 1, &timing, 1, &size, &sample);
    if (block) CFRelease(block);
    if (result != noErr) return NO;

    if (!keyframe) {
        CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
        if (attachments && CFArrayGetCount(attachments))
            CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0),
                                 kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
    }
    atomic_store(&_outputOK, false);
    // The callback runs before the wait returns. Keep capture timing and
    // coordinates separate from the decoder's sequence clock.
    FrameContext context = {time, region};
    result = VTDecompressionSessionDecodeFrame(_session, sample, 0, &context, NULL);
    if (result == noErr) result = VTDecompressionSessionWaitForAsynchronousFrames(_session);
    CFRelease(sample);
    BOOL produced = atomic_load(&_outputOK);
    if (produced && !_reportedHardware) {
        _reportedHardware = YES;
        CFTypeRef value = NULL;
        OSStatus query = VTSessionCopyProperty(_session, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                                               kCFAllocatorDefault, &value);
        NSLog(@"H264 hardware property %d %@", (int)query, value ? (id)value : @"unavailable");
        if (value) CFRelease(value);
    }
    return result == noErr && produced;
}
@end
