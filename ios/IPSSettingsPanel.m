#import "IPSSettingsPanel.h"
#import <QuartzCore/QuartzCore.h>

static const CGFloat kPanelWidth = 320.0;
static const CGFloat kRowHeight = 44.0;
static const NSTimeInterval kSlideDuration = 0.28;

enum { BrightnessScopeMenu = 1, BrightnessCalibrationMenu, BitrateMenu };

static const NSUInteger BrightnessModes = IPSBrightnessDuet | IPSBrightnessMirror;

static NSUInteger brightnessScope(NSUInteger options) {
    return (options & IPSBrightnessEnabled) ? options & BrightnessModes : 0;
}

static NSString *brightnessScopeTitle(NSUInteger scope) {
    return [@[@"Off", @"Extended display", @"Mirror", @"Both modes"] objectAtIndex:scope];
}

static NSString *bitrateTitle(NSUInteger kbps) {
    return [NSString stringWithFormat:@"%g Mbps", kbps / 1000.0];
}

@interface IPSSettingsPanel () <UITextFieldDelegate, UIActionSheetDelegate>
@end

@implementation IPSSettingsPanel {
    UIView *_dimmer;          // darkens the picture while the panel is open
    UIView *_sheet;           // the sliding panel itself
    UIView *_handle;          // grab handle on the edge

    UILabel *_statusName, *_statusValue;
    UIButton *_bitrateButton;
    NSArray *_bitratePresets;
    NSUInteger _streamBitrate, _bitrateLink, _bitrateRevision, _bitrateMenuRevision;
    UILabel *_fpsValue;
    UILabel *_decodeValue;
    UILabel *_mbpsValue;
    UILabel *_netFPSValue;
    UILabel *_droppedValue;
    UILabel *_sizeValue;

    UITextField *_hostField;
    UISegmentedControl *_modeControl;
    UISwitch *_autoShowKeys, *_systemAudio;
    UIView *_brightnessSheet;
    UIButton *_brightnessScope, *_brightnessCalibration;
    UILabel *_brightnessScopeValue, *_brightnessDetail;
    NSUInteger _brightnessOptions;
    BOOL _canMatchBrightness, _canResetBrightness;
    NSInteger _brightnessMatchIndex, _brightnessResetIndex;
    UIView *_scrollSheet;
    UISlider *_scrollSensitivity;
    UILabel *_scrollSensitivityValue;
    UISwitch *_scrollAcceleration;

    NSString *_host;
    BOOL _isOpen;
}

@synthesize delegate = _delegate;
@synthesize isOpen = _isOpen;

- (id)initWithHost:(NSString *)host {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _host = [host copy];
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = YES;
    }
    return self;
}

- (void)dealloc {
    [_host release];
    [_bitratePresets release];
    [super dealloc];
}

#pragma mark - Setup

- (void)presentInView:(UIView *)parent {
    [self presentInView:parent edgeHandle:YES];
}

- (void)presentInView:(UIView *)parent edgeHandle:(BOOL)edgeHandle {
    self.frame = parent.bounds;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [parent addSubview:self];

    [self buildDimmer];
    [self buildSheet];
    if (edgeHandle) [self buildHandle];
}

- (void)buildDimmer {
    _dimmer = [[UIView alloc] initWithFrame:self.bounds];
    _dimmer.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
    _dimmer.alpha = 0;
    _dimmer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _dimmer.userInteractionEnabled = NO;
    [self addSubview:_dimmer];
    [_dimmer release];

    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(close)];
    [_dimmer addGestureRecognizer:tap];
    [tap release];
}

