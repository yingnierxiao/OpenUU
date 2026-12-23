#import "HiLinkaRemoteSession.h"
static HiLinkaRemoteSession *session;
/// 原生 ABI 只接受业务命令；宿主 UIView 只能由 Rust 获取。
extern "C" char *hilinka_mobile_command(const char *action,const char *request,void *parent){
    @try {
        if(!NSThread.isMainThread)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"远控操作必须在主线程执行" userInfo:nil];
        NSString *name=action?@(action):@"";
        NSDictionary *input=request?[NSJSONSerialization JSONObjectWithData:[@(request) dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]:@{};
        NSDictionary *result;
        if([name isEqual:@"remoteAvailable"])result=@{@"available":@YES};
        else if([name isEqual:@"remoteCreate"]){[session destroy];session=[[HiLinkaRemoteSession alloc]initWithDirectory:input[@"directory"] name:input[@"name"]];if(!session)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"原生远控初始化失败" userInfo:nil];result=@{};}
        else if([name isEqual:@"remoteDestroy"]){[session destroy];session=nil;result=@{};}
        else {if(!session)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"远控组件尚未初始化" userInfo:nil];result=[name isEqual:@"remoteSurface"]?[session surface:input parent:(__bridge UIView *)parent]:[session action:input];}
        NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"ok":@YES,@"result":result?:@{}} options:0 error:nil];return strdup([[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
    }@catch(NSException *error){NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"ok":@NO,@"error":error.reason?:@"原生远控操作失败"} options:0 error:nil];return strdup([[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding].UTF8String);}
}
extern "C" void hilinka_mobile_free(char *value){free(value);}
