#import <UIKit/UIKit.h>
#import <LocalAuthentication/LocalAuthentication.h>

/// 凭据保留在 Keychain，系统验证和安全输入由原生界面完成。
@interface HiLinkaRemoteCredentialVault : NSObject
- (BOOL)saved:(NSString *)scope;
- (void)forget:(NSString *)scope;
- (void)authenticate:(NSString *)scope presenter:(UIViewController *)presenter valid:(BOOL (^)(void))valid secret:(void (^)(NSData *))secret result:(void (^)(NSString *))result;
- (void)cancel;
@end
