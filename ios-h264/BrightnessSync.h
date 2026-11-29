#import "IPSSettingsPanel.h"

@interface IPSBrightnessSync : NSObject
@property (nonatomic) NSUInteger options;
@property (nonatomic, readonly) uint8_t subscription;
@property (nonatomic, readonly) NSString *detail;
@property (nonatomic, readonly) BOOL canMatch;
@property (nonatomic, readonly) BOOL canReset;

- (void)setForeground:(BOOL)active;
- (void)setDisplayReady:(BOOL)ready;
- (void)resetHost;
- (void)receiveMode:(uint8_t)mode level:(uint16_t)level snapshot:(BOOL)snapshot;
- (BOOL)beginMatch;
- (void)resetMatch;
@end
