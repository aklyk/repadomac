#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import "Decoder.h"
#import "VideoView.h"
#import "Channel.h"
#import "IPSDiscovery.h"
#import "IPSCrypto.h"
#import "IPSSettingsPanel.h"
#import "RemoteGestures.h"
#import "RemoteOverlay.h"
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <netdb.h>
#import <poll.h>
#import <netinet/tcp.h>
#import <sys/socket.h>
#import <unistd.h>

static const uint16_t USBPort = 19777;
static const uint16_t WiFiPort = 19778;
static const uint32_t MaxPacket = 1000070;
enum { PictureQueueDepth = 3 };
enum { RemoteControlVersion = 1, MaxClipboardBytes = 128 * 1024, MaxKeyboardBytes = 4096 };
enum { DisplayBuiltInAvailable = 1, DisplayVirtualAvailable = 2, DisplayShowingBuiltIn = 4, DisplaySwitchFailed = 8 };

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

static BOOL writePacket(int fd, uint8_t type, const void *data, uint32_t length) {
    uint32_t big = htonl(length);
    uint8_t header[5] = {type};
    memcpy(header + 1, &big, 4);
    // Keep small records in a single write. Larger picture records arrive only.
    if (length <= 512) {
        uint8_t packet[517];
        memcpy(packet, header, 5);
        if (length) memcpy(packet + 5, data, length);
        return writeAll(fd, packet, length + 5);
    }
    return writeAll(fd, header, 5) && writeAll(fd, data, length);
}

static NSData *readPacket(int fd, uint8_t *type, uint32_t limit) {
    uint8_t header[5];
    if (!readAll(fd, header, 5)) return nil;
    uint32_t length = read32(header + 1);
    if (length > limit) return nil;
    NSMutableData *packet = [NSMutableData dataWithLength:length];
    if (length && !readAll(fd, packet.mutableBytes, length)) return nil;
    *type = header[0];
    return packet;
}

static BOOL writeText(int fd, uint8_t type, NSString *text) {
    NSData *data = [text dataUsingEncoding:NSASCIIStringEncoding];
    return data && writePacket(fd, type, data.bytes, (uint32_t)data.length);
}

static NSString *textFromData(NSData *data) {
    return data ? [[[NSString alloc] initWithData:data encoding:NSASCIIStringEncoding] autorelease] : nil;
}

static void configureSocket(int fd) {
    int on = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof(on));
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
    struct timeval sendTimeout = {0, 350000}, receiveTimeout = {5, 0};
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, sizeof(sendTimeout));
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, sizeof(receiveTimeout));
}

static int dialWiFi(NSString *host) {
    struct addrinfo hints = {0}, *addresses = NULL;
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    char port[8];
    snprintf(port, sizeof(port), "%u", WiFiPort);
    if (getaddrinfo(host.UTF8String, port, &hints, &addresses)) return -1;

    int fd = -1;
    for (struct addrinfo *address = addresses; address; address = address->ai_next) {
        struct sockaddr_in *in = (struct sockaddr_in *)address->ai_addr;
        if ((ntohl(in->sin_addr.s_addr) >> 24) == 127) continue;
        fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if (fd < 0) continue;
        int flags = fcntl(fd, F_GETFL);
        if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK)) { close(fd); fd = -1; continue; }
        int result = connect(fd, address->ai_addr, address->ai_addrlen);
        if (result && errno == EINPROGRESS) {
            struct pollfd wait = {fd, POLLOUT, 0};
            if (poll(&wait, 1, 1200) > 0) {
                int error = 0;
                socklen_t length = sizeof(error);
                if (!getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) && !error) result = 0;
            }
        }
        if (!result && !fcntl(fd, F_SETFL, flags)) { configureSocket(fd); break; }
        close(fd);
        fd = -1;
    }
    freeaddrinfo(addresses);
    return fd;
}

@interface Viewer : UIViewController <H264DecoderOutput, UIGestureRecognizerDelegate, IPSDiscoveryDelegate,
                                      IPSSettingsPanelDelegate, IPSRemoteOverlayDelegate>
@end

