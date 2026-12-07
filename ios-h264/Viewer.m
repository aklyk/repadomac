#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import "Decoder.h"
#import "VideoView.h"
#import "RegionZoom.h"
#import "Channel.h"
#import "IPSDiscovery.h"
#import "IPSCrypto.h"
#import "IPSSettingsPanel.h"
#import "RemoteGestures.h"
#import "RemoteOverlay.h"
#import "StreamAudio.h"
#import "BrightnessSync.h"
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
enum { PictureQueueDepth = 3, TimedPictureQueueDepth = 8, TimedPictureHighWater = 6 };

typedef struct {
    CVPixelBufferRef buffer;
    uint32_t timestamp;
    BOOL timed;
    CGRect region;
} Picture;
enum { RemoteControlVersion = 1, MaxClipboardBytes = 128 * 1024, MaxKeyboardBytes = 4096,
       MaxDisplayListBytes = 16 * 1024 };
enum {
    ScrollPhases = 1 << 1, SharpRegionZoom = 1 << 2,
    BatteryReporting = 1 << 3, BatteryPowerReporting = 1 << 4, DisplayListReporting = 1 << 5,
    PointerModifiers = 1 << 6
};
typedef NS_ENUM(uint8_t, IPSScrollPhase) {
    IPSScrollUnphased = 0, IPSScrollBegan = 1, IPSScrollChanged = 2, IPSScrollEnded = 4, IPSScrollCancelled = 8
};
static NSString *const ScrollSensitivityKey = @"ScrollSensitivity";
static NSString *const ScrollAccelerationKey = @"ScrollAcceleration";
// Store sensitivity in the original units so saved values keep their gain.
static const CGFloat ScrollSensitivityPerPercent = 0.65;
enum { DisplayBuiltInAvailable = 1, DisplayVirtualAvailable = 2, DisplayShowingBuiltIn = 4,
       DisplaySwitchFailed = 8, DisplayWaitingForSaved = 16 };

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

static uint16_t read16(const uint8_t *bytes) {
    return (uint16_t)((bytes[0] << 8) | bytes[1]);
}

static void put16(uint8_t *bytes, uint16_t value) {
    value = htons(value);
    memcpy(bytes, &value, 2);
}

static CGRect readZoomRegion(const uint8_t *bytes) {
    uint16_t left = read16(bytes), top = read16(bytes + 2);
    uint16_t right = read16(bytes + 4), bottom = read16(bytes + 6);
    if (right <= left || bottom <= top) return CGRectNull;
    return CGRectMake(left / 65535.0, top / 65535.0, (right - left) / 65535.0, (bottom - top) / 65535.0);
}

static void writeZoomRegion(CGRect region, uint8_t *bytes) {
    put16(bytes, (uint16_t)lround(CGRectGetMinX(region) * 65535));
    put16(bytes + 2, (uint16_t)lround(CGRectGetMinY(region) * 65535));
    put16(bytes + 4, (uint16_t)lround(CGRectGetMaxX(region) * 65535));
    put16(bytes + 6, (uint16_t)lround(CGRectGetMaxY(region) * 65535));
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
    UIView *_video;
    VideoView *_picture;
    UILabel *_label;
    UIButton *_openMacScreen;
    NSLock *_socketLock;
    NSLock *_receiveGate;
    H264Channel *_channel;             // retained by the active receiver
    IPSDiscovery *_discovery;
    IPSSettingsPanel *_panel;
    IPSRemoteMenu *_wheel;
    IPSRegionSelection *_regionSelection;
    IPSRemoteKeyboard *_keyboard;
    IPSRemoteKeys *_keys;
    NSString *_deviceID, *_key, *_pairedHost, *_manualHost, *_discoveredHost;
    BOOL _preferredUSB, _currentUSB, _modeRequested, _suspended;
    BOOL _remoteControls, _clipboardEnabled, _extendedControls;
    BOOL _supportsPointerModifiers;
    BOOL _waitingForDisplay, _supportsSharpZoom;
    BOOL _hasShownVideo;
    StreamAudio *_audio;
    IPSBrightnessSync *_brightness;
    uint8_t _batteryFeatures;
    NSInteger _lastBatteryReport;
    BOOL _systemAudioEnabled;
    uint8_t _displayFlags;
    NSArray *_displayOptions;
    uint32_t _activeDisplayID, _lastPhysicalDisplayID;
    uint32_t _displayPresented, _displayToPresent;
    unsigned _displayPresentationEpoch;
    BOOL _clipboardTracked, _applyingClipboard;
    NSInteger _pasteboardChangeCount;
    uint32_t _focusRequest;
    CGRect _keyboardScreenFrame;
    CGRect _field;
    CGPoint _lastTap, _manualPointer;
    BOOL _hasTap, _hasManualPointer, _keyboardOpenedManually;
    BOOL _keyboardVisible, _autoShowKeys;
    NSUInteger _focusRefresh;
    NSLock *_frameLock;
    dispatch_queue_t _input;
    int _socket;
    unsigned _epoch;
    Picture _pictures[TimedPictureQueueDepth];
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
    CGFloat _scrollSensitivity;
    BOOL _scrollAcceleration;
    BOOL _supportsScrollPhases, _scrollActive, _phasedScroll;
    CGPoint _scrollPoint, _scrollRemainder;
}

