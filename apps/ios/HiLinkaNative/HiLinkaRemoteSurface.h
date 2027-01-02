#import <UIKit/UIKit.h>
#import "openuu_core.h"

/// 硬件解码画面和触控输入，所有布局与事件均在 UIKit 主线程处理。
@interface HiLinkaRemoteSurface : UIView
@property(nonatomic,assign) OpenUURuntime *runtime;
@property(nonatomic,assign) uint32_t windowID;
- (void)video:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags width:(uint16_t)width height:(uint16_t)height;
/// 在当前原生光标处执行工具栏的左右键或滚轮操作。
- (void)pointerAction:(NSString *)operation;
/// 更新远端通知的光标形状。
- (void)cursorKind:(NSString *)kind;
- (void)configure:(NSDictionary *)settings;
- (void)releasePointer;
/// 被控端的归一化光标用于软键盘遮挡时平移画面。
- (void)remotePointer:(CGPoint)pointer;
@end