- (void)buildSheet {
    CGRect bounds = self.bounds;
    // Parked just off the right edge while closed.
    _sheet = [[UIView alloc] initWithFrame:
              CGRectMake(bounds.size.width, 0, kPanelWidth, bounds.size.height)];
    _sheet.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    _sheet.autoresizingMask = UIViewAutoresizingFlexibleHeight | UIViewAutoresizingFlexibleLeftMargin;

    // Edge line marking where the panel meets the picture.
    UIView *edge = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1, bounds.size.height)];
    edge.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    edge.autoresizingMask = UIViewAutoresizingFlexibleHeight;
    [_sheet addSubview:edge];
    [edge release];

    [self addSubview:_sheet];
    [_sheet release];

    CGFloat y = 28;

    y = [self addTitle:@"Connection" atY:y];
    y = [self addModeSelectorAtY:y];
    y = [self addStatusRowAtY:y];
    y = [self addMetricsRowAtY:y];

    y += 14;
    y = [self addTitle:@"Mac" atY:y];
    y = [self addHostFieldAtY:y];

    y += 20;
    [self addReconnectButtonAtY:y];
    y += 66;
    if ([_delegate respondsToSelector:@selector(settingsPanelDidChangeSystemAudio:)]) {
        _systemAudio = [self addSwitchAtY:y title:@"Stream system audio" action:@selector(systemAudioChanged:)];
        _systemAudio.enabled = NO;
        y += kRowHeight + 8;
    }
    if ([_delegate respondsToSelector:@selector(settingsPanelDidChangeAutoShowKeys:)]) {
        _autoShowKeys = [self addSwitchAtY:y title:@"Show extra keys with keyboard" action:@selector(autoShowKeysChanged:)];
        y += kRowHeight + 8;
    }
    [self addVersionLabel];
    if ([_delegate respondsToSelector:@selector(settingsPanelDidChangeBrightnessOptions:)]) {
        [self buildBrightnessAtY:y];
        y += kRowHeight + 8;
    }
    if ([_delegate respondsToSelector:@selector(settingsPanelDidChangeScrollSensitivity:acceleration:)]) {
        [self buildScrollAtY:y];
    }
}

/// Version at the bottom of the panel, read from Info.plist. To bump the
/// version, update it there and in the package's `control` file.
- (void)addVersionLabel {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *name = [info objectForKey:@"CFBundleDisplayName"];
    NSString *version = [info objectForKey:@"CFBundleShortVersionString"];
    if (name.length == 0) name = @"iPadScreen";
    if (version.length == 0) version = @"?";

    CGFloat h = 18;
    UILabel *label = [[UILabel alloc] initWithFrame:
                      CGRectMake(20, _sheet.bounds.size.height - h - 16, kPanelWidth - 40, h)];
    label.text = [NSString stringWithFormat:@"%@ %@", name, version];
    label.font = [UIFont systemFontOfSize:11];
    label.textColor = [UIColor colorWithWhite:1.0 alpha:0.3];
    label.textAlignment = UITextAlignmentCenter;
    label.backgroundColor = [UIColor clearColor];
    // Stay pinned to the bottom when rotating.
    label.autoresizingMask = UIViewAutoresizingFlexibleTopMargin;
    [_sheet addSubview:label];
    [label release];
}

/// Thin handle on the right edge; swipe or tap it to open the panel.
- (void)buildHandle {
    CGRect bounds = self.bounds;
    _handle = [[UIView alloc] initWithFrame:
               CGRectMake(bounds.size.width - 26, bounds.size.height / 2 - 40, 26, 80)];
    _handle.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    _handle.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin
                             | UIViewAutoresizingFlexibleBottomMargin;
    _handle.layer.cornerRadius = 6;

    // Three dots hint that the handle can be pulled.
    for (int i = 0; i < 3; i++) {
        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(11, 30 + i * 10, 4, 4)];
        dot.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.55];
        dot.layer.cornerRadius = 2;
        [_handle addSubview:dot];
        [dot release];
    }

    [self addSubview:_handle];
    [_handle release];

    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggle)];
    [_handle addGestureRecognizer:tap];
    [tap release];

    UISwipeGestureRecognizer *swipe =
        [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(open)];
    swipe.direction = UISwipeGestureRecognizerDirectionLeft;
    [self addGestureRecognizer:swipe];
    [swipe release];
}

#pragma mark - Per-version tweaks

/// The panel is drawn by hand, so it looks the same on every iOS version.
/// The few differences left come from system parts: the system font's
/// widths (Helvetica on iOS 6, San Francisco from iOS 9) and how
/// UISegmentedControl draws itself from iOS 7 on. Everything below leaves
/// iOS 6 exactly as it was.
static BOOL IPSIsIOS7OrLater(void) {
    return [[[UIDevice currentDevice] systemVersion] floatValue] >= 7.0f;
}

