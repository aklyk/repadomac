#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import "Decoder.h"
#import "VideoView.h"
#import <arpa/inet.h>
#import <errno.h>
#import <netinet/tcp.h>
#import <sys/socket.h>
#import <unistd.h>

static const uint16_t USBPort = 19777;
enum { PictureQueueDepth = 3 };

static BOOL readAll(int fd, void *buffer, size_t count) {
    uint8_t *p = buffer;
    while (count) {
        ssize_t n = recv(fd, p, count, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        p += n;
        count -= n;
    }
    return YES;
}

static BOOL writeAll(int fd, const void *buffer, size_t count) {
    const uint8_t *p = buffer;
    while (count) {
        ssize_t n = send(fd, p, count, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        p += n;
        count -= n;
    }
    return YES;
}

static uint32_t read32(const uint8_t *bytes) {
    uint32_t value;
    memcpy(&value, bytes, 4);
    return ntohl(value);
}

static void put16(uint8_t *bytes, uint16_t value) {
    value = htons(value);
    memcpy(bytes, &value, 2);
}

@interface Viewer : UIViewController <H264DecoderOutput, UIGestureRecognizerDelegate>
@end

@implementation Viewer {
    VideoView *_video;
    UILabel *_label;
    NSLock *_socketLock;
    NSLock *_frameLock;
    dispatch_queue_t _input;
    int _socket;
    unsigned _epoch;
    CVPixelBufferRef _pictures[PictureQueueDepth];
    unsigned _firstPicture, _pictureCount;
    CFAbsoluteTime _firstArrival;
    BOOL _primed;
    unsigned _received, _decoded, _shown, _dropped, _errors, _refreshes;
    double _drawTotal;
#if IPS_H264_TOUCH_PROBE
    BOOL _probeScheduled;
#endif
    CFAbsoluteTime _statsTime;
    double _decodeTotal;
    CADisplayLink *_displayLink;
    BOOL _mouseDown;
    CGPoint _lastDown;
    CGPoint _lastPan;
    CGFloat _lastScale;
}

- (void)loadView {
    _video = [[VideoView alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    self.view = _video;
    [_video release];

    _label = [[[UILabel alloc] initWithFrame:CGRectMake(20, 25, 550, 50)] autorelease];
    _label.text = @"iPadScreen H.264 — Connect USB and start the Mac host";
    _label.backgroundColor = [UIColor clearColor];
    _label.textColor = [UIColor whiteColor];
    _label.font = [UIFont systemFontOfSize:17];
    [_video addSubview:_label];

    UITapGestureRecognizer *tap = [[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tap:)] autorelease];
    UIPanGestureRecognizer *drag = [[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)] autorelease];
    drag.minimumNumberOfTouches = drag.maximumNumberOfTouches = 1;
    UIPanGestureRecognizer *pan = [[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)] autorelease];
    pan.minimumNumberOfTouches = pan.maximumNumberOfTouches = 2;
    UIPinchGestureRecognizer *pinch = [[[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(pinch:)] autorelease];
    UILongPressGestureRecognizer *hold = [[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(hold:)] autorelease];
    [tap requireGestureRecognizerToFail:hold];
    for (UIGestureRecognizer *r in [NSArray arrayWithObjects:tap, drag, pan, pinch, hold, nil]) {
        r.delegate = self;
        [_video addGestureRecognizer:r];
    }

    _socket = -1;
    _socketLock = [[NSLock alloc] init];
    _frameLock = [[NSLock alloc] init];
    _input = dispatch_queue_create("ipadscreen.h264.input", DISPATCH_QUEUE_SERIAL);
    _statsTime = CFAbsoluteTimeGetCurrent();
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(drawFrame:)];
    [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(inactive:)
        name:UIApplicationWillResignActiveNotification object:nil];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        [self listenUSB];
    });
}

- (BOOL)shouldAutorotate { return YES; }
- (NSUInteger)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }

- (void)inactive:(NSNotification *)note {
    [self releaseTouch];
}