@implementation Viewer {
    VideoView *_video;
    UILabel *_label;
    NSLock *_socketLock;
    NSLock *_receiveGate;
    H264Channel *_channel;             // retained by the active receiver
    IPSDiscovery *_discovery;
    IPSSettingsPanel *_panel;
    IPSRemoteMenu *_wheel;
    IPSRemoteKeyboard *_keyboard;
    IPSRemoteKeys *_keys;
    NSString *_deviceID, *_key, *_pairedHost, *_manualHost, *_discoveredHost;
    BOOL _preferredUSB, _currentUSB, _modeRequested, _suspended;
    BOOL _remoteControls, _clipboardEnabled;
    BOOL _waitingForDisplay;
    uint8_t _displayFlags;
    uint32_t _displayPresented, _displayToPresent;
    unsigned _displayPresentationEpoch;
    BOOL _clipboardTracked, _applyingClipboard;
    NSInteger _pasteboardChangeCount;
    uint32_t _focusRequest;
    CGFloat _keyboardTop;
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
    uint64_t _receivedBytes;
#if IPS_H264_TOUCH_PROBE
    BOOL _probeScheduled;
#endif
    CFAbsoluteTime _statsTime;
    double _decodeTotal;
    CADisplayLink *_displayLink;
    BOOL _mouseDown;
    CGPoint _lastDown;
}

- (void)loadView {
    _video = [[VideoView alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    self.view = _video;
    [_video release];
    _video.multipleTouchEnabled = YES;

    _label = [[[UILabel alloc] initWithFrame:CGRectMake(20, 25, 550, 50)] autorelease];
    _label.text = @"Waiting for iPadScreen on the Mac";
    _label.backgroundColor = [UIColor clearColor];
    _label.textColor = [UIColor whiteColor];
    _label.font = [UIFont systemFontOfSize:17];
    [_video addSubview:_label];

    UITapGestureRecognizer *tap = [[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tap:)] autorelease];
    UIPanGestureRecognizer *drag = [[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)] autorelease];
    drag.minimumNumberOfTouches = drag.maximumNumberOfTouches = 1;
    IPSRemoteGestures *multi = [[[IPSRemoteGestures alloc] initWithTarget:self action:@selector(multifinger:)] autorelease];
    UILongPressGestureRecognizer *hold = [[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(hold:)] autorelease];
    [tap requireGestureRecognizerToFail:hold];
    [tap requireGestureRecognizerToFail:multi];
    [drag requireGestureRecognizerToFail:multi];
    [hold requireGestureRecognizerToFail:multi];
    for (UIGestureRecognizer *r in @[tap, drag, multi, hold]) {
        r.delegate = self;
        [_video addGestureRecognizer:r];
    }

    _socket = -1;
    _socketLock = [[NSLock alloc] init];
    _receiveGate = [[NSLock alloc] init];

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    _deviceID = [[defaults stringForKey:@"DeviceID"] copy];
    if (!H264Hex(_deviceID, 32)) {
        [_deviceID release];
        _deviceID = [IPSRandomHex(16) copy];
        if (_deviceID) [defaults setObject:_deviceID forKey:@"DeviceID"];
    }
    _key = [[defaults stringForKey:@"PairedKey"] copy];
    _pairedHost = [[defaults stringForKey:@"PairedHost"] copy];
    _manualHost = [[defaults stringForKey:@"ManualHost"] copy];
    _preferredUSB = [defaults objectForKey:@"PreferUSB"] ? [defaults boolForKey:@"PreferUSB"] : YES;
    _keyboard = [[[IPSRemoteKeyboard alloc] initWithFrame:CGRectMake(0, 0, 1, 1)] autorelease];
    _keyboard.delegate = self;
    [_video addSubview:_keyboard];

    _keys = [[[IPSRemoteKeys alloc] initWithFrame:CGRectMake(0, 0, 490, 52)] autorelease];
    _keys.delegate = self;
    _keys.hidden = YES;
    [_video addSubview:_keys];

    _wheel = [[[IPSRemoteMenu alloc] initWithFrame:_video.bounds] autorelease];
    _wheel.delegate = self;
    [_video addSubview:_wheel];

    _panel = [[IPSSettingsPanel alloc] initWithHost:_manualHost];
    _panel.delegate = self;
    [_panel presentInView:_video edgeHandle:NO];
    [_panel setUSBSelected:_preferredUSB];
    [_panel release];
    _discovery = [[IPSDiscovery alloc] initWithServiceType:@"_ips-h264._tcp."];
    _discovery.delegate = self;
    [_discovery start];

    _frameLock = [[NSLock alloc] init];
    _input = dispatch_queue_create("ipadscreen.h264.input", DISPATCH_QUEUE_SERIAL);
    _statsTime = CFAbsoluteTimeGetCurrent();
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(drawFrame:)];
    [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(inactive:)
        name:UIApplicationWillResignActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(pasteboardChanged:)
        name:UIApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(pasteboardChanged:)
        name:UIPasteboardChangedNotification object:[UIPasteboard generalPasteboard]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardFrameChanged:)
        name:UIKeyboardWillChangeFrameNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardFrameChanged:)
        name:UIKeyboardWillShowNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardHidden:)
        name:UIKeyboardWillHideNotification object:nil];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        [self listenUSB];
    });
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [self connectWiFi];
    });
}