/// Shrinks a fixed-width label's text to fit rather than clipping it. Only
/// kicks in when the text is too wide, so nothing changes when it fits.
static void IPSShrinkToFit(UILabel *label) {
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.75f;      // iOS 6.0+
}

#pragma mark - Rows

- (CGFloat)addTitle:(NSString *)text atY:(CGFloat)y {
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(20, y, kPanelWidth - 40, 16)];
    label.text = [text uppercaseString];
    label.font = [UIFont boldSystemFontOfSize:11];
    label.textColor = [UIColor colorWithWhite:1.0 alpha:0.45];
    label.backgroundColor = [UIColor clearColor];
    [_sheet addSubview:label];
    [label release];
    return y + 24;
}

/// Wi-Fi / USB selector. It's the same setting as the picker on the Mac:
/// changing either one changes both. USB falls back to Wi-Fi while no cable
/// is attached.
- (CGFloat)addModeSelectorAtY:(CGFloat)y {
    NSArray *titles = [NSArray arrayWithObjects:@"Wi-Fi", @"USB", nil];
    _modeControl = [[UISegmentedControl alloc] initWithItems:titles];
    _modeControl.frame = CGRectMake(20, y, kPanelWidth - 40, 32);
    _modeControl.segmentedControlStyle = UISegmentedControlStyleBar;
    _modeControl.tintColor = [UIColor colorWithRed:0.04 green:0.52 blue:1.0 alpha:1.0];
    _modeControl.selectedSegmentIndex = 1;
    if (IPSIsIOS7OrLater()) {
        // From iOS 7 the control is flat and ignores the bar style; make
        // sure titles stay readable on the dark panel.
        NSDictionary *normal = [NSDictionary dictionaryWithObject:[UIColor colorWithWhite:1.0 alpha:0.85]
                                                          forKey:UITextAttributeTextColor];
        NSDictionary *selected = [NSDictionary dictionaryWithObject:[UIColor whiteColor]
                                                            forKey:UITextAttributeTextColor];
        [_modeControl setTitleTextAttributes:normal forState:UIControlStateNormal];
        [_modeControl setTitleTextAttributes:selected forState:UIControlStateSelected];
    }
    [_modeControl addTarget:self action:@selector(modeChanged)
           forControlEvents:UIControlEventValueChanged];
    [_sheet addSubview:_modeControl];
    [_modeControl release];

    return y + 32 + 10;
}

- (CGFloat)addStatusRowAtY:(CGFloat)y {
    UIView *card = [self cardAtY:y height:kRowHeight];

    UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(14, 0, 120, kRowHeight)];
    name.text = @"Status";
    IPSShrinkToFit(name);
    name.font = [UIFont systemFontOfSize:15];
    name.textColor = [UIColor whiteColor];
    name.backgroundColor = [UIColor clearColor];
    [card addSubview:name];
    _statusName = name;
    [name release];

    // Same 14 px inset on the right as the "Status" label on the left; it
    // used to sit flush against the card edge and "Wi-Fi" overflowed.
    _statusValue = [[UILabel alloc] initWithFrame:
                    CGRectMake(kPanelWidth - 40 - 14 - 150, 0, 150, kRowHeight)];
    _statusValue.text = @"Connecting…";
    _statusValue.font = [UIFont systemFontOfSize:15];
    _statusValue.textColor = [UIColor colorWithRed:0.30 green:0.78 blue:0.47 alpha:1.0];
    _statusValue.textAlignment = UITextAlignmentRight;
    _statusValue.backgroundColor = [UIColor clearColor];
    IPSShrinkToFit(_statusValue);
    [card addSubview:_statusValue];
    [_statusValue release];

    _bitrateButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _bitrateButton.frame = _statusValue.frame;
    _bitrateButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    _bitrateButton.titleLabel.font = [UIFont systemFontOfSize:15];
    [_bitrateButton setTitleColor:[UIColor colorWithRed:0.47 green:0.70 blue:1.0 alpha:1.0]
                        forState:UIControlStateNormal];
    [_bitrateButton setTitleColor:[UIColor colorWithWhite:0.85 alpha:1] forState:UIControlStateDisabled];
    [_bitrateButton addTarget:self action:@selector(chooseBitrate:) forControlEvents:UIControlEventTouchUpInside];
    _bitrateButton.hidden = YES;
    [card addSubview:_bitrateButton];

    return y + kRowHeight + 8;
}