- (void)listenUSB {
    @autoreleasepool {
        int listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        struct sockaddr_in address = {0};
        address.sin_len = sizeof(address);
        address.sin_family = AF_INET;
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        address.sin_port = htons(USBPort);
        int on = 1;
        if (listener >= 0) setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &on, sizeof(on));
        if (listener < 0 || bind(listener, (struct sockaddr *)&address, sizeof(address)) || listen(listener, 2)) {
            int failure = errno;
            if (listener >= 0) close(listener);
            dispatch_async(dispatch_get_main_queue(), ^{ _label.text = [NSString stringWithFormat:@"USB listener error %d", failure]; });
            return;
        }
        NSLog(@"H264 USB viewer listening on loopback port %u", USBPort);
        for (;;) {
            int fd = accept(listener, NULL, NULL);
            if (fd < 0) {
                if (errno == EINTR) continue;
                close(listener);
                return;
            }
            @autoreleasepool {
                setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof(on));
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
                struct timeval timeout = {0, 200000};
                setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
                [_socketLock lock];
                _socket = fd;
                _epoch++;
                [_socketLock unlock];

                uint8_t version = 1;
                [self send:'I' bytes:&version length:1 epoch:0];
                [self receiveFrames:fd];
                [_socketLock lock];
                _socket = -1;
                _epoch++;
                close(fd);
                [_socketLock unlock];
                dispatch_async(dispatch_get_main_queue(), ^{
                    _mouseDown = NO;
                    _label.hidden = NO;
                });
            }
        }
    }
}

- (void)receiveFrames:(int)fd {
    H264Decoder *decoder = nil;
    BOOL needKeyframe = YES;
    uint8_t header[5];
    while (readAll(fd, header, sizeof(header))) {
        @autoreleasepool {
            uint32_t size = read32(header + 1);
            if (size == 0 || size > 1000005) break;
            NSMutableData *payload = [NSMutableData dataWithLength:size];
            if (!readAll(fd, payload.mutableBytes, size)) break;
            const uint8_t *bytes = payload.bytes;
            if (header[0] == 'H' && size >= 11 && size <= 1024) {
                [decoder release];
                decoder = [[H264Decoder alloc] initWithConfiguration:[payload subdataWithRange:NSMakeRange(4, size - 4)]
                    width:(bytes[0] << 8) | bytes[1] height:(bytes[2] << 8) | bytes[3] output:self];
                if (!decoder) break;
                needKeyframe = YES;
            } else if (header[0] == 'V' && size > 5 && decoder) {
                uint32_t sequence = read32(bytes);
                BOOL keyframe = (bytes[4] & 1) != 0;
                CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
                BOOL tried = !needKeyframe || keyframe;
                BOOL success = tried && [decoder decode:[payload subdataWithRange:NSMakeRange(5, size - 5)]
                                                 sequence:sequence keyframe:keyframe];
                [_frameLock lock];
                _received++;
                if (tried) _decodeTotal += (CFAbsoluteTimeGetCurrent() - start);
                if (tried && !success) _errors++;
                [_frameLock unlock];
                if (!success && (!needKeyframe || keyframe)) [self send:'K' bytes:NULL length:0 epoch:0];
                needKeyframe = !success;
                uint32_t ack = htonl(sequence);
                [self send:'A' bytes:&ack length:sizeof(ack) epoch:0];
            } else {
                break;
            }
        }
    }
    [decoder release];
    [_frameLock lock];
    while (_pictureCount) CVPixelBufferRelease([self takePicture]);
    _primed = NO;
    [_frameLock unlock];
}

- (void)decoder:(H264Decoder *)decoder didDecode:(CVPixelBufferRef)buffer {
    [_frameLock lock];
    if (_pictureCount == PictureQueueDepth) {
        CVPixelBufferRelease([self takePicture]);
        _dropped++;
    }
    if (!_pictureCount) _firstArrival = CFAbsoluteTimeGetCurrent();
    _pictures[(_firstPicture + _pictureCount++) % PictureQueueDepth] = CVPixelBufferRetain(buffer);
    _decoded++;
    [_frameLock unlock];
}

// Called with _frameLock held.
- (CVPixelBufferRef)takePicture {
    CVPixelBufferRef picture = _pictures[_firstPicture];
    _firstPicture = (_firstPicture + 1) % PictureQueueDepth;
    _pictureCount--;
    return picture;
}

