#import <UIKit/UIKit.h>
#import "openuu_core.h"
/// 隐藏的原生编辑宿主只保留输入法组合文字，确认后立即直通远端并清空。
@interface HiLinkaRemoteKeyboard : UITextView <UITextViewDelegate>
- (instancetype)initWithRuntime:(OpenUURuntime *)runtime window:(uint32_t)window valid:(BOOL (^)(void))valid;
- (void)close;
@end
