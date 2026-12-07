#import "RemoteOverlay.h"
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <QuartzCore/QuartzCore.h>

@implementation IPSRemoteKeyboard
@synthesize delegate = _delegate;
- (BOOL)canBecomeFirstResponder { return YES; }
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event { return NO; }
- (BOOL)hasText { return YES; }
- (UITextAutocapitalizationType)autocapitalizationType { return UITextAutocapitalizationTypeNone; }
- (UITextAutocorrectionType)autocorrectionType { return UITextAutocorrectionTypeNo; }
- (UITextSpellCheckingType)spellCheckingType { return UITextSpellCheckingTypeNo; }
- (void)insertText:(NSString *)text { [_delegate remoteKeyboardInserted:text]; }
- (void)deleteBackward { [_delegate remoteKeyPressed:IPSKeyBackspace]; }
@end

@implementation IPSRemoteKeys {
    UIButton *_modifierButtons[4];
}
@synthesize delegate = _delegate;
@synthesize modifiers = _modifiers;

- (id)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.94];
    self.layer.cornerRadius = 10;
    self.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                            UIViewAutoresizingFlexibleTopMargin;
    NSArray *labels = @[@"⌘", @"⌥", @"⌃", @"⇧", @"Esc", @"Tab", @"←", @"↑", @"↓", @"→"];
    NSArray *names = @[@"Command", @"Option", @"Control", @"Shift", @"Escape", @"Tab",
                       @"Left arrow", @"Up arrow", @"Down arrow", @"Right arrow"];
    const uint8_t keys[] = {IPSKeyEscape, IPSKeyTab, IPSKeyLeft, IPSKeyUp, IPSKeyDown, IPSKeyRight};
    CGFloat step = (frame.size.width - 16) / labels.count;
    for (NSUInteger i = 0; i < labels.count; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.frame = CGRectMake(8 + i * step + 2, 6, step - 4, frame.size.height - 12);
        button.layer.cornerRadius = 5;
        button.titleLabel.font = [UIFont boldSystemFontOfSize:i < 4 ? 20 : 15];
        button.accessibilityLabel = [names objectAtIndex:i];
        [button setTitle:[labels objectAtIndex:i] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        if (i < 4) {
            _modifierButtons[i] = button;
            button.tag = i;
            [button addTarget:self action:@selector(toggleModifier:) forControlEvents:UIControlEventTouchUpInside];
        } else {
            button.tag = keys[i - 4];
            button.backgroundColor = [UIColor colorWithWhite:1 alpha:0.15];
            [button addTarget:self action:@selector(sendKey:) forControlEvents:UIControlEventTouchUpInside];
        }
        [self addSubview:button];
    }
    [self updateModifiers];
    return self;
}

- (void)toggleModifier:(UIButton *)sender {
    _modifiers ^= 1 << sender.tag;
    [self updateModifiers];
}

- (void)resetModifiers {
    _modifiers = 0;
    [self updateModifiers];
}

- (void)updateModifiers {
    for (NSUInteger i = 0; i < 4; i++) {
        BOOL selected = (_modifiers & (1 << i)) != 0;
        UIButton *button = _modifierButtons[i];
        button.selected = selected;
        button.backgroundColor = selected ? [UIColor colorWithRed:0.16 green:0.46 blue:0.8 alpha:1] :
            [UIColor colorWithWhite:1 alpha:0.15];
        button.accessibilityTraits = UIAccessibilityTraitButton | (selected ? UIAccessibilityTraitSelected : 0);
    }
}

- (void)sendKey:(UIButton *)sender {
    [_delegate remoteKeyPressed:(uint8_t)sender.tag];
}
@end

static const CGFloat WheelRadius = 113.0;
static const CGFloat WheelInnerRadius = 51.0;
static const CGFloat WheelOuterRadius = 149.0;
static const CGFloat DisplayArcInnerRadius = 154.0;
static const CGFloat DisplayArcOuterRadius = 292.0;
static const CGFloat DisplayArcStart = -M_PI / 6;
static const CGFloat DisplayArcEnd = M_PI / 36;
// The display action occupies the third sector whenever it is available.
static const NSInteger DisplayActionIndex = 2;
static const CGFloat EdgeWidth = 20.0;
static const CGFloat EdgeSwipeTravel = 14.0;

