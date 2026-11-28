#import <CoreVideo/CoreVideo.h>
#import <GLKit/GLKit.h>

@interface VideoView : GLKView
@property (nonatomic, readonly) CGSize videoSize;
- (BOOL)displayVideo:(CVPixelBufferRef)buffer;
- (CGRect)videoRect;
@end