- (void)setStreamBitrate:(NSUInteger)kbps link:(NSUInteger)link presets:(NSArray *)presets {
    if (_bitrateLink != link || (_bitratePresets != presets && ![_bitratePresets isEqualToArray:presets])) {
        _bitrateRevision++;
        [_bitratePresets release];
        _bitratePresets = [presets copy];
    }
    _streamBitrate = kbps;
    _bitrateLink = link;
    _statusName.text = !kbps ? @"Status" : link == 0 ? @"USB bitrate" : @"Wi-Fi bitrate";
    _statusValue.hidden = kbps != 0;
    _bitrateButton.hidden = kbps == 0;
    _bitrateButton.enabled = _bitratePresets.count > 0;
    NSString *title = bitrateTitle(kbps);
    [_bitrateButton setTitle:_bitrateButton.enabled ? [title stringByAppendingString:@" ›"] : title
                    forState:UIControlStateNormal];
}

- (void)chooseBitrate:(UIButton *)sender {
    if (!_bitratePresets.count) return;
    UIActionSheet *sheet = [[[UIActionSheet alloc] initWithTitle:_statusName.text
        delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil] autorelease];
    sheet.tag = BitrateMenu;
    _bitrateMenuRevision = _bitrateRevision;
    for (NSNumber *preset in _bitratePresets) {
        NSUInteger rate = preset.unsignedIntegerValue;
        NSString *title = bitrateTitle(rate);
        [sheet addButtonWithTitle:rate == _streamBitrate ? [@"✓ " stringByAppendingString:title] : title];
    }
    sheet.cancelButtonIndex = [sheet addButtonWithTitle:@"Cancel"];
    [sheet showFromRect:sender.bounds inView:sender animated:YES];
}

/// Stats in two rows: what drives picture quality on top, the network side
/// and frame size below.
- (CGFloat)addMetricsRowAtY:(CGFloat)y {
    CGFloat w = (kPanelWidth - 40) / 3.0;

    UIView *top = [self cardAtY:y height:58];
    _fpsValue    = [self metricInCard:top x:0     width:w caption:@"drawn fps"];
    _decodeValue = [self metricInCard:top x:w     width:w caption:@"ms decode"];
    _mbpsValue   = [self metricInCard:top x:w * 2 width:w caption:@"Mbps"];
    y += 58 + 8;

    UIView *bottom = [self cardAtY:y height:58];
    _netFPSValue  = [self metricInCard:bottom x:0     width:w caption:@"network fps"];
    _droppedValue = [self metricInCard:bottom x:w     width:w caption:@"dropped"];
    _sizeValue    = [self metricInCard:bottom x:w * 2 width:w caption:@"resolution"];

    return y + 58 + 8;
}

- (UILabel *)metricInCard:(UIView *)card x:(CGFloat)x width:(CGFloat)w caption:(NSString *)caption {
    UILabel *value = [[UILabel alloc] initWithFrame:CGRectMake(x, 10, w, 24)];
    value.text = @"—";
    value.font = [UIFont systemFontOfSize:19];
    value.textColor = [UIColor whiteColor];
    value.textAlignment = UITextAlignmentCenter;
    value.backgroundColor = [UIColor clearColor];
    // Long values like "1024×768" shrink to fit instead of being cut off.
    value.adjustsFontSizeToFitWidth = YES;
    value.minimumFontSize = 12;
    [card addSubview:value];

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(x, 34, w, 14)];
    label.text = caption;
    IPSShrinkToFit(label);
    label.font = [UIFont systemFontOfSize:10];
    label.textColor = [UIColor colorWithWhite:1.0 alpha:0.45];
    label.textAlignment = UITextAlignmentCenter;
    label.backgroundColor = [UIColor clearColor];
    [card addSubview:label];
    [label release];

    return [value autorelease];
}