- (void)loadView {
    _video = [[UIView alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    _video.backgroundColor = [UIColor blackColor];
    _video.clipsToBounds = YES;
    self.view = _video;
    [_video release];
    _video.multipleTouchEnabled = YES;
    _picture = [[[VideoView alloc] initWithFrame:_video.bounds] autorelease];
    _picture.userInteractionEnabled = NO;
    [_video addSubview:_picture];

    _label = [[[UILabel alloc] initWithFrame:CGRectMake(20, 25, 550, 50)] autorelease];
    _label.text = @"Waiting for RePadoMac on the Mac";
    _label.backgroundColor = [UIColor colorWithWhite:0 alpha:0.75];
    _label.textColor = [UIColor whiteColor];
    _label.font = [UIFont systemFontOfSize:17];
    _label.textAlignment = NSTextAlignmentCenter;
    _label.layer.cornerRadius = 8;
    _label.clipsToBounds = YES;
    [_video addSubview:_label];

    _openMacScreen = [UIButton buttonWithType:UIButtonTypeCustom];
    _openMacScreen.frame = CGRectMake(20, 82, 200, 44);
    _openMacScreen.backgroundColor = [UIColor colorWithWhite:0.13 alpha:1];
    _openMacScreen.layer.cornerRadius = 8;
    [_openMacScreen setTitle:@"Open Mac Screen" forState:UIControlStateNormal];
    [_openMacScreen addTarget:self action:@selector(openMacScreen) forControlEvents:UIControlEventTouchUpInside];
    _openMacScreen.hidden = YES;
    [_video addSubview:_openMacScreen];

    UITapGestureRecognizer *tap = [[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tap:)] autorelease];
    UIPanGestureRecognizer *drag = [[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)] autorelease];
    drag.minimumNumberOfTouches = drag.maximumNumberOfTouches = 1;
    IPSRemoteGestures *multi = [[[IPSRemoteGestures alloc] initWithTarget:self action:@selector(multifinger:)] autorelease];
    UILongPressGestureRecognizer *hold = [[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(hold:)] autorelease];
    [tap requireGestureRecognizerToFail:hold];
    [tap requireGestureRecognizerToFail:multi];
    [drag requireGestureRecognizerToFail:multi];
    [hold requireGestureRecognizerToFail:multi];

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
    [defaults registerDefaults:@{@"AutoShowKeys": @YES,
                                ScrollSensitivityKey: @(IPSScrollSensitivityDefault * ScrollSensitivityPerPercent),
                                ScrollAccelerationKey: @NO}];
    _autoShowKeys = [defaults boolForKey:@"AutoShowKeys"];
    CGFloat scrollSensitivity = MAX(IPSScrollSensitivityMin * ScrollSensitivityPerPercent,
        MIN(IPSScrollSensitivityMax * ScrollSensitivityPerPercent, [defaults doubleForKey:ScrollSensitivityKey]));
    _scrollSensitivity = scrollSensitivity / 100.0;
    _scrollAcceleration = [defaults boolForKey:ScrollAccelerationKey];
    _field = CGRectNull;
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
    [_panel setAutoShowKeys:_autoShowKeys];
    [_panel setUSBSelected:_preferredUSB];
    [_panel setScrollSensitivity:scrollSensitivity / ScrollSensitivityPerPercent acceleration:_scrollAcceleration];
    [_panel release];
    _regionSelection = [[[IPSRegionSelection alloc] initWithFrame:_video.bounds] autorelease];
    _regionSelection.delegate = self;
    [_video addSubview:_regionSelection];
    [tap requireGestureRecognizerToFail:_wheel.edgeSwipe];
    [drag requireGestureRecognizerToFail:_wheel.edgeSwipe];
    for (UIGestureRecognizer *r in @[_wheel.edgeSwipe, tap, drag, multi, hold]) {
        r.delegate = self;
        [_video addGestureRecognizer:r];
    }
    _discovery = [[IPSDiscovery alloc] initWithServiceType:@"_ips-h264._tcp."];
    _discovery.delegate = self;
    [_discovery start];

    _audio = [[StreamAudio alloc] init];
    _brightness = [[IPSBrightnessSync alloc] init];
    [_brightness setForeground:[UIApplication sharedApplication].applicationState == UIApplicationStateActive];
    [self updateBrightnessSettings];
    _frameLock = [[NSLock alloc] init];
    _input = dispatch_queue_create("ipadscreen.h264.input", DISPATCH_QUEUE_SERIAL);
    _statsTime = CFAbsoluteTimeGetCurrent();
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(drawFrame:)];
    [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(inactive:)
        name:UIApplicationWillResignActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(becameActive:)
        name:UIApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(audioInterrupted:)
        name:AVAudioSessionInterruptionNotification object:[AVAudioSession sharedInstance]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(pasteboardChanged:)
        name:UIPasteboardChangedNotification object:[UIPasteboard generalPasteboard]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(batteryLevelChanged:)
        name:UIDeviceBatteryLevelDidChangeNotification object:[UIDevice currentDevice]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(batteryLevelChanged:)
        name:UIDeviceBatteryStateDidChangeNotification object:[UIDevice currentDevice]];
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
    [self layoutRemoteOverlays];
}

- (void)inactive:(NSNotification *)note {
    [self releaseTouch];
    [self finishScroll:IPSScrollCancelled];
    [_regionSelection cancel];
    _focusRequest++;
    [_audio setPlaying:NO bufferDuration:0];
    [_brightness setForeground:NO];
    [self sendBrightnessSubscription];
    [self updateBrightnessSettings];
    _displayLink.paused = YES;
}

- (void)becameActive:(NSNotification *)note {
    _displayLink.paused = NO;
    [self pasteboardChanged:nil];
    [self updateAudioPlayback];
    [_brightness setForeground:YES];
    [self sendBrightnessSubscription];
    [self updateBrightnessSettings];
    [self batteryLevelChanged:nil];
}

- (void)audioInterrupted:(NSNotification *)note {
    BOOL began = [[note.userInfo objectForKey:AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] ==
        AVAudioSessionInterruptionTypeBegan;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (began) [_audio setPlaying:NO bufferDuration:0];
        else [self updateAudioPlayback];
    });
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
        if (_hasShownVideo) {
            _label.text = @"Waiting for the Mac stream to resume…";
            _label.hidden = NO;
        }
        _focusRequest++;
        _remoteControls = NO;
        [self setBatteryFeatures:0];
        _clipboardEnabled = NO;
        [self resetAudioControl];
        [self resetDisplayControl];
    });
    uint8_t controls = RemoteControlVersion;
    [self send:'c' bytes:&controls length:1 epoch:epoch];
    [self send:'d' bytes:NULL length:0 epoch:epoch];
    [self send:'a' bytes:NULL length:0 epoch:epoch];
    [self send:'b' bytes:NULL length:0 epoch:epoch];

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
            if (_hasShownVideo) _label.text = @"Waiting for the Mac stream to resume…";
            _label.hidden = NO;
            _remoteControls = NO;
            [self setBatteryFeatures:0];
            _clipboardEnabled = NO;
            [self resetAudioControl];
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

- (void)settingsPanelDidChangeBrightnessOptions:(NSUInteger)options {
    _brightness.options = options;
    [self sendBrightnessSubscription];
    [self updateBrightnessSettings];
}

- (void)settingsPanelDidRequestBrightnessMatch {
    if (![_brightness beginMatch]) return;
    [self enqueue:'l' data:[NSData data]];
    [self updateBrightnessSettings];
}

- (void)settingsPanelDidRequestBrightnessReset {
    [_brightness resetMatch];
    [self updateBrightnessSettings];
}

- (void)sendBrightnessSubscription {
    if (!_remoteControls) return;
    uint8_t value = _brightness.subscription;
    [self enqueue:'l' data:[NSData dataWithBytes:&value length:1]];
}

- (void)updateBrightnessSettings {
    [_panel setBrightnessOptions:_brightness.options detail:_brightness.detail
                         canMatch:_brightness.canMatch canReset:_brightness.canReset];
}

- (void)settingsPanelDidChangeSystemAudio:(BOOL)enabled {
    if (!_extendedControls) return;
    uint8_t value = enabled ? 1 : 0;
    [self enqueue:'a' data:[NSData dataWithBytes:&value length:1]];
}

