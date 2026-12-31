#import "HiLinkaRemoteCredentialVault.h"
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>

@implementation HiLinkaRemoteCredentialVault {
    LAContext *_context;
    UIAlertController *_dialog;
    NSUInteger _generation;
}
/// 只用账号和已验证设备身份的摘要作 Keychain 名称，不保存可变地址。
- (NSString *)identifier:(NSString *)scope {
    NSData *data=[scope dataUsingEncoding:NSUTF8StringEncoding];unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    NSMutableString *key=[NSMutableString stringWithCapacity:64];for(int i=0;i<CC_SHA256_DIGEST_LENGTH;i++)[key appendFormat:@"%02x",digest[i]];return key;
}
/// 查询限定为本机、指定条目，不同步到 iCloud。
- (NSMutableDictionary *)query:(NSString *)scope {return [@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,(__bridge id)kSecAttrService:@"com.hilinka.remote.password",(__bridge id)kSecAttrAccount:[self identifier:scope]} mutableCopy];}
/// 读取属性不会解密密码，也不会将任何凭据放入快照。
- (BOOL)saved:(NSString *)scope {
    NSMutableDictionary *query=[self query:scope];query[(__bridge id)kSecReturnAttributes]=@YES;LAContext *context=[LAContext new];context.interactionNotAllowed=YES;query[(__bridge id)kSecUseAuthenticationContext]=context;
    OSStatus status=SecItemCopyMatching((__bridge CFDictionaryRef)query,NULL);return status==errSecSuccess||status==errSecInteractionNotAllowed;
}
/// 删除当前设备和登录用户的条目，同时取消未完成的验证。
- (void)forget:(NSString *)scope {[self cancel];SecItemDelete((__bridge CFDictionaryRef)[self query:scope]);}
/// 首次安全输入后验证生物识别，再使用 biometryCurrentSet 创建本机 Keychain 条目。
- (void)authenticate:(NSString *)scope presenter:(UIViewController *)presenter valid:(BOOL (^)(void))valid secret:(void (^)(NSData *))secret result:(void (^)(NSString *))result {
    [self cancel];NSUInteger token=_generation;
    LAContext *context=[LAContext new];context.localizedFallbackTitle=@"";context.touchIDAuthenticationAllowableReuseDuration=0;NSError *error=nil;
    if(![context canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:&error]||!valid()){result(@"请先启用本机指纹或面容；远端必须保持锁屏授权有效");return;}
    _context=context;
    __weak HiLinkaRemoteCredentialVault *weak=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,28*NSEC_PER_SEC),dispatch_get_main_queue(),^{HiLinkaRemoteCredentialVault *owner=weak;if(owner&&owner->_generation==token)[owner cancel];});
    if([self saved:scope]){
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSMutableDictionary *query=[self query:scope];query[(__bridge id)kSecReturnData]=@YES;query[(__bridge id)kSecUseAuthenticationContext]=context;context.localizedReason=@"验证后解锁当前远端设备";
            CFTypeRef raw=NULL;OSStatus status=SecItemCopyMatching((__bridge CFDictionaryRef)query,&raw);NSData *rawValue=CFBridgingRelease(raw);NSMutableData *value=[rawValue mutableCopy];
            dispatch_async(dispatch_get_main_queue(),^{
                @try {
                    if(token!=self->_generation||!valid())return;
                    if(status==errSecSuccess&&value.length>0&&value.length<=1024)secret(value);else result(@"验证已取消，或受保护密码已失效，请重新保存");
                } @finally { [value resetBytesInRange:NSMakeRange(0,value.length)];if(token==self->_generation)[self cancel]; }
            });
        });return;
    }
    _dialog=[UIAlertController alertControllerWithTitle:@"保存此设备的系统密码" message:@"密码仅受保护地保存在本机，每次使用均需指纹或面容验证。" preferredStyle:UIAlertControllerStyleAlert];
    [_dialog addTextFieldWithConfigurationHandler:^(UITextField *field){field.secureTextEntry=YES;field.placeholder=@"远端系统登录密码";field.textContentType=@"";field.autocorrectionType=UITextAutocorrectionTypeNo;field.spellCheckingType=UITextSpellCheckingTypeNo;}];
    [_dialog addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action){[weak cancel];result(@"已取消保存");}]];
    [_dialog addAction:[UIAlertAction actionWithTitle:@"验证并保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        HiLinkaRemoteCredentialVault *owner=weak;if(!owner||token!=owner->_generation||!valid())return;
        UITextField *field=owner->_dialog.textFields.firstObject;NSMutableData *value=[[field.text dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];field.text=@"";owner->_dialog=nil;
        if(!value.length||value.length>1024){result(@"密码长度必须在 1 到 1024 字节之间");[owner cancel];return;}
        [context evaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics localizedReason:@"验证并加密保存远端系统密码" reply:^(BOOL ok,NSError *error){dispatch_async(dispatch_get_main_queue(),^{
            @try {
                if(!ok||token!=owner->_generation||!valid())return;
                CFErrorRef accessError=NULL;SecAccessControlRef access=SecAccessControlCreateWithFlags(NULL,kSecAttrAccessibleWhenUnlockedThisDeviceOnly,kSecAccessControlBiometryCurrentSet,&accessError);
                if(accessError)CFRelease(accessError);
                if(!access){result(@"无法创建生物识别保护");return;}
                NSMutableDictionary *query=[owner query:scope];query[(__bridge id)kSecAttrAccessControl]=CFBridgingRelease(access);query[(__bridge id)kSecValueData]=value;
                if(SecItemAdd((__bridge CFDictionaryRef)query,NULL)==errSecSuccess&&valid())secret(value);else result(@"密码保存失败");
            } @finally { [value resetBytesInRange:NSMakeRange(0,value.length)];if(token==owner->_generation)[owner cancel]; }
        });}];
    }]];
    [presenter presentViewController:_dialog animated:YES completion:nil];
}
/// 断连、取消或目标切换终止系统授权，清空安全文本框。
- (void)cancel {_generation++;[_context invalidate];_context=nil;for(UITextField *field in _dialog.textFields)field.text=@"";[_dialog dismissViewControllerAnimated:NO completion:nil];_dialog=nil;}
@end
