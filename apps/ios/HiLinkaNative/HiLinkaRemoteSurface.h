#import <UIKit/UIKit.h>
#import "openuu_core.h"

/// 硬件解码画面和触控输入，所有布局与事件均在 UIKit 主线程处理。
@interface HiLinkaRemoteSurface : UIView
@property(nonatomic,assign) OpenUURuntime *runtime;
@property(nonatomic,assign) uint32_t windowID;
- (void)video:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags width:(uint16_t)width height:(uint16_t)height;
@end