- (void)updateAudioPlayback {
    [_socketLock lock];
    BOOL usb = _currentUSB;
    [_socketLock unlock];
    BOOL active = [UIApplication sharedApplication].applicationState == UIApplicationStateActive;
    [_audio setPlaying:_systemAudioEnabled && active bufferDuration:usb ? 0.045 : 0.065];
}

- (void)resetAudioControl {
    _extendedControls = _systemAudioEnabled = NO;
    [_audio setPlaying:NO bufferDuration:0];
    [_panel setSystemAudio:NO available:NO];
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
    BOOL needKeyframe = YES, audioEnabled = NO;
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
            if (kind == 'a' && size == 1 && bytes[0] <= 1) {
                BOOL enabled = bytes[0] != 0;
                if (audioEnabled != enabled) {
                    audioEnabled = enabled;
                    [_frameLock lock];
                    [self discardPictures];
                    [_frameLock unlock];
                }
                dispatch_async(dispatch_get_main_queue(), ^{ [self remoteRecord:kind data:payload epoch:epoch]; });
                continue;
            }
            if (kind == 'U' && audioEnabled && size > 4 && size <= 4 + 2 * StreamAudioMaxFrames && !(size & 1)) {
                [_audio enqueuePCM:bytes + 4 frames:(size - 4) / 2 timestamp:read32(bytes)];
                [_frameLock lock];
                _receivedBytes += networkBytes;
                [_frameLock unlock];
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
                (kind == 'b' && size >= 3 && size <= 19 && (size & 1) && bytes[0] <= 1) ||
                (kind == 'D' && size && size <= MaxDisplayListBytes) ||
                (kind == 'l' && size == 3 && (bytes[0] & 0x7f) <= 2) ||
                (kind == 'f' && (size == 4 || size == 5 || (size == 9 && bytes[4] == 3) || size == 13)) ||
                (kind == 'p' && size <= MaxClipboardBytes)) {
                dispatch_async(dispatch_get_main_queue(), ^{ [self remoteRecord:kind data:payload epoch:epoch]; });
                continue;
            }
            if (kind == 'H' && size >= 11 && size <= 1024) {
                [decoder release];
                decoder = [[H264Decoder alloc] initWithConfiguration:[payload subdataWithRange:NSMakeRange(4, size - 4)]
                    width:(bytes[0] << 8) | bytes[1] height:(bytes[2] << 8) | bytes[3] output:self];
                if (!decoder) break;
                needKeyframe = YES;
            } else if (((kind == 'V' && size > 5) || (kind == 'v' && audioEnabled && size > 9)) && decoder) {
                uint32_t sequence = read32(bytes);
                BOOL timed = kind == 'v';
                NSUInteger header = timed ? 9 : 5;
                CMTime time = timed ? CMTimeMake(read32(bytes + 5), StreamAudioRate) : CMTimeMake(sequence, 60);
                BOOL keyframe = (bytes[4] & 1) != 0;
                CGRect region = IPSFullVideoRegion();
                if (bytes[4] & 2) {
                    if (size <= header + 8) break;
                    region = readZoomRegion(bytes + header);
                    if (CGRectIsNull(region)) break;
                    header += 8;
                }
                CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
                BOOL tried = !needKeyframe || keyframe;
                BOOL success = tried && [decoder decode:[payload subdataWithRange:NSMakeRange(header, size - header)]
                                                 sequence:sequence presentationTime:time keyframe:keyframe region:region];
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
    while (_pictureCount) CVPixelBufferRelease([self takePicture].buffer);
    _primed = NO;
}

- (void)decoder:(H264Decoder *)decoder didDecode:(CVPixelBufferRef)buffer
    presentationTime:(CMTime)time region:(CGRect)region {
    BOOL timed = time.timescale == StreamAudioRate;
    unsigned depth = timed ? TimedPictureQueueDepth : PictureQueueDepth;
    [_frameLock lock];
    while (_pictureCount >= depth) {
        CVPixelBufferRelease([self takePicture].buffer);
        _dropped++;
    }
    if (!_pictureCount) _firstArrival = CFAbsoluteTimeGetCurrent();
    _pictures[(_firstPicture + _pictureCount++) % TimedPictureQueueDepth] =
        (Picture){CVPixelBufferRetain(buffer), (uint32_t)time.value, timed, region};
    _decoded++;
    [_frameLock unlock];
}

// Called with _frameLock held.
- (Picture)takePicture {
    Picture picture = _pictures[_firstPicture];
    _firstPicture = (_firstPicture + 1) % TimedPictureQueueDepth;
    _pictureCount--;
    return picture;
}

- (NSTimeInterval)picturePresentationTime:(Picture)picture {
    return picture.timed ? [_audio presentationTime:picture.timestamp] : 0;
}

- (void)drawFrame:(CADisplayLink *)link {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    _refreshes++;
    [_frameLock lock];
    Picture picture = {0};
    uint32_t presentation = 0;
    unsigned presentationEpoch = 0;
    if (!_pictureCount) {
        _primed = NO;
    } else {
        double due = [self picturePresentationTime:_pictures[_firstPicture]];
        double deadline = due ? CACurrentMediaTime() + link.duration : 0;
        // Give a short network burst time to drain at the normal refresh rate.
        while (due && due < deadline - 3 * link.duration && _pictureCount > PictureQueueDepth) {
            Picture next = _pictures[(_firstPicture + 1) % TimedPictureQueueDepth];
            double nextDue = [self picturePresentationTime:next];
            if (!nextDue || nextDue > deadline) break;
            CVPixelBufferRelease([self takePicture].buffer);
            _dropped++;
            due = nextDue;
        }
        // ScreenCaptureKit can deliver audio later than video. Keep picture
        // latency bounded if waiting for that clock would fill the decoder queue.
        BOOL ready = due ? (due <= deadline || _pictureCount >= TimedPictureHighWater) :
            (_primed || _pictureCount > 1 || now - _firstArrival >= 0.024);
        if (ready) {
            _primed = YES;
            picture = [self takePicture];
            presentation = _displayToPresent;
            presentationEpoch = _displayPresentationEpoch;
        }
    }
    [_frameLock unlock];
    if (picture.buffer) {
        if (presentation && presentation != _displayPresented) [self resetRegionZoom];
        CGSize previousSize = _picture.videoSize;
        BOOL drawn = [_picture displayVideo:picture.buffer region:picture.region];
        if (!CGSizeEqualToSize(previousSize, _picture.videoSize)) {
            [_regionSelection cancel];
            [self layoutRemoteOverlays];
        }
        if (drawn) {
            _shown++;
            _drawTotal += CFAbsoluteTimeGetCurrent() - now;
            _hasShownVideo = YES;
            _label.hidden = !(_displayFlags & DisplayWaitingForSaved);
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
        CVPixelBufferRelease(picture.buffer);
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
                        mbps:mbps dropped:drop frameSize:_picture.videoSize];
    if (_label.hidden == NO)
        _label.text = suspended ? @"Disconnected · Swipe inward from either edge to reconnect" :
            _hasShownVideo ? @"Waiting for the Mac stream to resume…" :
            [status isEqualToString:@"Pair over USB"] ?
            @"Start RePadoMac and connect USB to pair" : @"Waiting for RePadoMac on the Mac";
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

- (void)settingsPanelDidSelectBitrate:(NSUInteger)kbps link:(NSUInteger)link {
    uint8_t bytes[] = { (uint8_t)link, (uint8_t)(kbps >> 8), (uint8_t)kbps };
    [self enqueue:'b' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
}

- (void)openMacScreen {
    if (!(_displayFlags & DisplayWaitingForSaved)) return;
    uint8_t primary = 2;
    [self enqueue:'d' data:[NSData dataWithBytes:&primary length:1]];
}

- (void)remoteRecord:(uint8_t)kind data:(NSData *)data epoch:(unsigned)epoch {
    if (![self hasEpoch:epoch]) return;
    if (kind == 'c') {
        BOOL firstControls = !_remoteControls;
        _remoteControls = YES;
        if (firstControls) [self sendBrightnessSubscription];
        uint8_t flags = ((const uint8_t *)data.bytes)[1];
        [self setBatteryFeatures:flags & (BatteryReporting | BatteryPowerReporting)];
        if (firstControls && (flags & DisplayListReporting)) [self enqueue:'D' data:[NSData data]];
        _clipboardEnabled = (flags & 1) != 0;
        _supportsScrollPhases = (flags & ScrollPhases) != 0;
        _supportsPointerModifiers = (flags & PointerModifiers) != 0;
        _supportsSharpZoom = (flags & SharpRegionZoom) != 0;
        if (_clipboardEnabled) {
            if (_clipboardTracked) [self pasteboardChanged:nil];
            else _pasteboardChangeCount = [UIPasteboard generalPasteboard].changeCount;
        }
        _clipboardTracked = _clipboardEnabled;
    } else if (kind == 'a') {
        _extendedControls = YES;
        _systemAudioEnabled = ((const uint8_t *)data.bytes)[0] != 0;
        [_panel setSystemAudio:_systemAudioEnabled available:YES];
        [self updateAudioPlayback];
    } else if (kind == 'b') {
        const uint8_t *bytes = data.bytes;
        NSMutableArray *presets = [NSMutableArray array];
        for (NSUInteger i = 3; i < data.length; i += 2) {
            [presets addObject:@(read16(bytes + i))];
        }
        [_panel setStreamBitrate:read16(bytes + 1) link:bytes[0] presets:presets];
    } else if (kind == 'l') {
        const uint8_t *bytes = data.bytes;
        [_brightness receiveMode:bytes[0] & 0x7f level:read16(bytes + 1) snapshot:(bytes[0] & 0x80) != 0];
        [self updateBrightnessSettings];
    } else if (kind == 'D') {
        [self applyDisplayList:data];
    } else if (kind == 'd') {
        const uint8_t *bytes = data.bytes;
        uint32_t marker = read32(bytes + 1);
        BOOL sourceChanged = (marker && marker != _displayPresented) ||
            (_displayFlags && ((_displayFlags ^ bytes[0]) & DisplayShowingBuiltIn));
        if (sourceChanged) [self resetRegionZoom];
        BOOL wasMissing = (_displayFlags & DisplayWaitingForSaved) != 0;
        _displayFlags = bytes[0];
        BOOL missing = (_displayFlags & DisplayWaitingForSaved) != 0;
        _waitingForDisplay = missing || (marker && marker != _displayPresented);
        _picture.hidden = missing;
        _openMacScreen.hidden = !missing;
        if (missing) {
            [self hideRemoteKeyboard];
            [self setRemoteKeysVisible:NO];
            _label.text = @"Waiting for your last display to return…";
            _label.hidden = NO;
        } else if (wasMissing) {
            _label.text = @"Waiting for the Mac stream to resume…";
        }
        if (_waitingForDisplay) _scrollActive = NO;
        [_brightness setDisplayReady:!_waitingForDisplay];
        [self updateDisplayMenu];
        if (_displayFlags & DisplaySwitchFailed) {
            UIAlertView *alert = [[[UIAlertView alloc] initWithTitle:@"Display unavailable"
                message:@"The Mac could not start capturing that display." delegate:nil
                cancelButtonTitle:@"OK" otherButtonTitles:nil] autorelease];
            [alert show];
        }
    } else if (kind == 'f' && _remoteControls && !_waitingForDisplay && !_panel.isOpen &&
               read32(data.bytes) == _focusRequest && [UIApplication sharedApplication].applicationState == UIApplicationStateActive) {
        [self applyFocus:data];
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
    _supportsSharpZoom = NO;
    [self resetRegionZoom];
    _supportsScrollPhases = _scrollActive = NO;
    _supportsPointerModifiers = NO;
    [_brightness resetHost];
    [self updateBrightnessSettings];
    _waitingForDisplay = NO;
    _displayFlags = 0;
    _openMacScreen.hidden = YES;
    _picture.hidden = NO;
    [_panel setStreamBitrate:0 link:0 presets:nil];
    [_displayOptions release];
    _displayOptions = nil;
    _activeDisplayID = _lastPhysicalDisplayID = 0;
    _displayPresented = 0;
    _hasTap = _hasManualPointer = NO;
    _field = CGRectNull;
    [self layoutRemoteOverlays];
    [self updateDisplayMenu];
}

- (void)applyDisplayList:(NSData *)data {
    id decoded = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![decoded isKindOfClass:[NSDictionary class]]) return;
    NSArray *options = [decoded objectForKey:@"displays"];
    NSNumber *selected = [decoded objectForKey:@"selected"];
    NSNumber *lastPhysical = [decoded objectForKey:@"lastPhysical"];
    if (![options isKindOfClass:[NSArray class]] || ![selected isKindOfClass:[NSNumber class]] ||
        ![lastPhysical isKindOfClass:[NSNumber class]] || selected.unsignedLongLongValue > UINT32_MAX ||
        lastPhysical.unsignedLongLongValue > UINT32_MAX) return;
    NSMutableSet *identifiers = [NSMutableSet set];
    NSUInteger virtualCount = 0;
    for (id option in options) {
        if (![option isKindOfClass:[NSDictionary class]]) return;
        NSNumber *identifier = [option objectForKey:@"id"];
        NSString *name = [option objectForKey:@"name"];
        NSNumber *isVirtual = [option objectForKey:@"isVirtual"];
        if (![identifier isKindOfClass:[NSNumber class]] || !identifier.unsignedLongLongValue ||
            identifier.unsignedLongLongValue > UINT32_MAX || [identifiers containsObject:identifier] ||
            ![name isKindOfClass:[NSString class]] || ![isVirtual isKindOfClass:[NSNumber class]]) return;
        [identifiers addObject:identifier];
        if (isVirtual.boolValue) virtualCount++;
    }

    NSMutableArray *choices = [NSMutableArray arrayWithCapacity:options.count];
    for (NSDictionary *option in options) {
        if (virtualCount == 1 && [[option objectForKey:@"isVirtual"] boolValue]) {
            NSMutableDictionary *named = [NSMutableDictionary dictionaryWithDictionary:option];
            [named setObject:@"Extended display" forKey:@"name"];
            [choices addObject:named];
        } else {
            [choices addObject:option];
        }
    }
    [_displayOptions release];
    _displayOptions = [choices copy];
    _activeDisplayID = selected.unsignedIntValue;
    _lastPhysicalDisplayID = lastPhysical.unsignedIntValue;
    [self updateDisplayMenu];
}

- (NSDictionary *)alternateDisplay {
    for (NSDictionary *choice in _displayOptions) {
        if ([[choice objectForKey:@"id"] unsignedIntValue] != _activeDisplayID) return choice;
    }
    return nil;
}

- (void)updateDisplayMenu {
    _wheel.showingMacBook = (_displayFlags & DisplayShowingBuiltIn) != 0;
    if (_displayOptions) {
        NSUInteger physicalCount = 0;
        for (NSDictionary *choice in _displayOptions) {
            if (![[choice objectForKey:@"isVirtual"] boolValue]) physicalCount++;
        }
        BOOL expand = physicalCount > 1 || _displayOptions.count > 2;
        NSDictionary *alternative = [self alternateDisplay];
        BOOL missing = (_displayFlags & DisplayWaitingForSaved) != 0;
        _wheel.offersDisplaySwitch = missing ? _displayOptions.count > 0 :
            (!_waitingForDisplay && _displayOptions.count > 1 && alternative != nil);
        _wheel.displayChoices = _wheel.offersDisplaySwitch && (expand || missing) ? _displayOptions : nil;
        if (expand || missing) _wheel.displayTitle = @"Displays";
        else if ([[alternative objectForKey:@"isVirtual"] boolValue]) _wheel.displayTitle = @"Virtual";
        else if (_displayFlags & DisplayBuiltInAvailable) _wheel.displayTitle = @"MacBook";
        else _wheel.displayTitle = [alternative objectForKey:@"name"];
        return;
    }
    _wheel.displayChoices = nil;
    _wheel.displayTitle = nil;
    uint8_t alternative = _wheel.showingMacBook ? DisplayVirtualAvailable : DisplayBuiltInAvailable;
    _wheel.offersDisplaySwitch = !_waitingForDisplay && (_displayFlags & alternative) != 0;
}

- (void)requestDisplaySwitch:(uint8_t)kind data:(NSData *)data {
    if (_waitingForDisplay && !(_displayFlags & DisplayWaitingForSaved)) return;
    [self resetRegionZoom];
    [self hideRemoteKeyboard];
    [self setRemoteKeysVisible:NO];
    _waitingForDisplay = YES;
    [_brightness setDisplayReady:NO];
    _hasTap = _hasManualPointer = NO;
    _field = CGRectNull;
    [self updateDisplayMenu];
    [self enqueue:kind data:data];
}

- (void)remoteDisplaySelected:(uint32_t)identifier {
    if (!_wheel.offersDisplaySwitch || !identifier ||
        (identifier == _activeDisplayID && !(_displayFlags & DisplayWaitingForSaved))) return;
    for (NSDictionary *choice in _displayOptions) {
        if ([[choice objectForKey:@"id"] unsignedIntValue] == identifier) {
            uint32_t target = htonl(identifier);
            [self requestDisplaySwitch:'D' data:[NSData dataWithBytes:&target length:sizeof(target)]];
            return;
        }
    }
}

- (void)displayedSource:(uint32_t)marker epoch:(unsigned)epoch {
    [_frameLock lock];
    if (_displayToPresent == marker && _displayPresentationEpoch == epoch) _displayToPresent = 0;
    [_frameLock unlock];
    if (![self hasEpoch:epoch]) return;
    _displayPresented = marker;
    _waitingForDisplay = (_displayFlags & DisplayWaitingForSaved) != 0;
    [_brightness setDisplayReady:!_waitingForDisplay];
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

- (void)setBatteryFeatures:(uint8_t)features {
    BOOL enabled = (features & BatteryReporting) != 0;
    if (!enabled) features = 0;
    if (_batteryFeatures == features) return;
    _batteryFeatures = features;
    _lastBatteryReport = -1;
    [UIDevice currentDevice].batteryMonitoringEnabled = enabled;
    if (enabled) [self batteryLevelChanged:nil];
}

- (void)batteryLevelChanged:(NSNotification *)notification {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self batteryLevelChanged:nil]; });
        return;
    }
    if (!_batteryFeatures) return;
    UIDevice *device = [UIDevice currentDevice];
    float level = device.batteryLevel;
    uint8_t value = level >= 0 && level <= 1 ? (uint8_t)lroundf(level * 100) : UINT8_MAX;
    UIDeviceBatteryState state = device.batteryState;
    if (value != UINT8_MAX && (_batteryFeatures & BatteryPowerReporting) &&
        (state == UIDeviceBatteryStateCharging || state == UIDeviceBatteryStateFull)) {
        value |= 0x80;
    }
    if (_lastBatteryReport == value) return;
    _lastBatteryReport = value;
    [self enqueue:'j' data:[NSData dataWithBytes:&value length:sizeof(value)]];
}

- (CGRect)fallbackField {
    if (_hasTap) return (CGRect){_lastTap, CGSizeZero};
    return _hasManualPointer ? (CGRect){_manualPointer, CGSizeZero} : CGRectNull;
}

- (void)requestFocusRequiringHit:(BOOL)hit includePointer:(BOOL)pointer {
    _focusRefresh++;
    if (!_remoteControls || _waitingForDisplay || (!_extendedControls && !hit)) return;
    uint8_t bytes[9] = {0};
    uint32_t request = htonl(++_focusRequest);
    memcpy(bytes, &request, sizeof(request));
    if (_hasTap) {
        put16(bytes + 4, (uint16_t)(_lastTap.x * 65535));
        put16(bytes + 6, (uint16_t)(_lastTap.y * 65535));
    }
    bytes[8] = (hit ? 1 : 0) | (_hasTap ? 2 : 0) | (pointer && !_hasTap ? 4 : 0);
    [self enqueue:'f' data:[NSData dataWithBytes:bytes length:_extendedControls ? 9 : 8]];
}

- (void)applyFocus:(NSData *)data {
    const uint8_t *bytes = data.bytes;
    uint8_t state = data.length == 4 ? 1 : bytes[4];
    BOOL open = _keyboard.isFirstResponder;
    if (state == 1) {
        if (data.length == 13) {
            CGFloat left = read16(bytes + 5) / 65535.0, top = read16(bytes + 7) / 65535.0;
            CGFloat right = read16(bytes + 9) / 65535.0, bottom = read16(bytes + 11) / 65535.0;
            _field = CGRectMake(left, top, MAX(0, right - left), MAX(0, bottom - top));
        } else {
            _field = [self fallbackField];
        }
        if (!open) {
            _keyboardOpenedManually = NO;
            [_keyboard becomeFirstResponder];
        }
    } else if (open) {
        if (state == 3 && data.length == 9 && _keyboardOpenedManually) {
            _manualPointer = CGPointMake(read16(bytes + 5) / 65535.0, read16(bytes + 7) / 65535.0);
            _hasManualPointer = YES;
        }
        // A manually opened keyboard keeps its anchor when an editor exposes no editable AX element.
        _field = _keyboardOpenedManually || state == 2 ? [self fallbackField] : CGRectNull;
    }
    if (open) [self animateRemoteOverlays:nil];
}

- (void)refreshFocusAfterKey {
    if (!_keyboard.isFirstResponder || !_extendedControls) return;
    NSUInteger refresh = ++_focusRefresh;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (refresh == _focusRefresh && _keyboard.isFirstResponder) [self requestFocusRequiringHit:NO includePointer:NO];
    });
}

