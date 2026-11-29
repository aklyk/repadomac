#import "RemoteGestures.h"
#import <UIKit/UIGestureRecognizerSubclass.h>

static const NSTimeInterval FingerJoinDelay = 0.085;
static const CGFloat SingleFingerTravel = 9;

static NSTimeInterval touchTimestamp(NSSet *touches) {
    return [(UITouch *)[touches anyObject] timestamp];
}

@implementation IPSRemoteGestures {
    UITouch *_touches[4];
    CGPoint _firstLocations[4];
    NSUInteger _count;
    NSUInteger _remaining;
    NSTimeInterval _countReached, _lastScrollTime;
    CGPoint _startPoint, _lastPoint;
    CGFloat _startSpread, _lastSpread;
    BOOL _hadLift, _moved;
}

@synthesize remoteAction = _remoteAction, remotePoint = _remotePoint, delta = _delta, zoom = _zoom;
@synthesize scrollInterval = _scrollInterval;

- (void)reset {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(failSingle) object:nil];
    memset(_touches, 0, sizeof(_touches));
    _count = _remaining = 0;
    _hadLift = _moved = NO;
    _remoteAction = IPSRemoteGestureNone;
    _delta = CGPointZero;
    _lastScrollTime = _scrollInterval = 0;
    _zoom = 0;
    [super reset];
}

- (void)failSingle {
    if (_count == 1 && self.state == UIGestureRecognizerStatePossible) {
        self.state = UIGestureRecognizerStateFailed;
    }
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    if (_hadLift || _count + touches.count > 4 || self.state != UIGestureRecognizerStatePossible) {
        self.state = self.state == UIGestureRecognizerStatePossible ? UIGestureRecognizerStateFailed :
            UIGestureRecognizerStateCancelled;
        return;
    }
    if (!_count) _remoteAction = IPSRemoteGestureNone;
    for (UITouch *touch in touches) {
        _touches[_count] = touch;
        _firstLocations[_count] = [touch locationInView:self.view];
        _count++;
        _remaining++;
    }
    if (_count == 1) {
        [self performSelector:@selector(failSingle) withObject:nil afterDelay:FingerJoinDelay
                      inModes:@[NSRunLoopCommonModes]];
    } else {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(failSingle) object:nil];
    }
    _countReached = touchTimestamp(touches);
    [self measurePoint:&_startPoint spread:&_startSpread];
    _lastPoint = _startPoint;
    _lastSpread = _startSpread;
}

- (void)measurePoint:(CGPoint *)center spread:(CGFloat *)spread {
    CGPoint centroid = CGPointZero;
    for (NSUInteger i = 0; i < _count; i++) {
        CGPoint point = [_touches[i] locationInView:self.view];
        centroid.x += point.x / _count;
        centroid.y += point.y / _count;
        if (hypot(point.x - _firstLocations[i].x, point.y - _firstLocations[i].y) > 11) _moved = YES;
    }
    *center = centroid;
    *spread = 0;
    for (NSUInteger i = 0; i < _count; i++) {
        CGPoint point = [_touches[i] locationInView:self.view];
        *spread += hypot(point.x - centroid.x, point.y - centroid.y) / _count;
    }
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    if (_hadLift) return;
    CGPoint point;
    CGFloat spread;
    [self measurePoint:&point spread:&spread];
    CGFloat travel = hypot(point.x - _startPoint.x, point.y - _startPoint.y);
    if (_count == 1 && travel >= SingleFingerTravel) { [self failSingle]; return; }
    NSTimeInterval timestamp = touchTimestamp(touches);
    if (_count != 2 || timestamp - _countReached < FingerJoinDelay) return;
    UIGestureRecognizerState next = UIGestureRecognizerStateChanged;
    if (self.state == UIGestureRecognizerStatePossible) {
        CGFloat separation = fabs(spread - _startSpread);
        if (separation >= 9 && separation >= travel * 0.40 && _startSpread >= 10) {
            _remoteAction = IPSRemoteGestureZoom;
        } else if (travel >= 8) {
            _remoteAction = IPSRemoteGestureScroll;
        } else {
            return;
        }
        next = UIGestureRecognizerStateBegan;
    }
    _remotePoint = point;
    if (_remoteAction == IPSRemoteGestureScroll) {
        // The movement used to recognize the gesture does not scroll the content.
        BOOL began = next == UIGestureRecognizerStateBegan;
        _delta = began ? CGPointZero : CGPointMake(point.x - _lastPoint.x, point.y - _lastPoint.y);
        _scrollInterval = began ? 0 : timestamp - _lastScrollTime;
        _lastScrollTime = timestamp;
    } else if (_remoteAction == IPSRemoteGestureZoom) {
        _zoom = _lastSpread > 0 ? (spread / _lastSpread - 1) * 120 : 0;
        if (fabs(_zoom) < 2 && next != UIGestureRecognizerStateBegan) return;
    }
    _lastPoint = point;
    _lastSpread = spread;
    self.state = next;
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if (!_count) return;
    if (_remoteAction == IPSRemoteGestureScroll) {
        if (!_hadLift) {
            _hadLift = YES;
            self.state = UIGestureRecognizerStateEnded;
        }
        return;
    }
    if (!_hadLift && self.state == UIGestureRecognizerStatePossible) {
        CGPoint point;
        CGFloat spread;
        [self measurePoint:&point spread:&spread];
        _remotePoint = point;
        CGFloat dx = point.x - _startPoint.x, dy = point.y - _startPoint.y;
        if (_count == 2 && !_moved && touchTimestamp(touches) - _countReached < 0.35) {
            _remoteAction = IPSRemoteGestureRightClick;
        } else if (_count == 3) {
            if (fabs(dx) > 55 && fabs(dx) > fabs(dy) * 1.3) {
                _remoteAction = dx < 0 ? IPSRemoteGestureNextSpace : IPSRemoteGesturePreviousSpace;
            } else if (fabs(dy) > 55 && fabs(dy) > fabs(dx) * 1.3) {
                _remoteAction = dy < 0 ? IPSRemoteGestureMissionControl : IPSRemoteGestureLaunchpad;
            }
        } else if (_count == 4 && spread > _startSpread + 24 && spread > _startSpread * 1.23) {
            _remoteAction = IPSRemoteGestureShowDesktop;
        }
    }
    _hadLift = YES;
    _remaining -= MIN(_remaining, touches.count);
    if (_remaining) return;
    if (self.state == UIGestureRecognizerStatePossible) {
        self.state = _remoteAction == IPSRemoteGestureNone ? UIGestureRecognizerStateFailed :
            UIGestureRecognizerStateRecognized;
    } else {
        self.state = UIGestureRecognizerStateEnded;
    }
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    self.state = self.state == UIGestureRecognizerStatePossible ? UIGestureRecognizerStateFailed :
        UIGestureRecognizerStateCancelled;
}
@end
