#import <UIKit/UIKit.h>
#import "openuu_core.h"

/// iOS 仅提供主控；系统级全机输入注入不属于公开 iOS API。
@class HiLinkaRemoteCallback;
@interface HiLinkaRemoteSession : NSObject
- (instancetype)initWithDirectory:(NSString *)directory name:(NSString *)name;
- (NSDictionary *)action:(NSDictionary *)request;
- (NSDictionary *)surface:(NSDictionary *)request parent:(UIView *)parent;
- (void)callbackStatus:(NSString *)message from:(HiLinkaRemoteCallback *)callback;
- (void)callbackControl:(NSDictionary *)event from:(HiLinkaRemoteCallback *)callback;
- (void)callbackGap:(uint32_t)window from:(HiLinkaRemoteCallback *)callback;
- (void)callbackVideo:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags
              window:(uint32_t)window width:(uint16_t)width height:(uint16_t)height
                from:(HiLinkaRemoteCallback *)callback;
- (void)callbackAudio:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags channels:(uint8_t)channels rate:(uint32_t)rate timestamp:(uint64_t)timestamp from:(HiLinkaRemoteCallback *)callback;
- (void)invalidate;
- (void)destroy;
@end