- (void)hideRemoteKeyboard {
    _focusRequest++;
    _focusRefresh++;
    _keyboardOpenedManually = _hasManualPointer = NO;
    if (_keyboard.isFirstResponder) [_keyboard resignFirstResponder];
}

- (void)setRemoteKeysVisible:(BOOL)visible {
    _keys.hidden = !visible;
    if (!visible) [_keys resetModifiers];
}

- (void)settingsPanelDidChangeAutoShowKeys:(BOOL)enabled {
    _autoShowKeys = enabled;
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:@"AutoShowKeys"];
    if (enabled && _keyboardVisible) [self setRemoteKeysVisible:YES];
    [self animateRemoteOverlays:nil];
}

- (void)settingsPanelDidChangeScrollSensitivity:(CGFloat)percent acceleration:(BOOL)enabled {
    CGFloat scrollSensitivity = percent * ScrollSensitivityPerPercent;
    _scrollSensitivity = scrollSensitivity / 100.0;
    _scrollAcceleration = enabled;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setDouble:scrollSensitivity forKey:ScrollSensitivityKey];
    [defaults setBool:enabled forKey:ScrollAccelerationKey];
}

- (void)beginRegionSelection {
    if (_waitingForDisplay || !_label.hidden) return;
    CGRect visible = _video.bounds;
    CGRect keyboard = [self keyboardInView];
    if (!CGRectIsNull(keyboard)) {
        CGFloat bottom = _keys.hidden ? CGRectGetMinY(keyboard) : CGRectGetMinY(_keys.frame);
        visible.size.height = MAX(0, bottom - visible.origin.y);
    }
    CGRect limit = CGRectIntersection([self presentedVideoRect], visible);
    if (CGRectIsEmpty(limit)) return;
    for (UIGestureRecognizer *recognizer in _video.gestureRecognizers) {
        if (recognizer.enabled) {
            recognizer.enabled = NO;
            recognizer.enabled = YES;
        }
    }
    [_regionSelection beginWithinRect:limit];
}