@interface IPSRemoteMenuSwipe : UIGestureRecognizer
@property (nonatomic, readonly) CGPoint startPoint;
@property (nonatomic, readonly) CGPoint point;
@property (nonatomic, readonly) BOOL leftEdge;
@end

@implementation IPSRemoteMenuSwipe {
    UITouch *_touch;
}
@synthesize startPoint = _startPoint, point = _point, leftEdge = _leftEdge;

- (void)reset {
    _touch = nil;
    [super reset];
}

- (void)finishWithState:(UIGestureRecognizerState)state {
    self.state = self.state == UIGestureRecognizerStatePossible ? UIGestureRecognizerStateFailed : state;
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    if (_touch || touches.count != 1) {
        [self finishWithState:UIGestureRecognizerStateCancelled];
        return;
    }
    UITouch *touch = [touches anyObject];
    CGPoint point = [touch locationInView:self.view];
    CGRect bounds = self.view.bounds;
    BOOL left = point.x < CGRectGetMinX(bounds) + EdgeWidth;
    BOOL right = point.x >= CGRectGetMaxX(bounds) - EdgeWidth;
    // Keep clear of the iPad's top-edge system gesture.
    if (point.y < CGRectGetMinY(bounds) + 22 || !CGRectContainsPoint(bounds, point) || (!left && !right)) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }
    _touch = touch;
    _startPoint = _point = point;
    _leftEdge = left;
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    if (!_touch || ![touches containsObject:_touch]) return;
    _point = [_touch locationInView:self.view];
    if (self.state != UIGestureRecognizerStatePossible) {
        self.state = UIGestureRecognizerStateChanged;
        return;
    }
    CGFloat inward = _leftEdge ? _point.x - _startPoint.x : _startPoint.x - _point.x;
    CGFloat vertical = fabs(_point.y - _startPoint.y);
    if (inward > EdgeSwipeTravel && inward > vertical) {
        self.state = UIGestureRecognizerStateBegan;
    } else if (inward < -EdgeSwipeTravel || (vertical > EdgeSwipeTravel && vertical >= inward)) {
        self.state = UIGestureRecognizerStateFailed;
    }
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if (!_touch || ![touches containsObject:_touch]) return;
    _point = [_touch locationInView:self.view];
    [self finishWithState:UIGestureRecognizerStateEnded];
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    [self finishWithState:UIGestureRecognizerStateCancelled];
}
@end

static CGPoint wheelPoint(CGPoint center, CGFloat distance, CGFloat angle, BOOL leftEdge) {
    CGFloat x = distance * cos(angle);
    return CGPointMake(center.x + (leftEdge ? x : -x), center.y + distance * sin(angle));
}

static void drawWheelSector(CGContextRef ctx, CGPoint center, CGFloat inner, CGFloat outer,
                            CGFloat start, CGFloat end, BOOL leftEdge, BOOL selected) {
    CGFloat arcStart = leftEdge ? start : M_PI - start;
    CGFloat arcEnd = leftEdge ? end : M_PI - end;
    CGPoint outside = wheelPoint(center, outer, start, leftEdge);
    CGPoint inside = wheelPoint(center, inner, end, leftEdge);
    CGContextMoveToPoint(ctx, outside.x, outside.y);
    CGContextAddArc(ctx, center.x, center.y, outer, arcStart, arcEnd, !leftEdge);
    CGContextAddLineToPoint(ctx, inside.x, inside.y);
    CGContextAddArc(ctx, center.x, center.y, inner, arcEnd, arcStart, leftEdge);
    CGContextClosePath(ctx);
    UIColor *fill = selected ? [UIColor colorWithRed:0.15 green:0.42 blue:0.78 alpha:0.98] :
        [UIColor colorWithWhite:0.1 alpha:0.92];
    CGContextSetFillColorWithColor(ctx, fill.CGColor);
    CGContextFillPath(ctx);
}

