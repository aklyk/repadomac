#import <CoreVideo/CoreVideo.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@class H264Decoder;

@protocol H264DecoderOutput <NSObject>
- (void)decoder:(H264Decoder *)decoder didDecode:(CVPixelBufferRef)buffer
    presentationTime:(CMTime)time region:(CGRect)region;
@end

@interface H264Decoder : NSObject
- (id)initWithConfiguration:(NSData *)avcc width:(int)width height:(int)height
                     output:(id<H264DecoderOutput>)output;
- (BOOL)decode:(NSData *)frame sequence:(uint32_t)sequence presentationTime:(CMTime)time
    keyframe:(BOOL)keyframe region:(CGRect)region;
@end