- (void)setZoomRegion:(CGRect)region {
    uint8_t bytes[8];
    BOOL full = CGRectEqualToRect(region, IPSFullVideoRegion());
    if (_supportsSharpZoom && !full) {
        writeZoomRegion(region, bytes);
        region = readZoomRegion(bytes);
        if (CGRectIsNull(region)) return;
    }
    if (CGRectEqualToRect(_picture.sourceRegion, region)) return;
    [self releaseTouch];
    [self finishScroll:IPSScrollCancelled];
    _picture.sourceRegion = region;
    _wheel.regionZoomed = !CGRectEqualToRect(_picture.sourceRegion, IPSFullVideoRegion());
    [self layoutRemoteOverlays];
    if (_supportsSharpZoom) [self enqueue:'z' data:full ? [NSData data] : [NSData dataWithBytes:bytes length:sizeof(bytes)]];
}

- (void)resetRegionZoom {
    [_regionSelection cancel];
    [self setZoomRegion:IPSFullVideoRegion()];
}

- (void)remoteRegionSelected:(CGRect)rect {
    CGRect viewport = [self presentedVideoRect];
    if (CGRectIsEmpty(viewport)) return;
    CGRect region = _picture.sourceRegion;
    CGPoint start = IPSSourcePoint(rect.origin, viewport, region);
    CGPoint end = IPSSourcePoint(CGPointMake(CGRectGetMaxX(rect), CGRectGetMaxY(rect)), viewport, region);
    if (end.x > start.x && end.y > start.y)
        [self setZoomRegion:CGRectMake(start.x, start.y, end.x - start.x, end.y - start.y)];
}

