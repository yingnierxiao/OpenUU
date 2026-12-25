#import "HiLinkaRemoteSession.h"
#import "HiLinkaRemoteSurface.h"
#import "HiLinkaRemoteCallback.h"

@interface HiLinkaRemoteSession ()
- (void)status:(NSString *)status;
- (void)control:(NSDictionary *)control;
- (void)video:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags window:(uint32_t)window width:(uint16_t)width height:(uint16_t)height;
@end
@implementation HiLinkaRemoteSession {
    OpenUURuntime *_runtime;
    HiLinkaRemoteCallback *_callbacks;
    NSMutableDictionary<NSNumber *,NSNumber *> *_keyframeRequests;
    NSDictionary *_profile;
    NSString *_binding;
    NSString *_sessionID;
    NSString *_target;
    NSString *_status;
    NSString *_cursorKind;
    NSTimeInterval _expires;
    BOOL _connected;
    BOOL _destroyed;
    uint64_t _frames;
    NSArray *_apps;
    NSMutableDictionary<NSNumber *,NSDictionary *> *_windows;
    NSMutableSet<NSNumber *> *_closed;
    NSMutableDictionary<NSNumber *,HiLinkaRemoteSurface *> *_surfaces;
    dispatch_source_t _timer;
}
- (instancetype)initWithDirectory:(NSString *)directory name:(NSString *)name {
    if((self=[super init])){
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:@{NSFileProtectionKey:NSFileProtectionCompleteUntilFirstUserAuthentication} error:nil];
        _keyframeRequests=[NSMutableDictionary new];
        _runtime=openuu_runtime_create_with_dir(name.UTF8String,directory.UTF8String);
        if(!_runtime||openuu_mesh_enable(_runtime)!=0){[self destroy];return nil;}
        openuu_set_client_no_trust(_runtime,true);_windows=[NSMutableDictionary new];_closed=[NSMutableSet new];_surfaces=[NSMutableDictionary new];_apps=@[];_profile=@{};_target=@"";_status=@"";
        _timer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());
        __weak HiLinkaRemoteSession *weak=self;dispatch_source_set_timer(_timer,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),NSEC_PER_SEC,NSEC_PER_MSEC*100);dispatch_source_set_event_handler(_timer,^{HiLinkaRemoteSession *session=weak;if(session&&session->_expires<=NSDate.date.timeIntervalSince1970)[session invalidate];});dispatch_resume(_timer);
    }return self;
}
- (void)requireSession:(NSDictionary *)request {
    if(!_connected||_destroyed||_expires<=NSDate.date.timeIntervalSince1970||![request[@"target"] isEqual:_target]||![request[@"session_id"] isEqual:_sessionID])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"远控会话已失效" userInfo:nil];
}
- (NSDictionary *)action:(NSDictionary *)request {
    if(_destroyed)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"远控组件已销毁" userInfo:nil];
    if(_expires<=NSDate.date.timeIntervalSince1970)[self invalidate];
    NSString *action=request[@"action"];
    if([action isEqual:@"identity"]){char *raw=openuu_mesh_identity_json(_runtime);NSDictionary *identity=raw?[NSJSONSerialization JSONObjectWithData:[@(raw) dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]:nil;if(raw)openuu_free_string(raw);return identity?:@{};}
    if([action isEqual:@"configure"]){
        NSDictionary *profile=request[@"profile"];NSString *binding=[NSString stringWithFormat:@"%@|%@",profile[@"local_ip"],profile[@"network"]];
        if(_binding&&![_binding isEqual:binding])[self invalidate];
        NSData *data=[NSJSONSerialization dataWithJSONObject:profile options:0 error:nil];NSString *json=[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding];
        if(openuu_mesh_configure(_runtime,json.UTF8String)!=0){[self invalidate];@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"私网授权已失效" userInfo:nil];}
        _profile=profile;_binding=binding;_expires=[profile[@"lease_expires_at"] doubleValue];
    }else if([action isEqual:@"connect"]){
        if(_expires<=NSDate.date.timeIntervalSince1970)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"私网授权已到期" userInfo:nil];
        [self disconnect];_target=request[@"target"];_sessionID=NSUUID.UUID.UUIDString;_frames=0;
        _cursorKind=@"arrow";_callbacks=[[HiLinkaRemoteCallback alloc]initWithSession:self];
        if(openuu_connect_smart(_runtime,_target.UTF8String,[request[@"port"] unsignedShortValue],[request[@"access_code"] UTF8String],HiLinkaRemoteControl,HiLinkaRemoteVideo,HiLinkaRemoteStatus,[_callbacks context])!=0){[self disconnect];@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"无法连接远端设备" userInfo:nil];}
    }else if([action isEqual:@"disconnect"]){[self disconnect];}
    else if([action isEqual:@"host"]){if([request[@"enabled"] boolValue])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"iOS 支持主控，系统不提供全机触控注入接口" userInfo:nil];}
    else if([action isEqual:@"close_window"]||[action isEqual:@"start_app"]||[action isEqual:@"input_text"]){
        [self requireSession:request];NSNumber *window=request[@"window_id"];
        if([action isEqual:@"close_window"]){[_closed addObject:window];[_surfaces[window] removeFromSuperview];[_surfaces removeObjectForKey:window];[_windows removeObjectForKey:window];openuu_stop_remote_session(_runtime,window.unsignedIntValue);}
        else if([action isEqual:@"start_app"]){NSString *bundle=request[@"bundle_id"];BOOL known=[bundle isEqual:@"__openuu_full_desktop__"];for(NSDictionary *app in _apps)known|=[app[@"bundle_id"] isEqual:bundle];if(!known)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"无效远端应用" userInfo:nil];[_closed removeAllObjects];openuu_start_remote_session(_runtime,bundle.UTF8String,0);}
        else {NSString *text=request[@"text"];if(text.length<=4096)openuu_send_text_commit(_runtime,window.unsignedIntValue,text.UTF8String);}
    }else if(![action isEqual:@"status"])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"不支持的原生操作" userInfo:nil];
    return @{@"controller_supported":@YES,@"host_supported":@NO,@"host_running":@NO,@"sessions":_sessionID?@[@{@"target":_target,@"session_id":_sessionID,@"name":_target,@"connected":@(_connected),@"status":_status,@"frames_received":@(_frames),@"apps":_apps,@"windows":_windows.allValues}]:@[],@"error":@""};
}
- (NSDictionary *)surface:(NSDictionary *)request parent:(UIView *)parent {
    [self requireSession:request];NSNumber *window=request[@"window_id"];NSString *action=request[@"action"];
    if([action isEqual:@"focus"]){return @{};}
    if([action isEqual:@"pointer"]){HiLinkaRemoteSurface *view=_surfaces[window];if(!view)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"远端画面尚未挂载" userInfo:nil];[view pointerAction:request[@"operation"]];return @{};}
    if([action isEqual:@"detach"]){[_surfaces[window] removeFromSuperview];[_surfaces removeObjectForKey:window];}
    else if([action isEqual:@"attach"]||[action isEqual:@"resize"]){
        double x=[request[@"x"] doubleValue],y=[request[@"y"] doubleValue],w=[request[@"width"] doubleValue],h=[request[@"height"] doubleValue];
        if(!parent||!_windows[window]||!isfinite(x)||!isfinite(y)||!isfinite(w)||!isfinite(h)||x<0||y<0||w<=0||h<=0||x+w>1.000001||y+h>1.000001)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"无效画面区域" userInfo:nil];
        HiLinkaRemoteSurface *view=_surfaces[window];if(!view){view=[HiLinkaRemoteSurface new];view.runtime=_runtime;view.windowID=window.unsignedIntValue;[view cursorKind:_cursorKind];_surfaces[window]=view;[parent addSubview:view];openuu_request_keyframe(_runtime,window.unsignedIntValue);}
        view.frame=CGRectMake(x*parent.bounds.size.width,y*parent.bounds.size.height,w*parent.bounds.size.width,h*parent.bounds.size.height);
    }return @{@"attached":@(_surfaces[window]!=nil)};
}
- (void)status:(NSString *)message {
    if(_destroyed)return;_status=message;
    if([message hasPrefix:@"connected to host:"]){_connected=YES;openuu_send_stream_quality(_runtime,2,1920,30,6000,false,true);openuu_request_app_list(_runtime);openuu_start_remote_session(_runtime,"__openuu_full_desktop__",0x7fffff00);}
    else if([message containsString:@"disconnected"]||[message hasPrefix:@"connect failed:"])[self disconnect];
}
/// 主线程分发应用列表与光标形状，晚挂载的窗口也能取得最新形状。
- (void)control:(NSDictionary *)event {if(_destroyed)return;if([event[@"type"] isEqual:@"list_apps_resp"])_apps=event[@"apps"]?:@[];if([event[@"type"] isEqual:@"cursor"]||[event[@"type"] isEqual:@"cursor_update"]){_cursorKind=event[@"kind"]?:@"arrow";for(HiLinkaRemoteSurface *view in _surfaces.allValues)[view cursorKind:_cursorKind];}}
- (void)video:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags window:(uint32_t)window width:(uint16_t)width height:(uint16_t)height {
    if(!_connected||_destroyed||[_closed containsObject:@(window)]||(!_windows[@(window)]&&_windows.count>=32))return;_frames++;NSNumber *key=@(window);_windows[key]=@{@"window_id":key,@"title":_target,@"width":@(width),@"height":@(height)};[_surfaces[key] video:packet codec:codec flags:flags width:width height:height];
}
- (void)disconnect { [_callbacks deactivate];_callbacks=nil;_connected=NO;_sessionID=nil;_target=@"";_apps=@[];[_keyframeRequests removeAllObjects];[_closed removeAllObjects];for(HiLinkaRemoteSurface *view in _surfaces.allValues){view.runtime=nullptr;[view removeFromSuperview];}[_surfaces removeAllObjects];[_windows removeAllObjects];if(_runtime)openuu_disconnect(_runtime); }
- (BOOL)accepts:(HiLinkaRemoteCallback *)callback { return !_destroyed&&_expires>NSDate.date.timeIntervalSince1970&&callback==_callbacks; }
- (void)callbackStatus:(NSString *)message from:(HiLinkaRemoteCallback *)callback { if([self accepts:callback])[self status:message]; }
- (void)callbackControl:(NSDictionary *)event from:(HiLinkaRemoteCallback *)callback { if([self accepts:callback])[self control:event]; }
- (void)callbackGap:(uint32_t)window from:(HiLinkaRemoteCallback *)callback {
    if(![self accepts:callback])return;
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if(now-[_keyframeRequests[@(window)] doubleValue]<1)return;
    _keyframeRequests[@(window)]=@(now);openuu_request_keyframe(_runtime,window);
}
- (void)callbackVideo:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags window:(uint32_t)window width:(uint16_t)width height:(uint16_t)height from:(HiLinkaRemoteCallback *)callback {
    if([self accepts:callback])[self video:packet codec:codec flags:flags window:window width:width height:height];
}
- (void)dealloc { [self destroy]; }
- (void)invalidate { _expires=0;[self disconnect]; }
- (void)destroy { if(_destroyed)return;_destroyed=YES;if(_timer){dispatch_source_cancel(_timer);_timer=nil;}[self invalidate];if(_runtime){openuu_runtime_destroy(_runtime);_runtime=nullptr;} }
@end
