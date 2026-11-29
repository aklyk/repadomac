#import <Foundation/Foundation.h>

enum { StreamAudioRate = 24000, StreamAudioMaxFrames = 4096 };

@interface StreamAudio : NSObject
// Start and stop on the main thread. The receiver enqueues PCM on its own queue.
- (void)setPlaying:(BOOL)playing bufferDuration:(NSTimeInterval)duration;
- (void)enqueuePCM:(const void *)pcm frames:(unsigned)frames timestamp:(uint32_t)timestamp;
- (NSTimeInterval)presentationTime:(uint32_t)timestamp;
@end