static NSInteger displayChoiceAtPoint(CGFloat dx, CGFloat dy, NSUInteger count) {
    CGFloat distance = hypot(dx, dy), angle = atan2(dy, dx);
    if (!count || distance < DisplayArcInnerRadius || distance > DisplayArcOuterRadius ||
        angle < DisplayArcStart || angle >= DisplayArcEnd) return -1;
    NSInteger index = (NSInteger)floor((angle - DisplayArcStart) * count / (DisplayArcEnd - DisplayArcStart));
    return MIN((NSInteger)count - 1, index);
}
static void line(CGContextRef ctx, CGFloat x1, CGFloat y1, CGFloat x2, CGFloat y2) {
    CGContextMoveToPoint(ctx, x1, y1);
    CGContextAddLineToPoint(ctx, x2, y2);
}

static void icon(CGContextRef ctx, CGPoint point, IPSRemoteMenuAction action,
                 BOOL disconnected, BOOL showingMacBook, BOOL regionZoomed) {
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, point.x, point.y);
    CGContextSetLineWidth(ctx, 2);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetStrokeColorWithColor(ctx, [UIColor whiteColor].CGColor);
    switch (action) {
        case IPSRemoteMenuKeyboard: {
            CGContextAddRect(ctx, CGRectMake(-13, -8, 26, 16));
            for (int row = 0; row < 2; row++)
                for (int key = -8; key <= 8; key += 4)
                    line(ctx, key, -4 + row * 4, key + 1, -4 + row * 4);
            line(ctx, -6, 4, 6, 4);
            break;
        }
        case IPSRemoteMenuKeys:
            CGContextAddRect(ctx, CGRectMake(-12, -5, 9, 10));
            CGContextAddRect(ctx, CGRectMake(3, -5, 9, 10));
            line(ctx, -1, -10, 1, -10);
            line(ctx, -1, 10, 1, 10);
            break;
        case IPSRemoteMenuSettings: {
            for (int i = 0; i < 32; i++) {
                CGFloat angle = i * M_PI / 16;
                CGFloat radius = i % 4 == 0 || i % 4 == 3 ? 9 : 12;
                CGFloat x = radius * cos(angle), y = radius * sin(angle);
                if (i == 0) CGContextMoveToPoint(ctx, x, y);
                else CGContextAddLineToPoint(ctx, x, y);
            }
            CGContextClosePath(ctx);
            CGContextAddEllipseInRect(ctx, CGRectMake(-4, -4, 8, 8));
            break;
        }
        case IPSRemoteMenuDisconnect:
            if (disconnected) { // Connect
                line(ctx, -4, -8, 5, 0);
                line(ctx, 5, 0, -4, 8);
                line(ctx, -12, 0, 5, 0);
                break;
            }
            CGContextMoveToPoint(ctx, 7, -7);
            CGContextAddArc(ctx, 0, 1, 10, -M_PI / 4, 5 * M_PI / 4, 0);
            line(ctx, 0, -11, 0, 0);
            break;
        case IPSRemoteMenuDisplay:
            CGContextAddRect(ctx, CGRectMake(-12, -10, 24, 15));
            if (showingMacBook) {
                line(ctx, 0, 5, 0, 10);
                line(ctx, -5, 10, 5, 10);
            } else {
                line(ctx, -12, 5, -16, 9);
                line(ctx, -16, 9, 16, 9);
                line(ctx, 16, 9, 12, 5);
            }
            break;
        case IPSRemoteMenuRegionZoom:
            CGContextAddEllipseInRect(ctx, CGRectMake(-12, -12, 18, 18));
            line(ctx, 4, 4, 11, 11);
            line(ctx, -7, -3, 1, -3);
            if (!regionZoomed) line(ctx, -3, -7, -3, 1);
            break;
    }
    CGContextStrokePath(ctx);
    CGContextRestoreGState(ctx);
}

@interface IPSWheelDrawing : UIView
@property (nonatomic) CGPoint anchor;
@property (nonatomic) NSInteger selection;
@property (nonatomic) BOOL disconnected;
@property (nonatomic) BOOL offersDisplaySwitch;
@property (nonatomic) BOOL showingMacBook;
@property (nonatomic, copy) NSString *displayTitle;
@property (nonatomic, copy) NSArray *displayChoices;
@property (nonatomic) NSInteger displaySelection;
@property (nonatomic) BOOL regionZoomed;
@property (nonatomic) BOOL leftEdge;
- (NSUInteger)actionCount;
- (IPSRemoteMenuAction)actionAtIndex:(NSUInteger)index;
@end