- (void)drawFrame:(CADisplayLink *)link {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    _refreshes++;
    [_frameLock lock];
    CVPixelBufferRef buffer = NULL;
    if (!_pictureCount) {
        _primed = NO;
    } else if (_primed || _pictureCount > 1 || now - _firstArrival >= 0.024) {
        _primed = YES;
        buffer = [self takePicture];
    }
    [_frameLock unlock];
    if (buffer) {
        if ([_video displayVideo:buffer]) {
            _shown++;
            _drawTotal += CFAbsoluteTimeGetCurrent() - now;
            _label.hidden = YES;
#if IPS_H264_TOUCH_PROBE
            if (!_probeScheduled) {
                _probeScheduled = YES;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                    [self runTouchProbe];
                });
            }
#endif
        }
        CVPixelBufferRelease(buffer);
    }
    double elapsed = now - _statsTime;
    if (elapsed < 1) return;
    [_frameLock lock];
    unsigned rx = _received, dec = _decoded, drop = _dropped, errs = _errors;
    double ms = (dec + errs) ? _decodeTotal * 1000 / (dec + errs) : 0;
    _received = _decoded = _dropped = _errors = 0;
    _decodeTotal = 0;
    [_frameLock unlock];
    NSString *stats = [NSString stringWithFormat:@"rx %.1f decode %.1f draw %.1f skip %u errors %u decode_ms %.1f vsync %.1f draw_ms %.1f",
        rx / elapsed, dec / elapsed, _shown / elapsed, drop, errs, ms, _refreshes / elapsed,
        _shown ? _drawTotal * 1000 / _shown : 0];
    [self enqueue:'S' data:[stats dataUsingEncoding:NSASCIIStringEncoding]];
    _shown = _refreshes = 0;
    _drawTotal = 0;
    _statsTime = now;
}

// Both the receiver and the gesture queue write complete messages under the same lock.
- (void)send:(uint8_t)type bytes:(const void *)bytes length:(uint32_t)length epoch:(unsigned)epoch {
    uint32_t encoded = htonl(length);
    uint8_t message[261] = {type};
    if (length > sizeof(message) - 5) return;
    memcpy(message + 1, &encoded, 4);
    if (length) memcpy(message + 5, bytes, length);
    [_socketLock lock];
    if (_socket >= 0 && (epoch == 0 || _epoch == epoch) && !writeAll(_socket, message, 5 + length))
        shutdown(_socket, SHUT_RDWR);
    [_socketLock unlock];
}

- (void)enqueue:(uint8_t)type data:(NSData *)data {
    [_socketLock lock];
    unsigned epoch = _epoch;
    BOOL available = _socket >= 0;
    [_socketLock unlock];
    if (available) dispatch_async(_input, ^{ [self send:type bytes:data.bytes length:(uint32_t)data.length epoch:epoch]; });
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)r shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    UIPanGestureRecognizer *pan = [r isKindOfClass:[UIPanGestureRecognizer class]] ? (id)r :
        ([other isKindOfClass:[UIPanGestureRecognizer class]] ? (id)other : nil);
    return pan && pan.minimumNumberOfTouches == 2 &&
        ([r isKindOfClass:[UIPinchGestureRecognizer class]] || [other isKindOfClass:[UIPinchGestureRecognizer class]]);
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)r {
    return CGRectContainsPoint([_video videoRect], [r locationInView:_video]);
}

- (void)coordinates:(CGPoint)point into:(uint8_t *)out {
    CGRect rect = [_video videoRect];
    CGFloat x = rect.size.width ? (point.x - rect.origin.x) / rect.size.width : 0;
    CGFloat y = rect.size.height ? (point.y - rect.origin.y) / rect.size.height : 0;
    put16(out, (uint16_t)(MAX(0, MIN(1, x)) * 65535));
    put16(out + 2, (uint16_t)(MAX(0, MIN(1, y)) * 65535));
}

