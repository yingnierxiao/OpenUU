#import <UIKit/UIKit.h>
#import "openuu_core.h"
/// 原生文档选择器负责本机授权，目录与数据流复用 OpenUU 文件协议。
@interface HiLinkaRemoteFiles : UITableViewController <UIDocumentPickerDelegate>
- (instancetype)initWithRuntime:(OpenUURuntime *)runtime valid:(BOOL (^)(void))valid closed:(void (^)(void))closed;
- (void)control:(NSDictionary *)event;
- (void)close;
@end
