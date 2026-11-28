#import <CoreVideo/CoreVideo.h>
#import <GLKit/GLKit.h>

@interface VideoView : GLKView
- (BOOL)displayVideo:(CVPixelBufferRef)buffer;
- (CGRect)videoRect;
@end
