#import "HiLinkaRemoteSession.h"
#import "HiLinkaRemoteSurface.h"
#import "HiLinkaRemoteCallback.h"
#import "HiLinkaRemoteCredentialVault.h"
#import "HiLinkaRemoteKeyboard.h"
#import "HiLinkaRemoteFiles.h"
#import "HiLinkaRemoteAudio.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

/// 无注入视图的宿主(如 Rune 客户端):取当前前台 key window 的根视图作为全屏覆盖容器。
static UIView *hilinka_overlay_root(void) {
    UIWindow *window=nil;
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes){
        if(scene.activationState!=UISceneActivationStateForegroundActive||![scene isKindOfClass:UIWindowScene.class])continue;
        for(UIWindow *candidate in ((UIWindowScene *)scene).windows)if(candidate.isKeyWindow){window=candidate;break;}
        if(window)break;
    }
    if(!window){
        for(UIWindow *candidate in UIApplication.sharedApplication.windows)if(!candidate.isHidden){window=candidate;break;}
    }
    return window.rootViewController.view?:window;
}

#pragma clang diagnostic pop

/// 字段类型在原生层再次校验，旧设备保存的设置与新增默认值合并。
static NSDictionary *viewerDefaults(void) {return @{@"input_mode":@"touch",@"cursor":@YES,@"show_buttons":@YES,@"quality":@2,@"fps":@30,@"resolution":@1920,@"bitrate":@6000,@"custom_bitrate":@NO,@"audio":@NO,@"view_only":@NO,@"auto_unlock":@YES,@"toolbar_autohide":@NO};}
static NSDictionary *viewerSettings(NSDictionary *previous,NSDictionary *input) {
    NSMutableDictionary *next=[viewerDefaults() mutableCopy];
    for(NSString *key in previous)if(next[key])next[key]=previous[key];
    for(NSString *key in input){
        id value=input[key],base=viewerDefaults()[key];
        BOOL boolean=base&&CFGetTypeID((__bridge CFTypeRef)base)==CFBooleanGetTypeID();
        if(!base||([base isKindOfClass:NSString.class]?![value isKindOfClass:NSString.class]:(![value isKindOfClass:NSNumber.class]||(CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID())!=boolean)))@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"无效的远控设置类型" userInfo:nil];
        next[key]=value;
    }
    if(![@[@"touch",@"pointer"] containsObject:next[@"input_mode"]]||![@[@1,@2,@3,@4,@5] containsObject:next[@"quality"]]||![@[@30,@60] containsObject:next[@"fps"]]||![@[@960,@1280,@1920,@2560] containsObject:next[@"resolution"]]||[next[@"bitrate"] doubleValue]!=[next[@"bitrate"] integerValue]||[next[@"bitrate"] integerValue]<256||[next[@"bitrate"] integerValue]>100000)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"无效显示设置" userInfo:nil];
    return next;
}
static uint32_t namedKey(NSString *key) {
    NSDictionary *codes=@{@"enter":@36,@"tab":@48,@"escape":@53,@"backspace":@51,@"delete":@117,@"left":@123,@"right":@124,@"up":@126,@"down":@125,@"home":@115,@"end":@119,@"page_up":@116,@"page_down":@121,@"a":@0,@"c":@8,@"v":@9,@"x":@7,@"z":@6,@"s":@1};
    NSNumber *code=codes[key];if(!code)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"不支持的远端按键" userInfo:nil];return code.unsignedIntValue;
}
@interface HiLinkaRemoteSession ()
- (void)status:(NSString *)status;
- (void)control:(NSDictionary *)control;
- (void)video:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags window:(uint32_t)window width:(uint16_t)width height:(uint16_t)height;
@end
@implementation HiLinkaRemoteSession {
    OpenUURuntime *_runtime;
    HiLinkaRemoteCredentialVault *_vault;
    NSDictionary *_desktop;
    NSDictionary *_settings;
    NSString *_folder;
    NSString *_peerScope;
    NSString *_pendingUnlock;
    BOOL _promptedForLock;
    NSString *_lastClipboard;
    NSInteger _pasteboardChange;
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
    UIButton *_closeButton;
    HiLinkaRemoteKeyboard *_keyboard;
    HiLinkaRemoteFiles *_files;
    NSString *_fileRequest;
    NSTimeInterval _fileDeadline;
    void *_audio;
    NSMutableArray<NSString *> *_logs;
    UIAlertController *_powerConfirmation;

}
- (instancetype)initWithDirectory:(NSString *)directory name:(NSString *)name {
    if((self=[super init])){
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:@{NSFileProtectionKey:NSFileProtectionCompleteUntilFirstUserAuthentication} error:nil];
        _logs=[NSMutableArray new];_audio=hilinka_ios_audio_create();hilinka_ios_audio_mute(_audio,true);
        _folder=directory;_vault=[HiLinkaRemoteCredentialVault new];_desktop=@{};_settings=@{};
        _keyframeRequests=[NSMutableDictionary new];
        _runtime=openuu_runtime_create_with_dir(name.UTF8String,directory.UTF8String);
        if(!_runtime||openuu_mesh_enable(_runtime)!=0){[self destroy];return nil;}
        openuu_set_client_no_trust(_runtime,true);_windows=[NSMutableDictionary new];_closed=[NSMutableSet new];_surfaces=[NSMutableDictionary new];_apps=@[];_profile=@{};_target=@"";_status=@"";
        _timer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());
        __weak HiLinkaRemoteSession *weak=self;dispatch_source_set_timer(_timer,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),NSEC_PER_SEC,NSEC_PER_MSEC*100);dispatch_source_set_event_handler(_timer,^{HiLinkaRemoteSession *session=weak;if(session){if(session->_expires<=NSDate.date.timeIntervalSince1970)[session invalidate];else [session clipboardTick];}});dispatch_resume(_timer);
    }return self;
}
- (void)requireSession:(NSDictionary *)request {
    if(!_connected||_destroyed||_expires<=NSDate.date.timeIntervalSince1970||![request[@"target"] isEqual:_target]||![request[@"session_id"] isEqual:_sessionID])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"远控会话已失效" userInfo:nil];
}
- (NSDictionary *)action:(NSDictionary *)request {
    if(_logs.count>=200)[_logs removeObjectAtIndex:0];if(![request[@"action"] isEqual:@"status"])[_logs addObject:[NSString stringWithFormat:@"%@ [remote] %@",NSDate.date,request[@"action"]?:@"unknown"]];
    if(_destroyed)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"远控组件已销毁" userInfo:nil];
    if(_expires<=NSDate.date.timeIntervalSince1970)[self invalidate];
    NSString *action=request[@"action"];
    if([action isEqual:@"identity"]){char *raw=openuu_mesh_identity_json(_runtime);NSDictionary *identity=raw?[NSJSONSerialization JSONObjectWithData:[@(raw) dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]:nil;if(raw)openuu_free_string(raw);return identity?:@{};}
    if([action isEqual:@"configure"]){
        NSDictionary *profile=request[@"profile"];NSString *binding=[NSString stringWithFormat:@"%@|%@",profile[@"local_ip"],profile[@"network"]];
        if(_binding&&![_binding isEqual:binding])[self invalidate];
        NSData *data=[NSJSONSerialization dataWithJSONObject:profile options:0 error:nil];NSString *json=[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding];
        if(openuu_mesh_configure(_runtime,json.UTF8String)!=0){[self invalidate];@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"私网授权已失效" userInfo:nil];}
        // allow_control 授权对方控制本机；出站会话只复核配对身份，不能混用权限方向。
        if(_connected){NSString *scope=[self peerScopeForProfile:profile target:_target];if(![scope isEqual:_peerScope])[self disconnect];}
        _profile=profile;_binding=binding;_expires=[profile[@"lease_expires_at"] doubleValue];
    }else if([action isEqual:@"connect"]){
        if(_expires<=NSDate.date.timeIntervalSince1970)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"私网授权已到期" userInfo:nil];
        [self disconnect];_target=request[@"target"];_sessionID=NSUUID.UUID.UUIDString;_frames=0;
        _peerScope=[self peerScopeForProfile:_profile target:_target];
        if(!_peerScope)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"目标设备尚未配对或身份不唯一" userInfo:nil];
        NSDictionary *saved=[NSUserDefaults.standardUserDefaults dictionaryForKey:[@"hilinka.remote.settings." stringByAppendingString:_peerScope]];
        @try{_settings=viewerSettings(saved?:@{},@{});}@catch(NSException *error){_settings=viewerDefaults();}
        _cursorKind=@"arrow";_callbacks=[[HiLinkaRemoteCallback alloc]initWithSession:self];
        openuu_set_audio_callback(_runtime,HiLinkaRemoteAudio,[_callbacks context]);
        if(openuu_connect_smart(_runtime,_target.UTF8String,[request[@"port"] unsignedShortValue],[request[@"access_code"] UTF8String],HiLinkaRemoteControl,HiLinkaRemoteVideo,HiLinkaRemoteStatus,[_callbacks context])!=0){[self disconnect];@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"无法连接远端设备" userInfo:nil];}
    }else if([action isEqual:@"disconnect"]){[self disconnect];}
    else if([action isEqual:@"host"]){if([request[@"enabled"] boolValue])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"iOS 支持主控，系统不提供全机触控注入接口" userInfo:nil];}
    else if([action isEqual:@"close_window"]||[action isEqual:@"start_app"]||[action isEqual:@"input_text"]){
        [self requireSession:request];NSNumber *window=request[@"window_id"];
        if([action isEqual:@"close_window"]){[_vault cancel];_pendingUnlock=nil;if(window.unsignedIntValue==0x7fffff00){[self revokeFiles];[self closeKeyboard];[self sendDesktop:@{@"action":@"end"}];}[_surfaces[window] releasePointer];[_closed addObject:window];[_surfaces[window] removeFromSuperview];[_surfaces removeObjectForKey:window];[_windows removeObjectForKey:window];openuu_stop_remote_session(_runtime,window.unsignedIntValue);}
        else if([action isEqual:@"start_app"]){NSString *bundle=request[@"bundle_id"];BOOL known=[bundle isEqual:@"__openuu_full_desktop__"];for(NSDictionary *app in _apps)known|=[app[@"bundle_id"] isEqual:bundle];if(!known)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"无效远端应用" userInfo:nil];[_closed removeAllObjects];openuu_start_remote_session(_runtime,bundle.UTF8String,0);}
        else {if([_settings[@"view_only"] boolValue])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"仅观看模式不能输入" userInfo:nil];NSString *text=request[@"text"];if([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=16384)openuu_send_text_commit(_runtime,window.unsignedIntValue,text.UTF8String);}
    }else if([action isEqual:@"viewer_settings"]){
        [self requireSession:request];NSDictionary *settings=viewerSettings(_settings,request[@"settings"]?:@{});
        _settings=settings;[NSUserDefaults.standardUserDefaults setObject:settings forKey:[@"hilinka.remote.settings." stringByAppendingString:_peerScope]];
        if([settings[@"view_only"] boolValue]){[self closeKeyboard];[_vault cancel];_pendingUnlock=nil;[_powerConfirmation dismissViewControllerAnimated:YES completion:nil];_powerConfirmation=nil;[self revokeFiles];}
        if(![settings[@"auto_unlock"] boolValue]){[_vault cancel];_pendingUnlock=nil;}
        for(HiLinkaRemoteSurface *view in _surfaces.allValues)[view configure:settings];[self sendQuality];[self sendAudio];
    }else if([action isEqual:@"keyboard"]||[action isEqual:@"input_key"]){
        [self requireSession:request];if([_settings[@"view_only"] boolValue])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"仅观看模式不能输入" userInfo:nil];
        NSNumber *window=request[@"window_id"];if(!_surfaces[window])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"远端画面尚未挂载" userInfo:nil];
        if([action isEqual:@"input_key"]){uint32_t code=namedKey(request[@"key"]);uint32_t modifiers=[request[@"modifiers"] unsignedIntValue];if(modifiers>15)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"无效按键修饰符" userInfo:nil];openuu_send_key_event(_runtime,window.unsignedIntValue,code,true,false,modifiers);openuu_send_key_event(_runtime,window.unsignedIntValue,code,false,false,modifiers);}
        else {
            [self closeKeyboard];if([request[@"enabled"] boolValue]){
                NSString *session=_sessionID;__weak HiLinkaRemoteSession *weak=self;
                _keyboard=[[HiLinkaRemoteKeyboard alloc]initWithRuntime:_runtime window:window.unsignedIntValue valid:^BOOL{HiLinkaRemoteSession *owner=weak;return owner&&owner->_connected&&owner->_expires>NSDate.date.timeIntervalSince1970&&[owner->_sessionID isEqual:session]&&owner->_surfaces[window]&&![owner->_settings[@"view_only"] boolValue];}];
                UIView *root=hilinka_overlay_root();[root addSubview:_keyboard];[_keyboard becomeFirstResponder];
            }
        }
    }else if([action isEqual:@"local_control"]){[self requireSession:request];[self localAction:request];
    }else if([action isEqual:@"system_operation"]){[self requireSession:request];[self systemAction:request];
    }else if([action isEqual:@"logs"]){return @{@"source":@"remote",@"content":[_logs componentsJoinedByString:@"\n"]};
    }else if([action isEqual:@"desktop_control"]){[self requireSession:request];[self desktopAction:request];}
    else if(![action isEqual:@"status"])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"不支持的原生操作" userInfo:nil];
    return @{@"controller_supported":@YES,@"host_supported":@NO,@"host_running":@NO,@"sessions":_sessionID?@[@{@"target":_target,@"session_id":_sessionID,@"name":_target,@"connected":@(_connected),@"error":_desktop[@"capture_error"]?:@"",@"status":_status,@"frames_received":@(_frames),@"keyboard_active":@(_keyboard.isFirstResponder),@"viewer_capabilities":@{@"local_controls":@YES,@"local_operations":@[@"rotate",@"files",@"display",@"bitrate"],@"pip":@NO,@"peripherals":@NO},@"apps":_apps,@"settings":_settings,@"desktop":[self publicDesktop],@"windows":_windows.allValues}]:@[],@"error":@""};
}
/// 只接受唯一地址及完整配对身份，设备移除和身份替换都会撤销出站会话。
- (NSString *)peerScopeForProfile:(NSDictionary *)profile target:(NSString *)target {
    NSString *scope=nil;
    for(NSDictionary *peer in profile[@"peers"]){
        if(![peer[@"ip"] isEqual:target])continue;
        if(scope||![peer[@"device_id"] length]||![peer[@"public_key"] length]||![peer[@"certificate_fingerprint"] length])return nil;
        scope=[NSString stringWithFormat:@"%@|%@|%@|%@",_folder,peer[@"device_id"],peer[@"public_key"],peer[@"certificate_fingerprint"]];
    }
    return scope;
}
- (NSDictionary *)surface:(NSDictionary *)request parent:(UIView *)parent {
    [self requireSession:request];NSNumber *window=request[@"window_id"];NSString *action=request[@"action"];
    if([action isEqual:@"focus"]){if(![request[@"focused"] boolValue])for(HiLinkaRemoteSurface *view in _surfaces.allValues)[view releasePointer];return @{};}
    if([action isEqual:@"pointer"]){HiLinkaRemoteSurface *view=_surfaces[window];if(!view)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"远端画面尚未挂载" userInfo:nil];[view pointerAction:request[@"operation"]];return @{};}
    if([action isEqual:@"detach"]){[self closeKeyboard];[_surfaces[window] removeFromSuperview];[_surfaces removeObjectForKey:window];}
    else if([action isEqual:@"attach"]||[action isEqual:@"resize"]){
        // Rune 使用根视图的相对视频矩形，保留工具条；旧宿主仍使用独立全屏覆盖入口。
        UIView *host=parent;BOOL overlay=parent==nil;BOOL runeLayout=[request[@"rune_layout"] boolValue];
        if(overlay){host=hilinka_overlay_root();if(!host)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"没有可用窗口，请保持 HiLinka 在前台" userInfo:nil];}
        double x=[request[@"x"] doubleValue],y=[request[@"y"] doubleValue],w=[request[@"width"] doubleValue],h=[request[@"height"] doubleValue];
        if(overlay&&!runeLayout){x=0;y=0;w=1;h=1;}
        if(!host||!_windows[window]||!isfinite(x)||!isfinite(y)||!isfinite(w)||!isfinite(h)||x<0||y<0||w<=0||h<=0||x+w>1.000001||y+h>1.000001)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"无效画面区域" userInfo:nil];
        HiLinkaRemoteSurface *view=_surfaces[window];if(!view){view=[HiLinkaRemoteSurface new];view.runtime=_runtime;view.windowID=window.unsignedIntValue;[view cursorKind:_cursorKind];[view configure:_settings];_surfaces[window]=view;[host addSubview:view];openuu_request_keyframe(_runtime,window.unsignedIntValue);}
        view.autoresizingMask=overlay&&!runeLayout?UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight:UIViewAutoresizingNone;
        view.frame=CGRectMake(x*host.bounds.size.width,y*host.bounds.size.height,w*host.bounds.size.width,h*host.bounds.size.height);
        if(overlay&&!runeLayout)[self installCloseButtonInView:host];
    }[self maybeAutoUnlock];return @{@"attached":@(_surfaces[window]!=nil)};
}
/// 全屏覆盖观看没有宿主工具栏,在左上角提供固定的断开入口,并始终保持在画面之上。
- (void)installCloseButtonInView:(UIView *)host {
    if(!_closeButton){
        _closeButton=[UIButton buttonWithType:UIButtonTypeSystem];
        [_closeButton setTitle:@"断开" forState:UIControlStateNormal];
        [_closeButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        _closeButton.titleLabel.font=[UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        _closeButton.backgroundColor=[UIColor colorWithWhite:0 alpha:.55];
        _closeButton.layer.cornerRadius=8;
        CGFloat top=host.safeAreaInsets.top>0?host.safeAreaInsets.top:20;
        _closeButton.frame=CGRectMake(16,top+8,72,36);
        _closeButton.autoresizingMask=UIViewAutoresizingFlexibleRightMargin|UIViewAutoresizingFlexibleBottomMargin;
        [_closeButton addTarget:self action:@selector(closeOverlay) forControlEvents:UIControlEventTouchUpInside];
        [host addSubview:_closeButton];
    }
    [host bringSubviewToFront:_closeButton];
}
- (void)closeOverlay { [self disconnect]; }
- (void)status:(NSString *)message {
    if(_destroyed)return;_status=message;
    if([message hasPrefix:@"connected to host:"]){_connected=YES;[self sendQuality];[self sendAudio];openuu_request_app_list(_runtime);openuu_start_remote_session(_runtime,"__openuu_full_desktop__",0x7fffff00);}
    else if([message containsString:@"disconnected"]||[message hasPrefix:@"connect failed:"])[self disconnect];
}
/// 主线程分发应用列表与光标形状，晚挂载的窗口也能取得最新形状。
- (void)control:(NSDictionary *)event {if(_destroyed)return;
    if([event[@"type"] isEqual:@"fs_response"]||[event[@"type"] isEqual:@"fs_transfer_progress"]){[_files control:event];return;}
    if([event[@"type"] isEqual:@"cursor_position"]){for(HiLinkaRemoteSurface *surface in _surfaces.allValues)[surface remotePointer:CGPointMake([event[@"x"] doubleValue],[event[@"y"] doubleValue])];return;}
    if([event[@"type"] isEqual:@"desktop_state"]){
        NSData *data=[event[@"desktop_json"] dataUsingEncoding:NSUTF8StringEncoding];NSDictionary *next=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;if(![next isKindOfClass:NSDictionary.class])return;
        if([next[@"action"] isEqual:@"clipboard"]){if([_desktop[@"clipboard"] boolValue]&&[_desktop[@"locked"] isEqual:@NO]&&[next[@"text"] lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=65536){_lastClipboard=next[@"text"];UIPasteboard.generalPasteboard.string=_lastClipboard;_pasteboardChange=UIPasteboard.generalPasteboard.changeCount;}return;}
        if(![_desktop[@"challenge"] isEqual:next[@"challenge"]]||![_desktop[@"user"] isEqual:next[@"user"]]||![next[@"locked"] boolValue])[_vault cancel];
        _desktop=next;if([next[@"locked"] isEqual:@NO])_promptedForLock=NO;
        if(_fileRequest&&[next[@"request_id"] isEqual:_fileRequest]){
            _fileRequest=nil;
            if([next[@"ok"] boolValue]&&[next[@"files_enabled"] boolValue]&&![_settings[@"view_only"] boolValue]){[self openFiles];}else [self revokeFiles];
        }
        if([_settings[@"view_only"] boolValue]&&[next[@"files_enabled"] boolValue])[self revokeFiles];
        // 提交成功与系统已解锁分开显示，认证失败后不自动重发密码。
        if([next[@"unlock_state"] isEqual:@"submitted"])_status=@"已提交解锁，正在等待系统确认";
        else if([next[@"unlock_state"] isEqual:@"succeeded"]&&[next[@"locked"] isEqual:@NO])_status=@"远端已解锁";
        else if([next[@"unlock_state"] isEqual:@"failed"])_status=[next[@"message"] length]?next[@"message"]:@"系统未能解锁，请检查密码后重新验证";

        if([next[@"ok"] isEqual:@NO])_status=[next[@"message"] length]?next[@"message"]:@"远端拒绝操作，请刷新状态后重试";
        if(_pendingUnlock&&[next[@"request_id"] isEqual:_pendingUnlock]){_pendingUnlock=nil;[self unlock];}else [self maybeAutoUnlock];return;
    }
if([event[@"type"] isEqual:@"list_apps_resp"])_apps=event[@"apps"]?:@[];if([event[@"type"] isEqual:@"cursor"]||[event[@"type"] isEqual:@"cursor_update"]){_cursorKind=event[@"kind"]?:@"arrow";for(HiLinkaRemoteSurface *view in _surfaces.allValues)[view cursorKind:_cursorKind];}}
- (void)video:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags window:(uint32_t)window width:(uint16_t)width height:(uint16_t)height {
    if(!_connected||_destroyed||[_closed containsObject:@(window)]||(!_windows[@(window)]&&_windows.count>=32))return;_frames++;NSNumber *key=@(window);_windows[key]=@{@"window_id":key,@"title":_target,@"width":@(width),@"height":@(height)};[_surfaces[key] video:packet codec:codec flags:flags width:width height:height];
}
- (void)disconnect { [self closeKeyboard];[self revokeFiles];[_powerConfirmation dismissViewControllerAnimated:NO completion:nil];_powerConfirmation=nil;if(_runtime)openuu_set_audio_callback(_runtime,nullptr,nullptr);hilinka_ios_audio_mute(_audio,true);_promptedForLock=NO;[_vault cancel];_pendingUnlock=nil;_desktop=@{};_lastClipboard=nil;[_closeButton removeFromSuperview];_closeButton=nil;[_callbacks deactivate];_callbacks=nil;_connected=NO;_sessionID=nil;_target=@"";_apps=@[];[_keyframeRequests removeAllObjects];[_closed removeAllObjects];for(HiLinkaRemoteSurface *view in _surfaces.allValues){view.runtime=nullptr;[view removeFromSuperview];}[_surfaces removeAllObjects];[_windows removeAllObjects];if(_runtime)openuu_disconnect(_runtime); }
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
/// 页面只能读取非秘密白名单，不能取得用户、单次挑战或剪贴板正文。
- (NSDictionary *)publicDesktop {
    NSMutableDictionary *result=[NSMutableDictionary new];for(NSString *key in @[@"files_supported",@"files_enabled",@"displays",@"display_supported",@"selected_display",@"system_supported",@"restore_sound",@"restore_sound_supported",@"locked",@"unlock_supported",@"unlock_state",@"clipboard_supported",@"privacy_supported",@"mute_supported",@"lock_supported",@"privacy",@"mute",@"lock_on_exit",@"clipboard",@"message"])if(_desktop[key])result[key]=_desktop[key];
    result[@"credential_saved"]=@([_desktop[@"user"] length]>0&&[_vault saved:[_peerScope stringByAppendingFormat:@"|%@",_desktop[@"user"]]]);return result;
}
/// 画质通过现有协议发往主机，手机保持 H.264 解码。
- (void)sendQuality {openuu_send_stream_quality(_runtime,[_settings[@"quality"] unsignedIntValue],[_settings[@"resolution"] unsignedIntValue],[_settings[@"fps"] unsignedIntValue],[_settings[@"custom_bitrate"] boolValue]?[_settings[@"bitrate"] unsignedIntValue]:[_settings[@"quality"] intValue]==1?10000:6000,false,true);}
/// 原生控制对象不进入网页，也不写日志或状态缓存。
- (BOOL)sendDesktop:(NSDictionary *)value {if(!_connected||_expires<=NSDate.date.timeIntervalSince1970)return NO;NSData *data=[NSJSONSerialization dataWithJSONObject:value options:0 error:nil];NSString *json=[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding];if(!json||openuu_send_desktop_command(_runtime,json.UTF8String)!=0){_connected=NO;[self disconnect];_status=@"桌面指令发送失败，连接已关闭";return NO;}return YES;}
/// iOS 自动读取剪贴板会触发系统隐私权限，因此接收自动、发送仅由按钮明确触发。
- (void)clipboardTick {if(_fileRequest&&NSProcessInfo.processInfo.systemUptime>=_fileDeadline){[self revokeFiles];_status=@"文件授权超时，请重试";}if(UIApplication.sharedApplication.applicationState==UIApplicationStateBackground){[self closeKeyboard];[_vault cancel];_pendingUnlock=nil;}}
/// 网页仅选择操作，系统密码和剪贴板只在原生读取。
- (void)desktopAction:(NSDictionary *)request {
    NSString *operation=request[@"operation"];
    if([_settings[@"view_only"] boolValue]&&![@[@"status",@"forget_credential"] containsObject:operation])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"仅观看模式不能控制桌面" userInfo:nil];
    if([operation isEqual:@"unlock"]){if([_desktop[@"unlock_state"] isEqual:@"submitted"]){_status=@"正在等待远端系统确认";return;}_promptedForLock=YES;[_vault cancel];_pendingUnlock=NSUUID.UUID.UUIDString;[self sendDesktop:@{@"action":@"status",@"request_id":_pendingUnlock}];}
    else if([operation isEqual:@"forget_credential"]){[_vault forget:[_peerScope stringByAppendingFormat:@"|%@",_desktop[@"user"]]];}
    else if([operation isEqual:@"clipboard_push"]){if([_desktop[@"clipboard"] boolValue]&&[_desktop[@"locked"] isEqual:@NO]){NSString *text=UIPasteboard.generalPasteboard.string;if(text&&[text lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=65536)[self sendDesktop:@{@"action":@"clipboard_push",@"text":text}];}}
    else if([@[@"status",@"lock",@"lock_on_exit",@"clipboard",@"clipboard_pull",@"mute",@"privacy",@"restore_sound"] containsObject:operation]){[self sendDesktop:@{@"action":operation,@"enabled":@([request[@"enabled"] boolValue]),@"request_id":NSUUID.UUID.UUIDString}];}
    else @throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"不支持的桌面操作" userInfo:nil];
}
/// 每个锁屏周期自动提示一次，取消和失败后必须由用户主动再次触发。
- (void)maybeAutoUnlock {
    if(![_settings[@"view_only"] boolValue]&&[_settings[@"auto_unlock"] boolValue]&&!_promptedForLock&&!_pendingUnlock&&_connected&&_surfaces.count&&UIApplication.sharedApplication.applicationState==UIApplicationStateActive&&[_desktop[@"locked"] boolValue]&&[_desktop[@"unlock_supported"] boolValue]){
        _promptedForLock=YES;[self desktopAction:@{@"operation":@"unlock"}];
    }
}
/// 单次挑战与当前已验证身份、登录用户、连接实例共同约束生物识别回调。
- (void)unlock {
    if(![_desktop[@"locked"] boolValue]||![_desktop[@"unlock_supported"] boolValue]){_status=@"远端未锁屏，或系统未开放安全密码输入";return;}
    NSString *challenge=_desktop[@"challenge"],*user=_desktop[@"user"],*session=_sessionID;
    if(!challenge.length||!user.length)return;
    __weak HiLinkaRemoteSession *weak=self;
    BOOL (^valid)(void)=^BOOL {HiLinkaRemoteSession *owner=weak;return owner&&owner->_connected&&owner->_expires>NSDate.date.timeIntervalSince1970&&![owner->_settings[@"view_only"] boolValue]&&[owner->_sessionID isEqual:session]&&[owner->_desktop[@"locked"] boolValue]&&[owner->_desktop[@"challenge"] isEqual:challenge]&&[owner->_desktop[@"user"] isEqual:user];};
    UIWindow *window=nil;for(UIScene *scene in UIApplication.sharedApplication.connectedScenes)if(scene.activationState==UISceneActivationStateForegroundActive&&[scene isKindOfClass:UIWindowScene.class])for(UIWindow *candidate in ((UIWindowScene *)scene).windows)if(candidate.isKeyWindow)window=candidate;
    UIViewController *presenter=window.rootViewController;while(presenter.presentedViewController)presenter=presenter.presentedViewController;
    [_vault authenticate:[_peerScope stringByAppendingFormat:@"|%@",user] presenter:presenter valid:valid secret:^(NSData *bytes){HiLinkaRemoteSession *owner=weak;if(!owner||!valid())return;NSString *password=[[NSString alloc]initWithData:bytes encoding:NSUTF8StringEncoding];if(password)[owner sendDesktop:@{@"action":@"unlock",@"challenge":challenge,@"user":user,@"secret":password,@"request_id":NSUUID.UUID.UUIDString}];NSMutableDictionary *next=[owner->_desktop mutableCopy];[next removeObjectForKey:@"challenge"];owner->_desktop=next;} result:^(NSString *message){HiLinkaRemoteSession *owner=weak;if(owner)owner->_status=message;}];
}
- (void)closeKeyboard {[_keyboard close];_keyboard=nil;}
- (void)sendAudio {BOOL enabled=[_settings[@"audio"] boolValue];hilinka_ios_audio_mute(_audio,!enabled);if(_connected)openuu_send_audio_control(_runtime,enabled,false);}
- (void)callbackAudio:(NSData *)packet codec:(uint8_t)codec flags:(uint8_t)flags channels:(uint8_t)channels rate:(uint32_t)rate timestamp:(uint64_t)timestamp from:(HiLinkaRemoteCallback *)callback {
    if([self accepts:callback]&&[_settings[@"audio"] boolValue])hilinka_ios_audio_submit(_audio,codec,flags,channels,rate,timestamp,(const uint8_t *)packet.bytes,packet.length);
}
- (void)revokeFiles {
    BOOL revoke=_files||_fileRequest||[_desktop[@"files_enabled"] boolValue];_fileRequest=nil;HiLinkaRemoteFiles *files=_files;_files=nil;[files close];
    if(revoke)[self sendDesktop:@{@"action":@"file_access",@"enabled":@NO,@"request_id":NSUUID.UUID.UUIDString}];
}
- (void)openFiles {
    [self closeKeyboard];NSString *session=_sessionID;__weak HiLinkaRemoteSession *weak=self;
    _files=[[HiLinkaRemoteFiles alloc]initWithRuntime:_runtime valid:^BOOL{HiLinkaRemoteSession *owner=weak;return owner&&owner->_connected&&owner->_expires>NSDate.date.timeIntervalSince1970&&[owner->_sessionID isEqual:session]&&![owner->_settings[@"view_only"] boolValue];} closed:^{HiLinkaRemoteSession *owner=weak;if(owner&&[owner->_sessionID isEqual:session])[owner revokeFiles];}];
    UINavigationController *nav=[[UINavigationController alloc]initWithRootViewController:_files];nav.modalPresentationStyle=UIModalPresentationFullScreen;
    UIViewController *presenter=hilinka_overlay_root().window.rootViewController;while(presenter.presentedViewController)presenter=presenter.presentedViewController;[presenter presentViewController:nav animated:YES completion:nil];
}
- (void)localAction:(NSDictionary *)request {
    NSString *operation=request[@"operation"],*session=_sessionID;__weak HiLinkaRemoteSession *weak=self;
    UIViewController *presenter=hilinka_overlay_root().window.rootViewController;while(presenter.presentedViewController)presenter=presenter.presentedViewController;
    if([operation isEqual:@"rotate"]){
        if(@available(iOS 16.0,*)){UIWindowScene *scene=(UIWindowScene *)presenter.view.window.windowScene;UIInterfaceOrientationMask mask=UIInterfaceOrientationIsLandscape(scene.interfaceOrientation)?UIInterfaceOrientationMaskPortrait:UIInterfaceOrientationMaskLandscape;[scene requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesIOS alloc]initWithInterfaceOrientations:mask] errorHandler:^(NSError *error){HiLinkaRemoteSession *owner=weak;if(owner&&[owner->_sessionID isEqual:session])owner->_status=@"当前窗口不允许旋转，请使用系统方向控制";}];}
        else _status=@"请使用系统方向控制旋转屏幕";return;
    }
    if([_settings[@"view_only"] boolValue])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"仅观看模式不能控制远端" userInfo:nil];
    if([operation isEqual:@"files"]){
        if(_files)return;
        if(![_desktop[@"files_supported"] boolValue]||_fileRequest)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"文件功能不可用或正在授权" userInfo:nil];
        _fileRequest=NSUUID.UUID.UUIDString;_fileDeadline=NSProcessInfo.processInfo.systemUptime+10;[self sendDesktop:@{@"action":@"file_access",@"enabled":@YES,@"request_id":_fileRequest}];return;
    }
    if([operation isEqual:@"display"]){
        if(![_desktop[@"display_supported"] boolValue])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"远端不支持显示器选择" userInfo:nil];
        UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"选择远端显示器" message:nil preferredStyle:UIAlertControllerStyleAlert];
        for(NSDictionary *display in _desktop[@"displays"]){NSString *identifier=display[@"id"];if(![identifier isKindOfClass:NSString.class])continue;
            [alert addAction:[UIAlertAction actionWithTitle:display[@"name"]?:@"显示器" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){HiLinkaRemoteSession *owner=weak;if(owner&&[owner->_sessionID isEqual:session]&&![owner->_settings[@"view_only"] boolValue])[owner sendDesktop:@{@"action":@"select_display",@"display_id":identifier,@"request_id":NSUUID.UUID.UUIDString}];}]];
        }[alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];[presenter presentViewController:alert animated:YES completion:nil];return;
    }
    if([operation isEqual:@"bitrate"]){
        UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"自定义码率 (256–100000 Kbps)" message:nil preferredStyle:UIAlertControllerStyleAlert];
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field){field.keyboardType=UIKeyboardTypeNumberPad;field.text=[self->_settings[@"bitrate"] stringValue];}];
        [alert addAction:[UIAlertAction actionWithTitle:@"应用" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){HiLinkaRemoteSession *owner=weak;NSInteger rate=alert.textFields.firstObject.text.integerValue;if(owner&&[owner->_sessionID isEqual:session]&&rate>=256&&rate<=100000){NSMutableDictionary *settings=[owner->_settings mutableCopy];settings[@"custom_bitrate"]=@YES;settings[@"bitrate"]=@(rate);owner->_settings=settings;[NSUserDefaults.standardUserDefaults setObject:settings forKey:[@"hilinka.remote.settings." stringByAppendingString:owner->_peerScope]];[owner sendQuality];}}]];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];[presenter presentViewController:alert animated:YES completion:nil];return;
    }
    @throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"当前 iOS 主控不支持此本机操作" userInfo:nil];
}
- (void)systemAction:(NSDictionary *)request {
    NSString *operation=request[@"operation"],*session=_sessionID;
    if([_settings[@"view_only"] boolValue]||![_desktop[@"system_supported"] boolValue]||![@[@"restart",@"shutdown",@"task_manager"] containsObject:operation])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"系统操作不可用" userInfo:nil];
    if([operation isEqual:@"task_manager"]){
        if(![_desktop[@"locked"] isEqual:@NO])@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"请先解锁远端电脑" userInfo:nil];
        if([_desktop[@"user"] hasPrefix:@"S-1-"]){uint32_t window=[request[@"window_id"] unsignedIntValue];openuu_send_key_event(_runtime,window,53,true,false,3);openuu_send_key_event(_runtime,window,53,false,false,3);}else [self sendDesktop:@{@"action":operation}];return;
    }
    if(_powerConfirmation)@throw [NSException exceptionWithName:@"HiLinkaRemote" reason:@"请先完成当前系统操作确认" userInfo:nil];
    __weak HiLinkaRemoteSession *weak=self;
    _powerConfirmation=[UIAlertController alertControllerWithTitle:[operation isEqual:@"restart"]?@"重启远端电脑？":@"关闭远端电脑？" message:@"连接将断开，未保存的工作可能丢失。" preferredStyle:UIAlertControllerStyleAlert];
    [_powerConfirmation addAction:[UIAlertAction actionWithTitle:@"确认" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action){HiLinkaRemoteSession *owner=weak;if(!owner)return;owner->_powerConfirmation=nil;if([owner->_sessionID isEqual:session]&&![owner->_settings[@"view_only"] boolValue])[owner sendDesktop:@{@"action":operation,@"request_id":NSUUID.UUID.UUIDString}];}]];
    [_powerConfirmation addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action){HiLinkaRemoteSession *owner=weak;if(owner)owner->_powerConfirmation=nil;}]];
    UIViewController *presenter=hilinka_overlay_root().window.rootViewController;while(presenter.presentedViewController)presenter=presenter.presentedViewController;[presenter presentViewController:_powerConfirmation animated:YES completion:nil];
}
- (void)dealloc { [self destroy]; }
- (void)invalidate { _expires=0;[self disconnect]; }
- (void)destroy { if(_destroyed)return;_destroyed=YES;if(_timer){dispatch_source_cancel(_timer);_timer=nil;}[self invalidate];if(_runtime){openuu_runtime_destroy(_runtime);_runtime=nullptr;}if(_audio){hilinka_ios_audio_destroy(_audio);_audio=nullptr;} }
@end
