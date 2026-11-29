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

/// Captures touches starting in either edge strip. Its animated wheel stays
/// in this overlay while the video view and its coordinate space stay fixed.
@interface IPSRemoteMenu : UIView
@property (nonatomic, assign) id<IPSRemoteOverlayDelegate> delegate;
@property (nonatomic) BOOL disconnected;
@property (nonatomic) BOOL offersDisplaySwitch;
@property (nonatomic) BOOL showingMacBook;
@property (nonatomic) BOOL regionZoomed;
@property (nonatomic) CGFloat keyboardTop;
@end

@interface IPSRegionSelection : UIView
@property (nonatomic, assign) id<IPSRemoteOverlayDelegate> delegate;
- (void)beginWithinRect:(CGRect)rect;
- (void)cancel;
@end
