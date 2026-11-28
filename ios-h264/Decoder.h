#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

@class H264Decoder;

@protocol H264DecoderOutput <NSObject>
- (void)decoder:(H264Decoder *)decoder didDecode:(CVPixelBufferRef)buffer;
@end

@interface H264Decoder : NSObject
- (id)initWithConfiguration:(NSData *)avcc width:(int)width height:(int)height
                     output:(id<H264DecoderOutput>)output;
- (BOOL)decode:(NSData *)frame sequence:(uint32_t)sequence keyframe:(BOOL)keyframe;
@end