@implementation IPSWheelDrawing
@synthesize anchor = _anchor, selection = _selection, disconnected = _disconnected;
@synthesize offersDisplaySwitch = _offersDisplaySwitch, showingMacBook = _showingMacBook;
@synthesize displayTitle = _displayTitle, displayChoices = _displayChoices, displaySelection = _displaySelection;
@synthesize regionZoomed = _regionZoomed, leftEdge = _leftEdge;

- (void)dealloc {
    [_displayTitle release];
    [_displayChoices release];
    [super dealloc];
}
- (NSUInteger)actionCount { return self.offersDisplaySwitch ? 6 : 5; }

- (IPSRemoteMenuAction)actionAtIndex:(NSUInteger)index {
    const IPSRemoteMenuAction actions[] = {IPSRemoteMenuKeyboard, IPSRemoteMenuKeys, IPSRemoteMenuDisplay,
                                           IPSRemoteMenuRegionZoom, IPSRemoteMenuSettings, IPSRemoteMenuDisconnect};
    return actions[!self.offersDisplaySwitch && index >= 2 ? index + 1 : index];
}

- (void)drawDisplayChoices:(CGContextRef)ctx {
    NSUInteger count = _displayChoices.count;
    if (!count || _selection != DisplayActionIndex) return;
    CGFloat step = (DisplayArcEnd - DisplayArcStart) / count;
    UIFont *font = [UIFont boldSystemFontOfSize:11];
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat start = DisplayArcStart + i * step;
        CGFloat end = start + step;
        drawWheelSector(ctx, _anchor, DisplayArcInnerRadius, DisplayArcOuterRadius,
                        start + 0.008, end - 0.008, _leftEdge, (NSInteger)i == _displaySelection);
        NSDictionary *choice = [_displayChoices objectAtIndex:i];
        NSString *name = [choice objectForKey:@"name"];
        if (![[choice objectForKey:@"isVirtual"] boolValue])
            name = [NSString stringWithFormat:@"%lu  %@", (unsigned long)i + 1, name];
        CGPoint point = wheelPoint(_anchor, (DisplayArcInnerRadius + DisplayArcOuterRadius) / 2,
                                   (start + end) / 2, _leftEdge);
        [[UIColor whiteColor] setFill];
        [name drawInRect:CGRectMake(point.x - 56, point.y - 7, 112, 14) withFont:font
           lineBreakMode:NSLineBreakByTruncatingTail alignment:NSTextAlignmentCenter];
    }
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGFloat step = M_PI / self.actionCount;
    for (NSUInteger i = 0; i < self.actionCount; i++) {
        CGFloat start = -M_PI_2 + i * step + 0.014;
        CGFloat end = -M_PI_2 + (i + 1) * step - 0.014;
        drawWheelSector(ctx, _anchor, WheelInnerRadius, WheelOuterRadius, start, end,
                        _leftEdge, (NSInteger)i == _selection);
        IPSRemoteMenuAction action = [self actionAtIndex:i];
        CGPoint point = wheelPoint(_anchor, WheelRadius, (start + end) / 2, _leftEdge);
        if (action == IPSRemoteMenuDisplay) {
            NSString *title = _displayTitle ?: (_showingMacBook ? @"Virtual" : @"MacBook");
            UIFont *font = [UIFont boldSystemFontOfSize:10];
            [[UIColor whiteColor] setFill];
            [title drawInRect:CGRectMake(point.x - 28, point.y + 8, 56, 13) withFont:font
                lineBreakMode:NSLineBreakByTruncatingTail alignment:NSTextAlignmentCenter];
            point.y -= 5;
        }
        icon(ctx, point, action, _disconnected, _showingMacBook, _regionZoomed);
    }
    [self drawDisplayChoices:ctx];
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.1 alpha:0.9].CGColor);
    CGContextFillEllipseInRect(ctx, CGRectMake(_anchor.x - 23, _anchor.y - 23, 46, 46));
}
@end