- (BOOL)shouldAutorotate { return YES; }
- (NSUInteger)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutRemoteKeys];
}

- (void)inactive:(NSNotification *)note {
    [self releaseTouch];
    _focusRequest++;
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
                configureSocket(fd);
                [_socketLock lock];
                BOOL suspended = _suspended;
                [_socketLock unlock];
                if (!suspended && [self pairOverUSB:fd]) [self serve:fd overUSB:YES channel:nil];
                close(fd);
            }
        }
    }
}

- (BOOL)pairOverUSB:(int)fd {
    if (!_deviceID || !writeText(fd, 'I', [@"2 " stringByAppendingString:_deviceID])) return NO;
    uint8_t type = 0;
    NSArray *parts = [textFromData(readPacket(fd, &type, 256)) componentsSeparatedByString:@" "];
    if (type != 'J' || parts.count != 2 || !H264Hex([parts objectAtIndex:0], 64)) return NO;
    NSString *key = [parts objectAtIndex:0], *host = [parts objectAtIndex:1];
    struct in_addr address;
    if (inet_pton(AF_INET, host.UTF8String, &address) != 1) host = nil;
    [_socketLock lock];
    [_key release];
    _key = [key copy];
    if (host) { [_pairedHost release]; _pairedHost = [host copy]; }
    [_socketLock unlock];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:key forKey:@"PairedKey"];
    if (host) [defaults setObject:host forKey:@"PairedHost"];
    [defaults synchronize];
    return YES;
}

- (H264Channel *)authenticateWiFi:(int)fd key:(NSString *)paired {
    NSString *client = IPSRandomHex(16);
    NSData *key = H264Hex(paired, 64) ? IPSDataFromHex(paired) : nil;
    if (!_deviceID || !client || !key ||
        !writeText(fd, 'Q', [NSString stringWithFormat:@"2 %@ %@", _deviceID, client])) return nil;

    uint8_t type = 0;
    NSArray *parts = [textFromData(readPacket(fd, &type, 256)) componentsSeparatedByString:@" "];
    if (type != 'P' || parts.count != 2) return nil;
    NSString *server = [parts objectAtIndex:0], *proof = [parts objectAtIndex:1];
    if (!H264Hex(server, 32) || !H264Hex(proof, 64) ||
        !IPSEqual(proof, IPSProof(key, @"ips-h264/2/server", client, server))) return nil;
    if (!writeText(fd, 'B', IPSProof(key, @"ips-h264/2/client", client, server))) return nil;
    return [[[H264Channel alloc] initWithKey:key clientNonce:client serverNonce:server] autorelease];
}

- (void)connectWiFi {
    for (;;) {
        @autoreleasepool {
            [_socketLock lock];
            BOOL waiting = _socket < 0 && !_suspended;
            NSString *key = [_key retain];
            NSString *manual = [_manualHost retain];
            NSString *saved = [_pairedHost retain];
            NSString *discovered = [_discoveredHost retain];
            [_socketLock unlock];
            if (waiting && key) {
                NSMutableArray *hosts = [NSMutableArray arrayWithCapacity:2];
                if (manual.length) {
                    [hosts addObject:manual];
                } else {
                    if (saved.length) [hosts addObject:saved];
                    if (discovered.length && ![hosts containsObject:discovered]) [hosts addObject:discovered];
                }
                for (NSString *host in hosts) {
                    int fd = dialWiFi(host);
                    if (fd < 0) continue;
                    H264Channel *channel = [self authenticateWiFi:fd key:key];
                    if (channel) [self serve:fd overUSB:NO channel:channel];
                    close(fd);
                    if (channel) break;
                }
            }
            [key release];
            [manual release];
            [saved release];
            [discovered release];
        }
        usleep(500000);
    }
}