- (void)mouse:(uint8_t)phase point:(CGPoint)point {
    uint8_t bytes[5] = {phase};
    [self coordinates:point into:bytes + 1];
    [self enqueue:'T' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
}

- (void)releaseTouch {
    if (_mouseDown) { [self mouse:2 point:_lastDown]; _mouseDown = NO; }
}

- (void)tap:(UITapGestureRecognizer *)r {
    CGPoint p = [r locationInView:_video];
    [self mouse:0 point:p];
    [self mouse:2 point:p];
}

- (void)drag:(UIPanGestureRecognizer *)r {
    CGPoint p = [r locationInView:_video];
    switch (r.state) {
        case UIGestureRecognizerStateBegan:
            _mouseDown = YES;
            _lastDown = p;
            CGPoint delta = [r translationInView:_video];
            [self mouse:0 point:CGPointMake(p.x - delta.x, p.y - delta.y)];
            [self mouse:1 point:p];
            break;
        case UIGestureRecognizerStateChanged:
            if (_mouseDown) { _lastDown = p; [self mouse:1 point:p]; }
            break;
        default:
            [self releaseTouch];
    }
}

- (void)hold:(UILongPressGestureRecognizer *)r {
    if (r.state != UIGestureRecognizerStateBegan) return;
    [self releaseTouch];
    [self rightClick:[r locationInView:_video]];
}

- (void)rightClick:(CGPoint)point {
    uint8_t bytes[4];
    [self coordinates:point into:bytes];
    [self enqueue:'R' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
}

- (void)pan:(UIPanGestureRecognizer *)r {
    if (r.state == UIGestureRecognizerStateBegan) { [self releaseTouch]; _lastPan = CGPointZero; return; }
    if (r.state != UIGestureRecognizerStateChanged) return;
    CGPoint translation = [r translationInView:_video];
    CGFloat dx = translation.x - _lastPan.x, dy = translation.y - _lastPan.y;
    if (fabs(dx) < 1 && fabs(dy) < 1) return;
    _lastPan = translation;
    [self scrollBy:CGPointMake(dx, dy) at:[r locationInView:_video]];
}

- (void)scrollBy:(CGPoint)delta at:(CGPoint)point {
    uint8_t bytes[8];
    put16(bytes, (int16_t)MAX(-200, MIN(200, delta.x)));
    put16(bytes + 2, (int16_t)MAX(-200, MIN(200, delta.y)));
    [self coordinates:point into:bytes + 4];
    [self enqueue:'W' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
}

- (void)pinch:(UIPinchGestureRecognizer *)r {
    if (r.state == UIGestureRecognizerStateBegan) { [self releaseTouch]; _lastScale = r.scale; return; }
    if (r.state != UIGestureRecognizerStateChanged || _lastScale <= 0) return;
    CGFloat delta = (r.scale / _lastScale - 1) * 120;
    if (fabs(delta) < 2) return;
    _lastScale = r.scale;
    [self zoomBy:delta at:[r locationInView:_video]];
}

- (void)zoomBy:(CGFloat)delta at:(CGPoint)point {
    uint8_t bytes[6];
    put16(bytes, (int16_t)MAX(-120, MIN(120, delta)));
    [self coordinates:point into:bytes + 2];
    [self enqueue:'Z' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
}

#if IPS_H264_TOUCH_PROBE
- (void)runTouchProbe {
    CGRect rect = [_video videoRect];
    CGPoint p = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    CGPoint q = CGPointMake(p.x + 47, p.y + 29);
    [self mouse:0 point:p];
    [self mouse:2 point:p];
    [self mouse:0 point:p];
    [self mouse:1 point:q];
    [self mouse:2 point:q];
    [self rightClick:q];
    [self scrollBy:CGPointMake(17, -31) at:q];
    [self zoomBy:15 at:q];
    NSLog(@"H264 USB sent touch integration probe");
}
#endif
@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (retain, nonatomic) UIWindow *window;
@end

@implementation AppDelegate
@synthesize window = _window;
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    app.idleTimerDisabled = YES;
    [app setStatusBarHidden:YES];
    self.window = [[[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]] autorelease];
    self.window.rootViewController = [[[Viewer alloc] init] autorelease];
    [self.window makeKeyAndVisible];
    return YES;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"AppDelegate"); }
}