- (void)remoteMenuSelected:(IPSRemoteMenuAction)action {
    [self releaseTouch];
    [self finishScroll:IPSScrollCancelled];
    switch (action) {
        case IPSRemoteMenuKeyboard:
            if (_keyboard.isFirstResponder) [self hideRemoteKeyboard];
            else if (_remoteControls) {
                _keyboardOpenedManually = YES;
                _hasManualPointer = NO;
                _field = [self fallbackField];
                if ([_keyboard becomeFirstResponder]) [self requestFocusRequiringHit:NO includePointer:YES];
                else _keyboardOpenedManually = NO;
            }
            break;
        case IPSRemoteMenuKeys:
            [self setRemoteKeysVisible:_keys.hidden];
            [self animateRemoteOverlays:nil];
            break;
        case IPSRemoteMenuSettings:
            [self hideRemoteKeyboard];
            [self setRemoteKeysVisible:NO];
            [_panel open];
            break;
        case IPSRemoteMenuRegionZoom:
            if (_wheel.regionZoomed) [self resetRegionZoom];
            else [self beginRegionSelection];
            break;
        case IPSRemoteMenuDisplay: {
            if (!_wheel.offersDisplaySwitch) break;
            if (_displayOptions) {
                uint32_t target = _wheel.displayChoices.count ? _lastPhysicalDisplayID :
                    [[[self alternateDisplay] objectForKey:@"id"] unsignedIntValue];
                [self remoteDisplaySelected:target];
                break;
            }
            uint8_t target = _wheel.showingMacBook ? 0 : 1;
            [self requestDisplaySwitch:'d' data:[NSData dataWithBytes:&target length:1]];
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
            [self setBatteryFeatures:0];
            [self resetAudioControl];
            [self resetDisplayControl];
            [_socketLock lock];
            _suspended = YES;
            if (_socket >= 0) shutdown(_socket, SHUT_RDWR);
            [_socketLock unlock];
            _wheel.disconnected = YES;
            _label.hidden = NO;
            _label.text = @"Disconnected · Swipe inward from either edge to reconnect";
            break;
    }
}

- (CGRect)keyboardInView {
    if (!_keyboardVisible || !_video.window) return CGRectNull;
    CGRect window = [_video.window convertRect:_keyboardScreenFrame fromWindow:nil];
    return CGRectIntersection([_video convertRect:window fromView:_video.window], _video.bounds);
}

- (void)layoutRemoteOverlays {
    CGRect bounds = _video.bounds;
    CGRect keyboard = [self keyboardInView];
    CGFloat bottom = CGRectIsNull(keyboard) ? CGRectGetMaxY(bounds) : CGRectGetMinY(keyboard);
    _keys.center = CGPointMake(CGRectGetMidX(bounds), bottom - 8 - _keys.bounds.size.height / 2);
    _wheel.keyboardTop = CGRectIsNull(keyboard) ? 0 : bottom;

    CGFloat shift = 0;
    CGRect fit = [_picture videoRect];
    if (!CGRectIsNull(keyboard) && !CGRectIsNull(_field) && !CGRectIsEmpty(fit)) {
        CGRect field = IPSProjectSourceRect(_field, fit, _picture.sourceRegion);
        // A tap is the fallback when the Mac cannot report field bounds.
        if (CGRectIsEmpty(field)) field = CGRectInset(field, -6, -16);
        if (_wheel.regionZoomed) field = CGRectIntersection(field, fit);
        CGRect keys = _keys.hidden ? CGRectNull : _keys.frame;
        if (CGRectIntersectsRect(field, keyboard) || CGRectIntersectsRect(field, keys)) {
            CGFloat visibleBottom = bottom;
            if (CGRectGetMinX(field) < CGRectGetMaxX(keys) && CGRectGetMaxX(field) > CGRectGetMinX(keys))
                visibleBottom = CGRectGetMinY(keys);
            shift = MAX(0, CGRectGetMaxY(field) - visibleBottom);
        }
    }
    _picture.transform = CGAffineTransformMakeTranslation(0, -shift);
}

- (void)keyboardFrameChanged:(NSNotification *)note {
    if (!_keyboard.isFirstResponder) return;
    [_regionSelection cancel];
    _keyboardScreenFrame = [[note.userInfo objectForKey:UIKeyboardFrameEndUserInfoKey] CGRectValue];
    BOOL wasVisible = _keyboardVisible;
    _keyboardVisible = YES;
    _keyboardVisible = !CGRectIsEmpty([self keyboardInView]);
    if (_autoShowKeys && wasVisible != _keyboardVisible) [self setRemoteKeysVisible:_keyboardVisible];
    [self animateRemoteOverlays:note.userInfo];
}

- (void)keyboardHidden:(NSNotification *)note {
    if (!_keyboardVisible && !_keyboard.isFirstResponder) return;
    [_regionSelection cancel];
    _focusRequest++;
    _focusRefresh++;
    _keyboardVisible = _keyboardOpenedManually = _hasManualPointer = NO;
    _field = CGRectNull;
    if (_autoShowKeys) [self setRemoteKeysVisible:NO];
    [self animateRemoteOverlays:note.userInfo];
}

- (void)animateRemoteOverlays:(NSDictionary *)info {
    NSTimeInterval duration = info ? [[info objectForKey:UIKeyboardAnimationDurationUserInfoKey] doubleValue] : 0.2;
    UIViewAnimationOptions curve = [[info objectForKey:UIKeyboardAnimationCurveUserInfoKey] integerValue] << 16;
    [UIView animateWithDuration:duration delay:0 options:curve | UIViewAnimationOptionBeginFromCurrentState |
        UIViewAnimationOptionAllowUserInteraction animations:^{ [self layoutRemoteOverlays]; } completion:nil];
}

- (CGRect)presentedVideoRect {
    CALayer *layer = (CALayer *)[_picture.layer presentationLayer] ?: _picture.layer;
    CGRect fit = [_picture videoRect];
    return CGRectOffset(fit, layer.frame.origin.x, layer.frame.origin.y);
}

- (void)remoteKeyPressed:(uint8_t)key {
    if (!_remoteControls) return;
    uint8_t bytes[] = {key, _keys.modifiers};
    [self enqueue:'k' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
    [self refreshFocusAfterKey];
}

- (void)remoteKeyboardInserted:(NSString *)text {
    if (!_remoteControls || !text.length) return;
    [self refreshFocusAfterKey];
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
    return _regionSelection.hidden && !_panel.isOpen && ![touch.view isDescendantOfView:_panel] &&
        ![touch.view isDescendantOfView:_keys] && (r == _wheel.edgeSwipe || !_waitingForDisplay);
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)r {
    if (!_regionSelection.hidden || _panel.isOpen) return NO;
    if (r == _wheel.edgeSwipe) return YES;
    if (!_label.hidden || _waitingForDisplay) return NO;
    if ([r isKindOfClass:[IPSRemoteGestures class]]) {
        IPSRemoteGestures *gesture = (IPSRemoteGestures *)r;
        if (gesture.remoteAction <= IPSRemoteGestureShowDesktop) return YES;
        return CGRectContainsPoint([self presentedVideoRect], gesture.remotePoint);
    }
    return CGRectContainsPoint([self presentedVideoRect], [r locationInView:_video]);
}

- (void)coordinates:(CGPoint)point into:(uint8_t *)out {
    CGPoint source = IPSSourcePoint(point, [self presentedVideoRect], _picture.sourceRegion);
    put16(out, (uint16_t)(source.x * 65535));
    put16(out + 2, (uint16_t)(source.y * 65535));
}

- (NSUInteger)mousePacket:(uint8_t *)bytes phase:(uint8_t)phase point:(CGPoint)point {
    bytes[0] = phase;
    [self coordinates:point into:bytes + 1];
    uint8_t modifiers = phase == 0 && _supportsPointerModifiers ? _keys.modifiers : 0;
    if (!modifiers) return 5;
    bytes[5] = modifiers;
    return 6;
}

- (void)mouse:(uint8_t)phase point:(CGPoint)point {
    uint8_t bytes[6];
    NSUInteger length = [self mousePacket:bytes phase:phase point:point];
    [self enqueue:'T' data:[NSData dataWithBytes:bytes length:length]];
}

- (void)releaseTouch {
    if (_mouseDown) { [self mouse:2 point:_lastDown]; _mouseDown = NO; }
}

- (void)tap:(UITapGestureRecognizer *)r {
    [self tapAt:[r locationInView:_video]];
}

- (void)tapAt:(CGPoint)p {
    uint8_t bytes[6];
    NSUInteger length = [self mousePacket:bytes phase:0 point:p];
    [self enqueue:'T' data:[NSData dataWithBytes:bytes length:length]];
    bytes[0] = 2;
    [self enqueue:'T' data:[NSData dataWithBytes:bytes length:5]];
    _lastTap = CGPointMake(read16(bytes + 1) / 65535.0, read16(bytes + 3) / 65535.0);
    _hasTap = YES;
    BOOL open = _keyboard.isFirstResponder;
    if (open && _keyboardOpenedManually) {
        _field = [self fallbackField];
        [self animateRemoteOverlays:nil];
    }
    [self requestFocusRequiringHit:!open includePointer:NO];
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
    if (r.remoteAction == IPSRemoteGestureScroll) {
        [self handleScrollGesture:r];
        return;
    }
    if (r.state == UIGestureRecognizerStateBegan || r.state == UIGestureRecognizerStateChanged) {
        if (r.remoteAction == IPSRemoteGestureZoom) [self zoomBy:r.zoom at:r.remotePoint];
    }
    if (r.state != UIGestureRecognizerStateRecognized) return;
    if (r.remoteAction == IPSRemoteGestureRightClick) {
        [self rightClick:r.remotePoint];
    } else if (r.remoteAction <= IPSRemoteGestureShowDesktop) {
        [self resetRegionZoom];
        if (!_remoteControls) return;
        uint8_t bytes[5] = {(uint8_t)r.remoteAction};
        [self coordinates:r.remotePoint into:bytes + 1];
        [self enqueue:'g' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
    }
}

- (void)handleScrollGesture:(IPSRemoteGestures *)gesture {
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
            [self finishScroll:IPSScrollCancelled];
            _scrollActive = YES;
            _phasedScroll = _supportsScrollPhases;
            _scrollPoint = gesture.remotePoint;
            _scrollRemainder = CGPointZero;
            if (_phasedScroll) [self sendScrollX:0 y:0 at:_scrollPoint phase:IPSScrollBegan];
            break;
        case UIGestureRecognizerStateChanged: {
            if (!_scrollActive || _waitingForDisplay) break;
            CGPoint delta = gesture.delta;
            CGFloat scale = _scrollSensitivity;
            if (_scrollAcceleration && gesture.scrollInterval > 0) {
                CGFloat speed = hypot(delta.x, delta.y) / gesture.scrollInterval;
                // Linear below 160 points/s, smoothly reaching at most 2× at 800 points/s.
                CGFloat ramp = MAX(0, MIN(1, (speed - 160) / 640));
                scale *= 1 + ramp * ramp * (3 - 2 * ramp);
            }
            if (_wheel.regionZoomed) {
                CGRect region = _picture.sourceRegion;
                CGRect full = IPSFitVideoRegion(_picture.bounds, _picture.videoSize, IPSFullVideoRegion());
                CGRect viewport = [_picture videoRect];
                if (viewport.size.width > 0) scale *= full.size.width * region.size.width / viewport.size.width;
            }
            CGFloat x = MAX(-200, MIN(200, _scrollRemainder.x + delta.x * scale));
            CGFloat y = MAX(-200, MIN(200, _scrollRemainder.y + delta.y * scale));
            int16_t dx = (int16_t)x, dy = (int16_t)y;
            _scrollRemainder = CGPointMake(x - dx, y - dy);
            if (dx || dy) [self sendScrollX:dx y:dy at:_scrollPoint
                                     phase:_phasedScroll ? IPSScrollChanged : IPSScrollUnphased];
            break;
        }
        case UIGestureRecognizerStateEnded:
            [self finishScroll:IPSScrollEnded];
            break;
        case UIGestureRecognizerStateCancelled:
            [self finishScroll:IPSScrollCancelled];
            break;
        default:
            break;
    }
}

- (void)finishScroll:(IPSScrollPhase)phase {
    if (_scrollActive && _phasedScroll) [self sendScrollX:0 y:0 at:_scrollPoint phase:phase];
    _scrollActive = NO;
}

- (void)sendScrollX:(int16_t)x y:(int16_t)y at:(CGPoint)point phase:(IPSScrollPhase)phase {
    uint8_t bytes[9];
    put16(bytes, x);
    put16(bytes + 2, y);
    [self coordinates:point into:bytes + 4];
    bytes[8] = phase;
    [self enqueue:'W' data:[NSData dataWithBytes:bytes length:phase == IPSScrollUnphased ? 8 : sizeof(bytes)]];
}

- (void)zoomBy:(CGFloat)delta at:(CGPoint)point {
    uint8_t bytes[6];
    put16(bytes, (int16_t)MAX(-120, MIN(120, delta)));
    [self coordinates:point into:bytes + 2];
    [self enqueue:'Z' data:[NSData dataWithBytes:bytes length:sizeof(bytes)]];
}

#if IPS_H264_TOUCH_PROBE
- (void)runTouchProbe {
    CGRect rect = [self presentedVideoRect];
    CGPoint p = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    CGPoint q = CGPointMake(p.x + 47, p.y + 29);
    [self mouse:0 point:p];
    [self mouse:2 point:p];
    [self mouse:0 point:p];
    [self mouse:1 point:q];
    [self mouse:2 point:q];
    [self rightClick:q];
    [self sendScrollX:17 y:-31 at:q phase:IPSScrollUnphased];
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

- (void)migrateLegacySettings {
    NSString *domain = [[NSBundle mainBundle] bundleIdentifier];
    if (![domain isEqualToString:@"com.aklyk.repadomac"]) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary *current = [defaults persistentDomainForName:domain];
    NSString *marker = @"MigratedLegacySettings";
    if ([[current objectForKey:marker] boolValue]) return;

    NSDictionary *legacy = [defaults persistentDomainForName:@"com.george.ipadscreen.h264usb"];
    NSMutableDictionary *settings = current ? [[current mutableCopy] autorelease] : [NSMutableDictionary dictionary];
    NSArray *keys = @[@"DeviceID", @"PairedKey", @"PairedHost", @"ManualHost", @"PreferUSB", @"AutoShowKeys",
                      ScrollSensitivityKey, ScrollAccelerationKey, @"BrightnessSyncOptions", @"BrightnessSyncMatch"];
    for (NSString *key in keys) {
        id value = [legacy objectForKey:key];
        if (value && ![settings objectForKey:key]) [settings setObject:value forKey:key];
    }
    [settings setObject:@YES forKey:marker];
    [defaults setPersistentDomain:settings forName:domain];
}

- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    [self migrateLegacySettings];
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