- (void)serve:(int)fd overUSB:(BOOL)usb channel:(H264Channel *)channel {
    [_socketLock lock];
    if (_suspended) { [_socketLock unlock]; return; }
    if (_socket >= 0) {
        if (!usb || _currentUSB) { [_socketLock unlock]; return; }
        shutdown(_socket, SHUT_RDWR);
    }
    [_socketLock unlock];

    // Retire the previous decoder before the new connection hands us pictures.
    [_receiveGate lock];
    [_socketLock lock];
    if (_suspended) { [_socketLock unlock]; [_receiveGate unlock]; return; }
    _socket = fd;
    _currentUSB = usb;
    _channel = channel;
    unsigned epoch = ++_epoch;
    [_socketLock unlock];
    NSLog(@"H.264 connected over %@", usb ? @"USB" : @"Wi-Fi");
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self hasEpoch:epoch]) return;
        _focusRequest++;
        _remoteControls = NO;
        _clipboardEnabled = NO;
        [self resetDisplayControl];
    });
    uint8_t controls = RemoteControlVersion;
    [self send:'c' bytes:&controls length:1 epoch:epoch];
    [self send:'d' bytes:NULL length:0 epoch:epoch];

    [self receiveFrames:fd channel:channel epoch:epoch];
    [_socketLock lock];
    _socket = -1;
    _channel = nil;
    _epoch++;
    [_socketLock unlock];
    [_receiveGate unlock];
    dispatch_async(dispatch_get_main_queue(), ^{
        _mouseDown = NO;
        [_socketLock lock];
        BOOL waiting = _socket < 0;
        [_socketLock unlock];
        if (waiting) {
            _label.hidden = NO;
            _remoteControls = NO;
            _clipboardEnabled = NO;
            [self resetDisplayControl];
            [self hideRemoteKeyboard];
            [self setRemoteKeysVisible:NO];
        }
    });
}

- (void)applyHostMode:(BOOL)usb {
    [_socketLock lock];
    BOOL requested = _modeRequested;
    BOOL wantedUSB = _preferredUSB;
    _modeRequested = NO;
    if (!requested) _preferredUSB = usb;
    [_socketLock unlock];
    if (requested && wantedUSB != usb) {
        uint8_t mode = wantedUSB ? 0 : 1;
        [self send:'M' bytes:&mode length:1 epoch:0];
        return;
    }
    [[NSUserDefaults standardUserDefaults] setBool:usb forKey:@"PreferUSB"];
    dispatch_async(dispatch_get_main_queue(), ^{ [_panel setUSBSelected:usb]; });
}

- (void)settingsPanelDidSelectUSB:(BOOL)usb {
    [_socketLock lock];
    _preferredUSB = usb;
    _modeRequested = _socket < 0;
    [_socketLock unlock];
    [[NSUserDefaults standardUserDefaults] setBool:usb forKey:@"PreferUSB"];
    uint8_t mode = usb ? 0 : 1;
    [self enqueue:'M' data:[NSData dataWithBytes:&mode length:1]];
}

- (void)settingsPanelDidChangeHost:(NSString *)host {
    NSString *trimmed = [host stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length > 253) return;
    [_socketLock lock];
    [_manualHost release];
    _manualHost = [trimmed copy];
    if (_socket >= 0 && !_currentUSB) shutdown(_socket, SHUT_RDWR);
    [_socketLock unlock];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (trimmed.length) [defaults setObject:trimmed forKey:@"ManualHost"];
    else [defaults removeObjectForKey:@"ManualHost"];
}

- (void)settingsPanelDidRequestReconnect {
    [_socketLock lock];
    _suspended = NO;
    if (_socket >= 0) shutdown(_socket, SHUT_RDWR);
    [_socketLock unlock];
    _wheel.disconnected = NO;
}

- (void)discovery:(IPSDiscovery *)source didFindHost:(NSString *)host name:(NSString *)name {
    [_socketLock lock];
    [_discoveredHost release];
    _discoveredHost = [host copy];
    [_socketLock unlock];
    [_panel setDiscoveredHost:host name:name];
}

