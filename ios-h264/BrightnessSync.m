#import "BrightnessSync.h"
#import <math.h>

static NSString *const OptionsKey = @"BrightnessSyncOptions";
static NSString *const MatchKey = @"BrightnessSyncMatch";
static const uint16_t MaxLevel = 10000;
static const CFTimeInterval ChangeSettlingTime = 0.25;

@implementation IPSBrightnessSync {
    NSUInteger _options;
    BOOL _foreground, _displayReady, _supported, _hasLevel, _hasOriginal, _hasMatch, _matching, _matchUnavailable;
    uint8_t _mode;
    CGFloat _macLevel, _original, _applied, _macMatch, _ipadMatch, _pendingIPadMatch;
    CFAbsoluteTime _adjustedAt;
}

@synthesize options = _options;

- (id)init {
    if ((self = [super init])) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults registerDefaults:@{OptionsKey: @(IPSBrightnessDuet)}];
        _options = [defaults integerForKey:OptionsKey] & 7;
        NSArray *match = [defaults arrayForKey:MatchKey];
        if (match.count == 2 && [[match objectAtIndex:0] isKindOfClass:[NSNumber class]] &&
            [[match objectAtIndex:1] isKindOfClass:[NSNumber class]]) {
            _macMatch = [[match objectAtIndex:0] doubleValue];
            _ipadMatch = [[match objectAtIndex:1] doubleValue];
            _hasMatch = _macMatch >= 0 && _macMatch <= 1 && _ipadMatch >= 0 && _ipadMatch <= 1;
        }
    }
    return self;
}

- (void)setOptions:(NSUInteger)options {
    _options = options & 7;
    [[NSUserDefaults standardUserDefaults] setInteger:_options forKey:OptionsKey];
    [self apply];
}

- (uint8_t)subscription {
    return _foreground && (_options & IPSBrightnessEnabled) ? (uint8_t)(_options & 3) : 0;
}

- (BOOL)canMatch { return _foreground && _supported && !_matching; }
- (BOOL)canReset { return _hasMatch && !_matching; }

- (NSString *)detail {
    if (_matching) return @"Reading MacBook brightness…";
    if (_matchUnavailable) return @"MacBook brightness is unavailable.";
    if (_hasMatch) return [NSString stringWithFormat:@"Matched at MacBook %.0f%% · iPad %.0f%%",
                           _macMatch * 100, _ipadMatch * 100];
    if (!_supported) return @"Connect to a Mac with brightness sync to calibrate.";
    return @"Adjust both displays by eye, then match the current levels.";
}

- (void)setForeground:(BOOL)active {
    _foreground = active;
    if (!active) {
        _matching = NO;
        _hasLevel = NO;
    }
    [self apply];
}

- (void)setDisplayReady:(BOOL)ready {
    _displayReady = ready;
    [self apply];
}

- (void)resetHost {
    _supported = _hasLevel = _matching = _matchUnavailable = _displayReady = NO;
    _mode = 0;
    [self restore];
}

- (void)receiveMode:(uint8_t)mode level:(uint16_t)level snapshot:(BOOL)snapshot {
    _supported = YES;
    if (snapshot) {
        if (!_matching) return;
        _matching = NO;
        _matchUnavailable = level > MaxLevel;
        if (_matchUnavailable) return;
        _macMatch = level / (CGFloat)MaxLevel;
        _ipadMatch = _pendingIPadMatch;
        _hasMatch = YES;
        [[NSUserDefaults standardUserDefaults] setObject:@[@(_macMatch), @(_ipadMatch)] forKey:MatchKey];
    } else {
        _mode = mode;
        _hasLevel = level <= MaxLevel;
        _macLevel = level / (CGFloat)MaxLevel;
        if (_hasLevel) _matchUnavailable = NO;
    }
    [self apply];
}

- (BOOL)beginMatch {
    if (!self.canMatch) return NO;
    _pendingIPadMatch = [UIScreen mainScreen].brightness;
    _matching = YES;
    _matchUnavailable = NO;
    return YES;
}

- (void)resetMatch {
    _hasMatch = _matchUnavailable = NO;
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:MatchKey];
    [self apply];
}

- (CGFloat)matchedLevel {
    if (!_hasMatch) return _macLevel;
    if (_macMatch == 0 || _macMatch == 1) return MAX(0, MIN(1, _macLevel + _ipadMatch - _macMatch));
    // Preserve the matched point and the full brightness range on both panels.
    if (_macLevel <= _macMatch) return _ipadMatch * _macLevel / _macMatch;
    return _ipadMatch + (1 - _ipadMatch) * (_macLevel - _macMatch) / (1 - _macMatch);
}

- (void)apply {
    if (!self.subscription || !_supported || !_hasLevel || !(self.subscription & _mode)) {
        [self restore];
        return;
    }
    if (!_displayReady) return;
    UIScreen *screen = [UIScreen mainScreen];
    CGFloat current = screen.brightness;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    BOOL settling = _hasOriginal && now - _adjustedAt < ChangeSettlingTime;
    if (!_hasOriginal || (!settling && fabs(current - _applied) >= 0.01)) _original = current;
    _hasOriginal = YES;

    CGFloat reference = settling ? _applied : current;
    CGFloat level = [self matchedLevel];
    if (fabs(reference - level) >= 0.003) {
        screen.brightness = level;
        _applied = level;
        _adjustedAt = now;
    } else {
        _applied = reference;
    }
}

- (void)restore {
    if (!_hasOriginal) return;
    UIScreen *screen = [UIScreen mainScreen];
    // Keep a brightness change the user made while the session was active.
    CGFloat current = screen.brightness;
    // iOS 6 applies the write asynchronously. A read during that interval
    // can still report the old value, even though a write is pending.
    BOOL settling = CFAbsoluteTimeGetCurrent() - _adjustedAt < ChangeSettlingTime;
    if (settling || (fabs(current - _applied) < 0.01 && fabs(current - _original) >= 0.003)) {
        screen.brightness = _original;
    }
    _hasOriginal = NO;
    _adjustedAt = 0;
}
@end