- (CGFloat)addHostFieldAtY:(CGFloat)y {
    UIView *card = [self cardAtY:y height:kRowHeight];

    UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(14, 0, 90, kRowHeight)];
    name.text = @"Address";
    IPSShrinkToFit(name);
    name.font = [UIFont systemFontOfSize:15];
    name.textColor = [UIColor whiteColor];
    name.backgroundColor = [UIColor clearColor];
    [card addSubview:name];
    [name release];

    _hostField = [[UITextField alloc] initWithFrame:
                  CGRectMake(104, 0, kPanelWidth - 40 - 118, kRowHeight)];
    // Empty means "find the Mac automatically"; the placeholder says so and
    // shows what Bonjour found once it has.
    _hostField.text = _host;
    _hostField.placeholder = @"Automatic";
    _hostField.font = [UIFont systemFontOfSize:15];
    _hostField.textColor = [UIColor colorWithWhite:1.0 alpha:0.7];
    _hostField.textAlignment = UITextAlignmentRight;
    // iOS 6 top-aligns text in a text field by default, which left it above
    // the "Address" label in a 44 pt row.
    _hostField.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
    _hostField.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    _hostField.keyboardAppearance = UIKeyboardAppearanceAlert;
    _hostField.autocorrectionType = UITextAutocorrectionTypeNo;
    _hostField.returnKeyType = UIReturnKeyDone;
    _hostField.delegate = self;
    [card addSubview:_hostField];
    [_hostField release];

    return y + kRowHeight + 8;
}