- (void)receiveFrames:(int)fd channel:(H264Channel *)channel epoch:(unsigned)epoch {
    H264Decoder *decoder = nil;
    BOOL needKeyframe = YES;
    for (;;) {
        @autoreleasepool {
            uint8_t kind = 0;
            NSData *payload = readPacket(fd, &kind, MaxPacket);
            if (!payload) break;
            NSUInteger networkBytes = payload.length + 5;
            if (channel) {
                if (kind != 'E') break;
                payload = [channel open:payload type:&kind];
                if (!payload) break;
            }
            uint32_t size = (uint32_t)payload.length;
            const uint8_t *bytes = payload.bytes;
            if (kind == 'N' && !size) continue;
            if (kind == 'M' && size == 1 && bytes[0] <= 1) {
                [self applyHostMode:bytes[0] == 0];
                continue;
            }
            if (kind == 'd' && size == 5) {
                uint32_t marker = read32(bytes + 1);
                if (marker) {
                    [_frameLock lock];
                    [self discardPictures];
                    _displayToPresent = marker;
                    _displayPresentationEpoch = epoch;
                    [_frameLock unlock];
                }
                dispatch_async(dispatch_get_main_queue(), ^{ [self remoteRecord:kind data:payload epoch:epoch]; });
                continue;
            }
            if ((kind == 'c' && size == 2 && bytes[0] == RemoteControlVersion) ||
                (kind == 'f' && size == 4) || (kind == 'p' && size <= MaxClipboardBytes)) {
                dispatch_async(dispatch_get_main_queue(), ^{ [self remoteRecord:kind data:payload epoch:epoch]; });
                continue;
            }
            if (kind == 'H' && size >= 11 && size <= 1024) {
                [decoder release];
                decoder = [[H264Decoder alloc] initWithConfiguration:[payload subdataWithRange:NSMakeRange(4, size - 4)]
                    width:(bytes[0] << 8) | bytes[1] height:(bytes[2] << 8) | bytes[3] output:self];
                if (!decoder) break;
                needKeyframe = YES;
            } else if (kind == 'V' && size > 5 && decoder) {
                uint32_t sequence = read32(bytes);
                BOOL keyframe = (bytes[4] & 1) != 0;
                CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
                BOOL tried = !needKeyframe || keyframe;
                BOOL success = tried && [decoder decode:[payload subdataWithRange:NSMakeRange(5, size - 5)]
                                                 sequence:sequence keyframe:keyframe];
                [_frameLock lock];
                _received++;
                _receivedBytes += networkBytes;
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
    [self discardPictures];
    _displayToPresent = 0;
    [_frameLock unlock];
}

// Called with _frameLock held.
- (void)discardPictures {
    while (_pictureCount) CVPixelBufferRelease([self takePicture]);
    _primed = NO;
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
    uint32_t presentation = 0;
    unsigned presentationEpoch = 0;
    if (!_pictureCount) {
        _primed = NO;
    } else if (_primed || _pictureCount > 1 || now - _firstArrival >= 0.024) {
        _primed = YES;
        buffer = [self takePicture];
        presentation = _displayToPresent;
        presentationEpoch = _displayPresentationEpoch;
    }
    [_frameLock unlock];
    if (buffer) {
        if ([_video displayVideo:buffer]) {
            _shown++;
            _drawTotal += CFAbsoluteTimeGetCurrent() - now;
            _label.hidden = YES;
            if (presentation) [self displayedSource:presentation epoch:presentationEpoch];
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
    double mbps = (double)_receivedBytes * 8.0 / elapsed / 1000000.0;
    _receivedBytes = 0;
    _received = _decoded = _dropped = _errors = 0;
    _decodeTotal = 0;
    [_frameLock unlock];
    NSString *stats = [NSString stringWithFormat:@"rx %.1f decode %.1f draw %.1f skip %u errors %u decode_ms %.1f vsync %.1f draw_ms %.1f",
        rx / elapsed, dec / elapsed, _shown / elapsed, drop, errs, ms, _refreshes / elapsed,
        _shown ? _drawTotal * 1000 / _shown : 0];
    [self enqueue:'S' data:[stats dataUsingEncoding:NSASCIIStringEncoding]];
    [_socketLock lock];
    BOOL suspended = _suspended;
    NSString *status = suspended ? @"Disconnected" : _socket >= 0 ? (_currentUSB ? @"USB" : @"Wi-Fi") :
        (_key ? @"Connecting…" : @"Pair over USB");
    [_socketLock unlock];
    [_panel updateConnection:status drawFPS:_shown / elapsed netFPS:rx / elapsed decodeMS:ms
                        mbps:mbps dropped:drop frameSize:_video.videoSize];
    if (_label.hidden == NO)
        _label.text = suspended ? @"Disconnected · Swipe from the right edge to reconnect" :
            [status isEqualToString:@"Pair over USB"] ?
            @"Start iPadScreen and connect USB to pair" : @"Waiting for iPadScreen on the Mac";
    _shown = _refreshes = 0;
    _drawTotal = 0;
    _statsTime = now;
}

// Both the receiver and the gesture queue write complete messages under the same lock.
- (void)send:(uint8_t)type bytes:(const void *)bytes length:(uint32_t)length epoch:(unsigned)epoch {
    uint32_t limit = type == 'p' ? MaxClipboardBytes : type == 't' ? MaxKeyboardBytes + 1 : 256;
    if (length > limit) return;
    [_socketLock lock];
    if (_socket >= 0 && (epoch == 0 || _epoch == epoch)) {
        BOOL sent;
        if (_channel) {
            NSData *sealed = [_channel seal:type bytes:bytes length:length];
            sent = sealed && writePacket(_socket, 'E', sealed.bytes, (uint32_t)sealed.length);
        } else {
            sent = writePacket(_socket, type, bytes, length);
        }
        if (!sent) shutdown(_socket, SHUT_RDWR);
    }
    [_socketLock unlock];
}

- (void)enqueue:(uint8_t)type data:(NSData *)data {
    if (_waitingForDisplay &&
        (type == 'T' || type == 'R' || type == 'W' || type == 'Z' ||
         type == 'f' || type == 'g' || type == 'k' || type == 't')) return;
    [_socketLock lock];
    unsigned epoch = _epoch;
    BOOL available = _socket >= 0;
    [_socketLock unlock];
    if (available) dispatch_async(_input, ^{ [self send:type bytes:data.bytes length:(uint32_t)data.length epoch:epoch]; });
}

- (BOOL)hasEpoch:(unsigned)epoch {
    [_socketLock lock];
    BOOL current = _socket >= 0 && _epoch == epoch && !_suspended;
    [_socketLock unlock];
    return current;
}

- (void)remoteRecord:(uint8_t)kind data:(NSData *)data epoch:(unsigned)epoch {
    if (![self hasEpoch:epoch]) return;
    if (kind == 'c') {
        _remoteControls = YES;
        _clipboardEnabled = (((const uint8_t *)data.bytes)[1] & 1) != 0;
        if (_clipboardEnabled) {
            if (_clipboardTracked) [self pasteboardChanged:nil];
            else _pasteboardChangeCount = [UIPasteboard generalPasteboard].changeCount;
        }
        _clipboardTracked = _clipboardEnabled;
    } else if (kind == 'd') {
        const uint8_t *bytes = data.bytes;
        uint32_t marker = read32(bytes + 1);
        _displayFlags = bytes[0];
        _waitingForDisplay = marker && marker != _displayPresented;
        [self updateDisplayMenu];
        if (_displayFlags & DisplaySwitchFailed) {
            UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Display unavailable"
                message:@"The Mac could not start capturing that display." delegate:nil
                cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
            [alert show];
        }
    } else if (kind == 'f' && _remoteControls && !_waitingForDisplay && !_panel.isOpen &&
               read32(data.bytes) == _focusRequest && [UIApplication sharedApplication].applicationState == UIApplicationStateActive) {
        [_keyboard becomeFirstResponder];
    } else if (kind == 'p' && _clipboardEnabled) {
        NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
        if (!text) return;
        UIPasteboard *pasteboard = [UIPasteboard generalPasteboard];
        _applyingClipboard = YES;
        if (![pasteboard.string isEqualToString:text]) pasteboard.string = text;
        _pasteboardChangeCount = pasteboard.changeCount;
        _applyingClipboard = NO;
    }
}

- (void)resetDisplayControl {
    _waitingForDisplay = NO;
    _displayFlags = 0;
    _displayPresented = 0;
    [self updateDisplayMenu];
}

- (void)updateDisplayMenu {
    _wheel.showingMacBook = (_displayFlags & DisplayShowingBuiltIn) != 0;
    uint8_t alternative = _wheel.showingMacBook ? DisplayVirtualAvailable : DisplayBuiltInAvailable;
    _wheel.offersDisplaySwitch = !_waitingForDisplay && (_displayFlags & alternative) != 0;
}

- (void)displayedSource:(uint32_t)marker epoch:(unsigned)epoch {
    [_frameLock lock];
    if (_displayToPresent == marker && _displayPresentationEpoch == epoch) _displayToPresent = 0;
    [_frameLock unlock];
    if (![self hasEpoch:epoch]) return;
    _displayPresented = marker;
    _waitingForDisplay = NO;
    [self updateDisplayMenu];
    uint32_t networkMarker = htonl(marker);
    dispatch_async(_input, ^{ [self send:'d' bytes:&networkMarker length:sizeof(networkMarker) epoch:epoch]; });
}

- (void)pasteboardChanged:(NSNotification *)notification {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self pasteboardChanged:nil]; });
        return;
    }
    if (!_clipboardEnabled || _applyingClipboard) return;
    UIPasteboard *pasteboard = [UIPasteboard generalPasteboard];
    if (pasteboard.changeCount == _pasteboardChangeCount) return;
    _pasteboardChangeCount = pasteboard.changeCount;
    NSString *text = pasteboard.string;
    if (!text || [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > MaxClipboardBytes) return;
    [self enqueue:'p' data:[text dataUsingEncoding:NSUTF8StringEncoding]];
}

- (void)hideRemoteKeyboard {
    _focusRequest++;
    if (_keyboard.isFirstResponder) {
        [self setRemoteKeysVisible:NO];
        [_keyboard resignFirstResponder];
    }
}

- (void)setRemoteKeysVisible:(BOOL)visible {
    _keys.hidden = !visible;
    if (visible) [self layoutRemoteKeys];
    else [_keys resetModifiers];
}

- (void)remoteMenuSelected:(IPSRemoteMenuAction)action {
    [self releaseTouch];
    switch (action) {
        case IPSRemoteMenuKeyboard:
            if (_keyboard.isFirstResponder) [self hideRemoteKeyboard];
            else if (_remoteControls) [_keyboard becomeFirstResponder];
            break;
        case IPSRemoteMenuKeys:
            [self setRemoteKeysVisible:_keys.hidden];
            break;
        case IPSRemoteMenuSettings:
            [self hideRemoteKeyboard];
            [self setRemoteKeysVisible:NO];
            [_panel open];
            break;
        case IPSRemoteMenuDisplay: {
            if (!_wheel.offersDisplaySwitch) break;
            uint8_t target = _wheel.showingMacBook ? 0 : 1;
            [self hideRemoteKeyboard];
            [self setRemoteKeysVisible:NO];
            _waitingForDisplay = YES;
            [self updateDisplayMenu];
            [self enqueue:'d' data:[NSData dataWithBytes:&target length:1]];
            break;
        }
        case IPSRemoteMenuDisconnect:
            if (_wheel.disconnected) {
                [self settingsPanelDidRequestReconnect];
                break;
            }
            [self hideRemoteKeyboard];
            [self setRemoteKeysVisible:NO];
            _clipboardEnabled = _clipboardTracked = NO;
            _remoteControls = NO;
            [self resetDisplayControl];
            [_socketLock lock];
            _suspended = YES;
            if (_socket >= 0) shutdown(_socket, SHUT_RDWR);
            [_socketLock unlock];
            _wheel.disconnected = YES;
            _label.hidden = NO;
            _label.text = @"Disconnected · Swipe from the right edge to reconnect";
            break;
    }
}

- (void)layoutRemoteKeys {
    CGRect bounds = _video.bounds;
    CGFloat bottom = _keyboardTop > 0 ? MIN(_keyboardTop, CGRectGetMaxY(bounds)) : CGRectGetMaxY(bounds);
    _keys.center = CGPointMake(CGRectGetMidX(bounds), bottom - 8 - _keys.bounds.size.height / 2);
    _wheel.keyboardTop = _keyboardTop;
}

- (void)keyboardFrameChanged:(NSNotification *)note {
    if (!_keyboard.isFirstResponder) return;
    NSDictionary *info = note.userInfo;
    CGRect screen = [[info objectForKey:UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect window = [_video.window convertRect:screen fromWindow:nil];
    CGRect frame = [_video convertRect:window fromView:_video.window];
    _keyboardTop = CGRectIntersectsRect(frame, _video.bounds) ? CGRectGetMinY(frame) : 0;
    [self animateKeyLayout:info];
}

- (void)keyboardHidden:(NSNotification *)note {
    if (_keyboardTop <= 0 && !_keyboard.isFirstResponder) return;
    [self setRemoteKeysVisible:NO];
    _keyboardTop = 0;
    [self animateKeyLayout:note.userInfo];
}

- (void)animateKeyLayout:(NSDictionary *)info {
    NSTimeInterval duration = [[info objectForKey:UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    UIViewAnimationOptions curve = [[info objectForKey:UIKeyboardAnimationCurveUserInfoKey] integerValue] << 16;
    [UIView animateWithDuration:duration delay:0 options:curve | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ [self layoutRemoteKeys]; } completion:nil];
}

- (void)remoteKeyPressed:(uint8_t)key {
    if (!_remoteControls) return;
    uint8_t bytes[] = {key, _keys.modifiers};
    [self enqueue:'k' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
}

- (void)remoteKeyboardInserted:(NSString *)text {
    if (!_remoteControls || !text.length) return;
    NSString *normalized = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
                           stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSArray *lines = [normalized componentsSeparatedByString:@"\n"];
    uint8_t modifiers = _keys.modifiers;
    for (NSUInteger line = 0; line < lines.count; line++) {
        if (line > 0) [self remoteKeyPressed:IPSKeyReturn];
        NSString *contents = [lines objectAtIndex:line];
        if (!contents.length) continue;
        NSData *whole = [contents dataUsingEncoding:NSUTF8StringEncoding];
        NSMutableData *packet = [NSMutableData dataWithBytes:&modifiers length:1];
        if (whole.length <= MaxKeyboardBytes) {
            [packet appendData:whole];
            [self enqueue:'t' data:packet];
            continue;
        }
        for (NSUInteger i = 0; i < contents.length; ) {
            NSRange range = [contents rangeOfComposedCharacterSequenceAtIndex:i];
            NSData *piece = [[contents substringWithRange:range] dataUsingEncoding:NSUTF8StringEncoding];
            i = NSMaxRange(range);
            if (piece.length > MaxKeyboardBytes) continue;
            if (packet.length + piece.length > MaxKeyboardBytes + 1) {
                [self enqueue:'t' data:packet];
                packet = [NSMutableData dataWithBytes:&modifiers length:1];
            }
            [packet appendData:piece];
        }
        if (packet.length > 1) [self enqueue:'t' data:packet];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)r shouldReceiveTouch:(UITouch *)touch {
    return !_waitingForDisplay && !_panel.isOpen && ![touch.view isDescendantOfView:_panel] &&
        ![touch.view isDescendantOfView:_keys] && ![touch.view isDescendantOfView:_wheel];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)r {
    CGPoint point = [r isKindOfClass:[IPSRemoteGestures class]] ?
        [(IPSRemoteGestures *)r remotePoint] : [r locationInView:_video];
    return !_waitingForDisplay && !_panel.isOpen && CGRectContainsPoint([_video videoRect], point);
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
    [self tapAt:[r locationInView:_video]];
}

- (void)tapAt:(CGPoint)p {
    [self mouse:0 point:p];
    [self mouse:2 point:p];
    if (_remoteControls && !_keyboard.isFirstResponder) {
        uint8_t bytes[8];
        uint32_t request = htonl(++_focusRequest);
        memcpy(bytes, &request, sizeof(request));
        [self coordinates:p into:bytes + sizeof(request)];
        [self enqueue:'f' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
    }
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

- (void)multifinger:(IPSRemoteGestures *)r {
    if (r.state == UIGestureRecognizerStateBegan) [self releaseTouch];
    if (r.state == UIGestureRecognizerStateBegan || r.state == UIGestureRecognizerStateChanged) {
        if (r.remoteAction == IPSRemoteGestureScroll) [self scrollBy:r.delta at:r.remotePoint];
        if (r.remoteAction == IPSRemoteGestureZoom) [self zoomBy:r.zoom at:r.remotePoint];
    }
    if (r.state != UIGestureRecognizerStateRecognized) return;
    if (r.remoteAction == IPSRemoteGestureRightClick) {
        [self rightClick:r.remotePoint];
    } else if (_remoteControls && r.remoteAction <= IPSRemoteGestureShowDesktop) {
        uint8_t bytes[5] = {(uint8_t)r.remoteAction};
        [self coordinates:r.remotePoint into:bytes + 1];
        [self enqueue:'g' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
    }
}

- (void)scrollBy:(CGPoint)delta at:(CGPoint)point {
    uint8_t bytes[8];
    put16(bytes, (int16_t)MAX(-200, MIN(200, delta.x)));
    put16(bytes + 2, (int16_t)MAX(-200, MIN(200, delta.y)));
    [self coordinates:point into:bytes + 4];
    [self enqueue:'W' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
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
