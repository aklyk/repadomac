#import <UIKit/UIKit.h>

typedef NS_ENUM(NSUInteger, IPSRemoteMenuAction) {
    IPSRemoteMenuKeyboard,
    IPSRemoteMenuKeys,
    IPSRemoteMenuSettings,
    IPSRemoteMenuDisconnect,
    IPSRemoteMenuDisplay,
    IPSRemoteMenuRegionZoom
};

@protocol IPSRemoteOverlayDelegate <NSObject>
- (void)remoteMenuSelected:(IPSRemoteMenuAction)action;
- (void)remoteDisplaySelected:(uint32_t)identifier;
- (void)remoteKeyboardInserted:(NSString *)text;
- (void)remoteKeyPressed:(uint8_t)key;
- (void)remoteRegionSelected:(CGRect)rect;
@end

enum {
    IPSKeyReturn = 36,
    IPSKeyTab = 48,
    IPSKeyBackspace = 51,
    IPSKeyEscape = 53,
    IPSKeyLeft = 123,
    IPSKeyRight = 124,
    IPSKeyDown = 125,
    IPSKeyUp = 126
};

@interface IPSRemoteKeyboard : UIView <UIKeyInput>
@property (nonatomic, assign) id<IPSRemoteOverlayDelegate> delegate;
@end

@interface IPSRemoteKeys : UIView
@property (nonatomic, assign) id<IPSRemoteOverlayDelegate> delegate;
@property (nonatomic, readonly) uint8_t modifiers;
- (void)resetModifiers;
@end

/// Draws the wheel for an inward swipe from either edge of the video view.
@interface IPSRemoteMenu : UIView
@property (nonatomic, assign) id<IPSRemoteOverlayDelegate> delegate;
@property (nonatomic, readonly) UIGestureRecognizer *edgeSwipe;
@property (nonatomic) BOOL disconnected;
@property (nonatomic) BOOL offersDisplaySwitch;
@property (nonatomic) BOOL showingMacBook;
@property (nonatomic, copy) NSString *displayTitle;
@property (nonatomic, copy) NSArray *displayChoices;
@property (nonatomic) BOOL regionZoomed;
@property (nonatomic) CGFloat keyboardTop;
@end

@interface IPSRegionSelection : UIView
@property (nonatomic, assign) id<IPSRemoteOverlayDelegate> delegate;
- (void)beginWithinRect:(CGRect)rect;
- (void)cancel;
@end