- (void)addReconnectButtonAtY:(CGFloat)y {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake(20, y, kPanelWidth - 40, 46);
    button.backgroundColor = [UIColor colorWithRed:0.04 green:0.52 blue:1.0 alpha:1.0];
    button.layer.cornerRadius = 10;
    button.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    [button setTitle:@"Reconnect" forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [button addTarget:self action:@selector(reconnectTapped)
     forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:button];
}

- (UISwitch *)addSwitchAtY:(CGFloat)y title:(NSString *)title action:(SEL)action {
    return [self addSwitchAtY:y title:title action:action inView:_sheet];
}

- (UISwitch *)addSwitchAtY:(CGFloat)y title:(NSString *)title action:(SEL)action inView:(UIView *)view {
    UIView *card = [self cardAtY:y height:kRowHeight inView:view];
    UISwitch *control = [[[UISwitch alloc] initWithFrame:CGRectZero] autorelease];
    control.center = CGPointMake(card.bounds.size.width - 14 - control.bounds.size.width / 2, kRowHeight / 2);
    control.accessibilityLabel = title;
    [control addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [card addSubview:control];

    UILabel *label = [[[UILabel alloc] initWithFrame:CGRectMake(14, 0, CGRectGetMinX(control.frame) - 22, kRowHeight)] autorelease];
    label.text = title;
    label.font = [UIFont systemFontOfSize:15];
    label.numberOfLines = 2;
    label.textColor = [UIColor whiteColor];
    label.backgroundColor = [UIColor clearColor];
    [card addSubview:label];
    return control;
}

- (UIButton *)settingsButton:(NSString *)title atY:(CGFloat)y inView:(UIView *)view action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake(20, y, kPanelWidth - 40, kRowHeight);
    button.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
    button.layer.cornerRadius = 10;
    button.titleLabel.font = [UIFont systemFontOfSize:15];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [button setTitleColor:[UIColor colorWithWhite:1 alpha:0.35] forState:UIControlStateDisabled];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [view addSubview:button];
    return button;
}

- (UIView *)settingsSubpageWithBackAction:(SEL)action {
    UIView *page = [[[UIView alloc] initWithFrame:_sheet.bounds] autorelease];
    page.backgroundColor = _sheet.backgroundColor;
    page.autoresizingMask = UIViewAutoresizingFlexibleHeight;
    page.hidden = YES;
    [_sheet addSubview:page];
    [self settingsButton:@"‹ Settings" atY:24 inView:page action:action];
    return page;
}

- (void)buildBrightnessAtY:(CGFloat)y {
    [self settingsButton:@"Brightness…" atY:y inView:_sheet action:@selector(openBrightness)];
    _brightnessSheet = [self settingsSubpageWithBackAction:@selector(closeBrightness)];
    _brightnessScope = [self settingsButton:@"Sync brightness" atY:88
        inView:_brightnessSheet action:@selector(chooseBrightnessScope:)];
    _brightnessScope.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    _brightnessScope.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
    _brightnessScope.accessibilityLabel = @"Sync brightness with MacBook";
    _brightnessScopeValue = [[[UILabel alloc] initWithFrame:CGRectMake(130, 0, 136, kRowHeight)] autorelease];
    _brightnessScopeValue.font = [UIFont systemFontOfSize:13];
    _brightnessScopeValue.textAlignment = NSTextAlignmentRight;
    _brightnessScopeValue.textColor = [UIColor colorWithWhite:1 alpha:0.68];
    _brightnessScopeValue.backgroundColor = [UIColor clearColor];
    [_brightnessScope addSubview:_brightnessScopeValue];

    _brightnessCalibration = [self settingsButton:@"Calibration…" atY:140
        inView:_brightnessSheet action:@selector(openBrightnessCalibration:)];
    _brightnessDetail = [[[UILabel alloc] initWithFrame:CGRectMake(20, 193, kPanelWidth - 40, 50)] autorelease];
    _brightnessDetail.font = [UIFont systemFontOfSize:13];
    _brightnessDetail.textColor = [UIColor colorWithWhite:1 alpha:0.63];
    _brightnessDetail.backgroundColor = [UIColor clearColor];
    _brightnessDetail.numberOfLines = 2;
    [_brightnessSheet addSubview:_brightnessDetail];
}

- (void)openBrightness {
    [self bringSubpageToFront:_brightnessSheet];
}
- (void)closeBrightness { _brightnessSheet.hidden = YES; }

- (void)buildScrollAtY:(CGFloat)y {
    [self settingsButton:@"Scrolling…" atY:y inView:_sheet action:@selector(openScroll)];
    _scrollSheet = [self settingsSubpageWithBackAction:@selector(closeScroll)];

    UIView *card = [self cardAtY:88 height:76 inView:_scrollSheet];
    UILabel *label = [[[UILabel alloc] initWithFrame:CGRectMake(14, 8, 170, 26)] autorelease];
    label.text = @"Sensitivity";
    label.font = [UIFont systemFontOfSize:15];
    label.textColor = [UIColor whiteColor];
    label.backgroundColor = [UIColor clearColor];
    [card addSubview:label];

    _scrollSensitivityValue = [[[UILabel alloc] initWithFrame:CGRectMake(184, 8, 82, 26)] autorelease];
    _scrollSensitivityValue.font = [UIFont systemFontOfSize:13];
    _scrollSensitivityValue.textColor = [UIColor colorWithWhite:1 alpha:0.68];
    _scrollSensitivityValue.textAlignment = NSTextAlignmentRight;
    _scrollSensitivityValue.backgroundColor = [UIColor clearColor];
    [card addSubview:_scrollSensitivityValue];

    _scrollSensitivity = [[[UISlider alloc] initWithFrame:CGRectMake(14, 34, 252, 38)] autorelease];
    _scrollSensitivity.minimumValue = IPSScrollSensitivityMin;
    _scrollSensitivity.maximumValue = IPSScrollSensitivityMax;
    _scrollSensitivity.accessibilityLabel = @"Scroll sensitivity";
    [_scrollSensitivity addTarget:self action:@selector(scrollSettingsChanged) forControlEvents:UIControlEventValueChanged];
    [card addSubview:_scrollSensitivity];

    _scrollAcceleration = [self addSwitchAtY:172 title:@"Scroll acceleration"
        action:@selector(scrollSettingsChanged) inView:_scrollSheet];
    _scrollAcceleration.accessibilityHint = @"Fast swipes scroll farther";
}

- (void)bringSubpageToFront:(UIView *)page {
    [_hostField resignFirstResponder];
    [_sheet bringSubviewToFront:page];
    page.hidden = NO;
}

- (void)openScroll { [self bringSubpageToFront:_scrollSheet]; }
- (void)closeScroll { _scrollSheet.hidden = YES; }

- (void)showScrollSensitivity:(CGFloat)percent {
    NSString *value = [NSString stringWithFormat:@"%.0f%%", (double)percent];
    _scrollSensitivityValue.text = value;
    _scrollSensitivity.accessibilityValue = value;
}

- (void)setScrollSensitivity:(CGFloat)percent acceleration:(BOOL)enabled {
    _scrollSensitivity.value = percent;
    _scrollAcceleration.on = enabled;
    [self showScrollSensitivity:percent];
}

- (void)scrollSettingsChanged {
    CGFloat percent = _scrollSensitivity.value;
    [self showScrollSensitivity:percent];
    [_delegate settingsPanelDidChangeScrollSensitivity:percent acceleration:_scrollAcceleration.on];
}

- (void)chooseBrightnessScope:(UIButton *)sender {
    UIActionSheet *sheet = [[[UIActionSheet alloc] initWithTitle:@"Sync brightness with MacBook"
        delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil] autorelease];
    sheet.tag = BrightnessScopeMenu;
    NSUInteger current = brightnessScope(_brightnessOptions);
    for (NSUInteger mode = 0; mode <= BrightnessModes; mode++) {
        NSString *title = brightnessScopeTitle(mode);
        [sheet addButtonWithTitle:mode == current ? [@"✓ " stringByAppendingString:title] : title];
    }
    sheet.cancelButtonIndex = [sheet addButtonWithTitle:@"Cancel"];
    [sheet showFromRect:sender.bounds inView:sender animated:YES];
}

- (void)openBrightnessCalibration:(UIButton *)sender {
    UIActionSheet *sheet = [[[UIActionSheet alloc] initWithTitle:@"Brightness calibration"
        delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil] autorelease];
    sheet.tag = BrightnessCalibrationMenu;
    _brightnessMatchIndex = _canMatchBrightness ? [sheet addButtonWithTitle:@"Match current levels"] : -1;
    _brightnessResetIndex = _canResetBrightness ? [sheet addButtonWithTitle:@"Reset match"] : -1;
    sheet.cancelButtonIndex = [sheet addButtonWithTitle:@"Cancel"];
    [sheet showFromRect:sender.bounds inView:sender animated:YES];
}

- (void)actionSheet:(UIActionSheet *)sheet clickedButtonAtIndex:(NSInteger)index {
    if (index < 0 || index == sheet.cancelButtonIndex) return;
    if (sheet.tag == BitrateMenu && _bitrateMenuRevision == _bitrateRevision &&
        (NSUInteger)index < _bitratePresets.count &&
        [_delegate respondsToSelector:@selector(settingsPanelDidSelectBitrate:link:)]) {
        [_delegate settingsPanelDidSelectBitrate:[[_bitratePresets objectAtIndex:index] unsignedIntegerValue]
                                          link:_bitrateLink];
    } else if (sheet.tag == BrightnessScopeMenu && (NSUInteger)index <= BrightnessModes) {
        NSUInteger options = index == 0 ? _brightnessOptions & BrightnessModes : IPSBrightnessEnabled | (NSUInteger)index;
        [_delegate settingsPanelDidChangeBrightnessOptions:options];
    } else if (sheet.tag == BrightnessCalibrationMenu) {
        if (index == _brightnessMatchIndex && _canMatchBrightness) {
            [_delegate settingsPanelDidRequestBrightnessMatch];
        } else if (index == _brightnessResetIndex && _canResetBrightness) {
            [_delegate settingsPanelDidRequestBrightnessReset];
        }
    }
}

- (void)setBrightnessOptions:(NSUInteger)options detail:(NSString *)detail
                     canMatch:(BOOL)canMatch canReset:(BOOL)canReset {
    _brightnessOptions = options;
    _canMatchBrightness = canMatch;
    _canResetBrightness = canReset;
    NSString *title = brightnessScopeTitle(brightnessScope(options));
    _brightnessScopeValue.text = [title stringByAppendingString:@"  ›"];
    _brightnessScope.accessibilityValue = title;
    _brightnessCalibration.enabled = canMatch || canReset;
    _brightnessDetail.text = detail;
}

- (void)setAutoShowKeys:(BOOL)enabled {
    _autoShowKeys.on = enabled;
}

- (void)setSystemAudio:(BOOL)enabled available:(BOOL)available {
    _systemAudio.on = enabled;
    _systemAudio.enabled = available;
}

- (void)autoShowKeysChanged:(UISwitch *)control {
    [_delegate settingsPanelDidChangeAutoShowKeys:control.on];
}

- (void)systemAudioChanged:(UISwitch *)control {
    [_delegate settingsPanelDidChangeSystemAudio:control.on];
}

/// Dark card that settings rows sit on.
- (UIView *)cardAtY:(CGFloat)y height:(CGFloat)height {
    return [self cardAtY:y height:height inView:_sheet];
}

- (UIView *)cardAtY:(CGFloat)y height:(CGFloat)height inView:(UIView *)view {
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(20, y, kPanelWidth - 40, height)];
    card.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    card.layer.cornerRadius = 10;
    [view addSubview:card];
    return [card autorelease];
}