@implementation IPSRemoteMenu {
    IPSWheelDrawing *_wheel;
    IPSRemoteMenuSwipe *_edgeSwipe;
    CGPoint _anchor;
    BOOL _open, _leftEdge;
    BOOL _regionZoomed;
}
@synthesize delegate = _delegate;
@synthesize disconnected = _disconnected;
@synthesize offersDisplaySwitch = _offersDisplaySwitch, showingMacBook = _showingMacBook;
@synthesize displayTitle = _displayTitle, displayChoices = _displayChoices;
@synthesize keyboardTop = _keyboardTop;

- (BOOL)regionZoomed { return _regionZoomed; }

- (void)setRegionZoomed:(BOOL)zoomed {
    _regionZoomed = zoomed;
    _wheel.regionZoomed = zoomed;
    if (_open) [_wheel setNeedsDisplay];
}

- (id)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _edgeSwipe = [[IPSRemoteMenuSwipe alloc] initWithTarget:self action:@selector(handleEdgeSwipe:)];
    _wheel = [[[IPSWheelDrawing alloc] initWithFrame:CGRectZero] autorelease];
    _wheel.backgroundColor = [UIColor clearColor];
    _wheel.alpha = 0;
    _wheel.opaque = NO;
    _wheel.userInteractionEnabled = NO;
    [self addSubview:_wheel];
    return self;
}

- (void)dealloc {
    [_edgeSwipe removeTarget:self action:@selector(handleEdgeSwipe:)];
    [_edgeSwipe release];
    [_displayTitle release];
    [_displayChoices release];
    [super dealloc];
}

- (UIGestureRecognizer *)edgeSwipe { return _edgeSwipe; }

- (void)openWheelAt:(CGPoint)start leftEdge:(BOOL)leftEdge {
    _leftEdge = leftEdge;
    CGFloat halfHeight = WheelOuterRadius + 5;
    CGFloat halfWidth = self.displayChoices.count ? DisplayArcOuterRadius + 5 : halfHeight;
    CGFloat bottom = self.keyboardTop > 0 ? self.keyboardTop : self.bounds.size.height;
    CGFloat y = MAX(halfHeight, MIN(bottom - halfHeight, start.y));
    _anchor = CGPointMake(_leftEdge ? 4 : self.bounds.size.width - 4, y);
    _wheel.frame = CGRectMake(_leftEdge ? 0 : _anchor.x - halfWidth, y - halfHeight,
                              halfWidth + 4, 2 * halfHeight);
    _wheel.anchor = CGPointMake(_leftEdge ? 4 : halfWidth, halfHeight);
    _wheel.leftEdge = _leftEdge;
    _wheel.disconnected = self.disconnected;
    _wheel.offersDisplaySwitch = self.offersDisplaySwitch;
    _wheel.showingMacBook = self.showingMacBook;
    _wheel.displayTitle = self.displayTitle;
    _wheel.displayChoices = self.displayChoices;
    _wheel.selection = -1;
    _wheel.displaySelection = -1;
    _open = YES;
    [_wheel setNeedsDisplay];
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ _wheel.alpha = 1; } completion:nil];
}

