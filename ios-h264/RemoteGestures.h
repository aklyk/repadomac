#import <UIKit/UIKit.h>

typedef NS_ENUM(NSUInteger, IPSRemoteGestureAction) {
    IPSRemoteGestureMissionControl = 0,
    IPSRemoteGestureLaunchpad = 1,
    IPSRemoteGestureNextSpace = 2,
    IPSRemoteGesturePreviousSpace = 3,
    IPSRemoteGestureShowDesktop = 4,
    IPSRemoteGestureRightClick,
    IPSRemoteGestureScroll,
    IPSRemoteGestureZoom,
    IPSRemoteGestureNone
};

/// One recognizer owns every multiple-finger sequence. A gesture can turn
/// into a larger-finger gesture only before its first remote event.
@interface IPSRemoteGestures : UIGestureRecognizer
@property (nonatomic, readonly) IPSRemoteGestureAction remoteAction;
@property (nonatomic, readonly) CGPoint remotePoint;
@property (nonatomic, readonly) CGPoint delta;
@property (nonatomic, readonly) NSTimeInterval scrollInterval;
@property (nonatomic, readonly) CGFloat zoom;
@end