#pragma mark - Open / close

- (void)open {
    if (_isOpen) return;
    _isOpen = YES;
    _brightnessSheet.hidden = YES;
    _scrollSheet.hidden = YES;

    _dimmer.userInteractionEnabled = YES;

    [UIView animateWithDuration:kSlideDuration
                          delay:0
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{
        CGRect f = _sheet.frame;
        f.origin.x = self.bounds.size.width - kPanelWidth;
        _sheet.frame = f;
        _dimmer.alpha = 1.0;
        _handle.alpha = 0.0;
    } completion:NULL];
}

- (void)close {
    if (!_isOpen) return;
    _isOpen = NO;

    [_hostField resignFirstResponder];
    _dimmer.userInteractionEnabled = NO;

    [UIView animateWithDuration:kSlideDuration
                          delay:0
                        options:UIViewAnimationOptionCurveEaseIn
                     animations:^{
        CGRect f = _sheet.frame;
        f.origin.x = self.bounds.size.width;
        _sheet.frame = f;
        _dimmer.alpha = 0.0;
        _handle.alpha = 1.0;
    } completion:NULL];
}

- (void)toggle {
    if (_isOpen) [self close]; else [self open];
}

/// While closed, touches must pass through to the picture; only the handle
/// and the open panel receive them.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (!_isOpen && hit == self) return nil;
    return hit;
}