- (void)handleEdgeSwipe:(IPSRemoteMenuSwipe *)swipe {
    CGPoint point = [self convertPoint:swipe.point fromView:swipe.view];
    if (swipe.state == UIGestureRecognizerStateBegan) {
        [self openWheelAt:[self convertPoint:swipe.startPoint fromView:swipe.view] leftEdge:swipe.leftEdge];
    }
    if (!_open) return;
    if (swipe.state == UIGestureRecognizerStateCancelled) {
        [self closeWheel];
        return;
    }
    NSInteger selection = [self selectionAt:point];
    NSInteger displaySelection = -1;
    BOOL displayBridge = NO;
    if (_wheel.displayChoices.count &&
        (selection == DisplayActionIndex || _wheel.selection == DisplayActionIndex)) {
        CGFloat dx = _leftEdge ? point.x - _anchor.x : _anchor.x - point.x;
        CGFloat dy = point.y - _anchor.y;
        CGFloat distance = hypot(dx, dy), angle = atan2(dy, dx);
        BOOL visibleDisplaySector = selection == DisplayActionIndex && distance <= WheelOuterRadius;
        displaySelection = displayChoiceAtPoint(dx, dy, _wheel.displayChoices.count);
        if (displaySelection >= 0) selection = DisplayActionIndex;
        else if (!visibleDisplaySector && distance >= WheelOuterRadius - 24 && distance < DisplayArcInnerRadius &&
                 angle >= DisplayArcStart - M_PI * 8 / 180 && angle < DisplayArcEnd + M_PI * 8 / 180) {
            // Keep the arc visible while the finger crosses the space between the two rings.
            selection = DisplayActionIndex;
            displayBridge = YES;
        } else if (!visibleDisplaySector && selection == DisplayActionIndex) selection = -1;
    }
    if (swipe.state == UIGestureRecognizerStateEnded) {
        [self closeWheel];
        if (displaySelection >= 0) {
            NSDictionary *choice = [_wheel.displayChoices objectAtIndex:(NSUInteger)displaySelection];
            [_delegate remoteDisplaySelected:[[choice objectForKey:@"id"] unsignedIntValue]];
        } else if (selection >= 0 && !displayBridge) {
            [_delegate remoteMenuSelected:[_wheel actionAtIndex:(NSUInteger)selection]];
        }
    } else if (selection != _wheel.selection || displaySelection != _wheel.displaySelection) {
        _wheel.selection = selection;
        _wheel.displaySelection = displaySelection;
        [_wheel setNeedsDisplay];
    }
}

- (NSInteger)selectionAt:(CGPoint)point {
    CGFloat dx = _leftEdge ? point.x - _anchor.x : _anchor.x - point.x;
    CGFloat dy = point.y - _anchor.y;
    if (dx < 20 || hypot(dx, dy) < WheelInnerRadius) return -1;
    NSInteger count = (NSInteger)_wheel.actionCount;
    return MIN(count - 1, MAX(0, (NSInteger)floor((atan2(dy, dx) + M_PI_2) * count / M_PI)));
}

- (void)closeWheel {
    if (!_open) return;
    _open = NO;
    [UIView animateWithDuration:0.10 delay:0 options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ _wheel.alpha = 0; } completion:nil];
}
@end

@implementation IPSRegionSelection {
    CGRect _limit, _selection;
    UITouch *_touch;
    CGPoint _start;
}
@synthesize delegate = _delegate;

- (id)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = [UIColor clearColor];
    self.opaque = NO;
    self.hidden = YES;
    self.multipleTouchEnabled = YES;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    return self;
}

- (void)beginWithinRect:(CGRect)rect {
    if (CGRectIsEmpty(rect)) return;
    _limit = rect;
    _selection = CGRectNull;
    _touch = nil;
    self.hidden = NO;
    [self setNeedsDisplay];
}

- (void)cancel {
    _touch = nil;
    self.hidden = YES;
}

- (void)drawRect:(CGRect)rect {
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(context, [UIColor colorWithWhite:0 alpha:0.28].CGColor);
    CGContextAddRect(context, self.bounds);
    if (!CGRectIsEmpty(_selection)) CGContextAddRect(context, _selection);
    CGContextEOFillPath(context);
    if (CGRectIsEmpty(_selection)) return;
    CGContextSetStrokeColorWithColor(context, [UIColor whiteColor].CGColor);
    CGContextStrokeRectWithWidth(context, _selection, 2);
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    if (_touch || touches.count != 1) { [self cancel]; return; }
    _touch = [touches anyObject];
    _start = [_touch locationInView:self];
    if (!CGRectContainsPoint(_limit, _start)) [self cancel];
}

- (CGRect)selectionToPoint:(CGPoint)point {
    CGRect box = CGRectMake(MIN(_start.x, point.x), MIN(_start.y, point.y),
                            fabs(point.x - _start.x), fabs(point.y - _start.y));
    return CGRectIntersection(box, _limit);
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    if (!_touch || ![touches containsObject:_touch]) return;
    _selection = [self selectionToPoint:[_touch locationInView:self]];
    [self setNeedsDisplay];
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if (!_touch || ![touches containsObject:_touch]) return;
    CGRect selection = [self selectionToPoint:[_touch locationInView:self]];
    [self cancel];
    if (!CGRectIsNull(selection) && selection.size.width >= 24 && selection.size.height >= 24)
        [_delegate remoteRegionSelected:selection];
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    [self cancel];
}
@end
