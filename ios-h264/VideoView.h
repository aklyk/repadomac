#import <CoreVideo/CoreVideo.h>
#import <GLKit/GLKit.h>

@interface VideoView : GLKView
@property (nonatomic, readonly) CGSize videoSize;
@property (nonatomic) CGRect sourceRegion;
- (BOOL)displayVideo:(CVPixelBufferRef)buffer region:(CGRect)region;
- (CGRect)videoRect;
@end