#pragma mark - Actions

- (void)modeChanged {
    BOOL usb = (_modeControl.selectedSegmentIndex == 1);
    if ([_delegate respondsToSelector:@selector(settingsPanelDidSelectUSB:)]) {
        [_delegate settingsPanelDidSelectUSB:usb];
    }
}

- (void)setUSBSelected:(BOOL)usb {
    // Setting the index in code doesn't fire UIControlEventValueChanged, so
    // this doesn't bounce back to the Mac as a new change.
    _modeControl.selectedSegmentIndex = usb ? 1 : 0;
}

- (void)reconnectTapped {
    NSString *entered = [_hostField.text stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceCharacterSet]];
    // An empty field is a real choice too: it switches back to automatic.
    NSString *current = _host ? _host : @"";
    if (![entered isEqualToString:current]) {
        [_host release];
        _host = (entered.length > 0) ? [entered copy] : nil;
        if ([_delegate respondsToSelector:@selector(settingsPanelDidChangeHost:)]) {
            [_delegate settingsPanelDidChangeHost:entered];
        }
    }
    if ([_delegate respondsToSelector:@selector(settingsPanelDidRequestReconnect)]) {
        [_delegate settingsPanelDidRequestReconnect];
    }
    [self close];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

#pragma mark - Updates

- (void)setDiscoveredHost:(NSString *)host name:(NSString *)name {
    _hostField.placeholder = [NSString stringWithFormat:@"Auto · %@", host];
}

- (void)updateConnection:(NSString *)kind
                 drawFPS:(double)drawFPS
                  netFPS:(double)netFPS
                decodeMS:(double)decodeMS
                    mbps:(double)mbps
                 dropped:(NSUInteger)dropped
               frameSize:(CGSize)frameSize {
    // Update even while closed: once a second costs nothing, and current
    // values are there the moment the panel opens.
    _statusValue.text = kind;
    _fpsValue.text = [NSString stringWithFormat:@"%.0f", drawFPS];
    _decodeValue.text = [NSString stringWithFormat:@"%.0f", decodeMS];
    _mbpsValue.text = [NSString stringWithFormat:@"%.1f", mbps];
    _netFPSValue.text = [NSString stringWithFormat:@"%.0f", netFPS];
    _droppedValue.text = [NSString stringWithFormat:@"%lu", (unsigned long)dropped];
    _sizeValue.text = (frameSize.width > 0)
        ? [NSString stringWithFormat:@"%.0f×%.0f", frameSize.width, frameSize.height]
        : @"—";
}

@end
