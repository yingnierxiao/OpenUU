//! 嵌入式 Linux 被控的受限桌面协议；文件传输复用核心实现，不开放终端或任意命令。
use crate::bridge::CoreBridge;
use serde_json::{json, Value};
use std::{path::PathBuf, process::{Command, Stdio}, sync::Arc, time::{Duration, Instant}};

pub struct HostDesktopControl {
    bridge: Arc<CoreBridge>,
    root: Option<PathBuf>,
    active: bool,
    files: bool,
    clipboard: bool,
    lock_on_exit: bool,
    session: Option<String>,
    last_state: String,
    x11:Option<Arc<super::x11_backend::X11HostBackend>>,
    mute_supported:bool,
    muted:bool,
    mute:Option<crate::media::audio_streamer::SinkMuteGuard>,
}
impl HostDesktopControl {
    pub fn new(bridge: Arc<CoreBridge>,x11:Option<Arc<super::x11_backend::X11HostBackend>>) -> Self {
        let root = if bridge.hilinka_mode(){file_root().ok()}else{None};
        if let Some(root) = &root { let _ = bridge.set_hilinka_files(false, root); }
        let mute_supported=bridge.hilinka_mode()&&crate::media::audio_streamer::SinkMuteGuard::supported();
        Self { bridge, root, x11, mute_supported,muted:false,mute:None, active:false, files:false, clipboard:false, lock_on_exit:false,
            session:std::env::var("XDG_SESSION_ID").ok().filter(|s| !s.is_empty() && s.len()<=64 && s.bytes().all(|b| b.is_ascii_alphanumeric() || b==b'-' || b==b'_')), last_state:String::new() }
    }
    pub fn begin(&mut self) { if !self.bridge.hilinka_mode(){return;} self.finish(); self.active=true; self.publish("",true,""); }
    pub fn finish(&mut self) {
        let lock=self.active&&self.lock_on_exit;
        self.mute.take();self.muted=false;if let Some(x11)=&self.x11{let _=x11.select_display("all");}
        self.active=false; self.clipboard=false; self.files=false; self.lock_on_exit=false; self.last_state.clear();
        if let Some(root)=&self.root { let _=self.bridge.set_hilinka_files(false,root); }
        if lock { let _=self.lock(); }
    }
    pub fn tick(&mut self) {
        if !self.active { return; }
        if self.files && self.locked()!=Some(false) {
            if let Some(root)=&self.root { let _=self.bridge.set_hilinka_files(false,root); }
            self.files=false;
        }
        self.publish("",true,"");
    }
    pub fn receive(&mut self, json:&str) {
        if !self.active || json.len()>70000 { return; }
        let Ok(input)=serde_json::from_str::<Value>(json) else { return; };
        let request=input["request_id"].as_str().filter(|s|s.len()<=128).unwrap_or("");
        let action=input["action"].as_str().unwrap_or("");
        let enabled=input["enabled"]==true;
        let result:Result<(),String>=(|| {
            match action {
                "status"=>{},
                "file_access"=>{
                    if enabled && self.locked()!=Some(false) { return Err("请先解锁远端 Linux 桌面".into()); }
                    let root=self.root.as_ref().ok_or("文件共享目录不可用")?;
                    self.bridge.set_hilinka_files(enabled,root)?; self.files=enabled;
                },
                "select_display"=>self.x11.as_ref().ok_or("当前桌面不支持显示器切换")?.select_display(input["display_id"].as_str().ok_or("缺少显示器")?)?,
                "mute"=>{
                    if !self.mute_supported{return Err("音频输出不支持静音控制".into())}
                    let mute=self.mute.get_or_insert_with(||crate::media::audio_streamer::SinkMuteGuard::new(false));
                    if !mute.set(enabled){return Err("系统拒绝静音设置".into())} self.muted=enabled;
                },
                "lock"=>self.lock()?,
                "lock_on_exit"=>{ if self.session.is_none(){return Err("当前桌面不支持会话锁定".into())} self.lock_on_exit=enabled; },
                "clipboard"=>{if !clipboard_supported(){return Err("请安装当前桌面对应的剪贴板组件".into())} self.clipboard=enabled;},
                "clipboard_push"=>{
                    if !self.clipboard || self.locked()!=Some(false){return Err("请启用剪贴板并解锁桌面".into())}
                    let text=input["text"].as_str().filter(|s|s.len()<=65536).ok_or("剪贴板文字无效")?;
                    write_clipboard(text)?;
                },
                "clipboard_pull"=>{
                    if !self.clipboard || self.locked()!=Some(false){return Err("请启用剪贴板并解锁桌面".into())}
                    let text=read_clipboard()?;
                    self.bridge.send_desktop_state(&json!({"action":"clipboard","text":text}))?;
                },
                "restart"|"shutdown"|"task_manager"=>{ let (path,args)=system_plan(action)?; run(&path,&args)?; },
                "end"=>{self.finish();return Ok(())},
                _=>return Err("当前 Linux 桌面不支持该操作".into()),
            }
            Ok(())
        })();
        if self.active { match result { Ok(())=>self.publish(request,true,""),Err(message)=>self.publish(request,false,&message) } }
    }
    fn lock(&self)->Result<(),String> { let session=self.session.as_ref().ok_or("没有可锁定的图形会话")?;run("/usr/bin/loginctl",&["lock-session".into(),session.clone()]) }
    fn locked(&self)->Option<bool> {
        let session=self.session.as_ref()?;
        let output=output("/usr/bin/loginctl",&["show-session",session,"--property=LockedHint","--value"]).ok()?;
        match output.trim(){"yes"=>Some(true),"no"=>Some(false),_=>None}
    }
    fn publish(&mut self,request:&str,ok:bool,message:&str) {
        let mut state=json!({"unlock_supported":false,"unlock_state":"idle","privacy_supported":false,"mute_supported":self.mute_supported,"mute":self.muted,
            "restore_sound_supported":false,"restore_sound":true,"lock_supported":self.session.is_some(),"lock_on_exit":self.lock_on_exit,
            "clipboard_supported":clipboard_supported(),"clipboard":self.clipboard,"files_supported":self.root.is_some(),"files_enabled":self.files,
            "display_supported":self.x11.is_some(),"displays":self.x11.as_ref().and_then(|x|x.displays().ok()).unwrap_or_default(),"selected_display":self.x11.as_ref().map(|x|x.selected_display()).unwrap_or_default(),"system_supported":std::path::Path::new("/usr/bin/systemctl").exists(),"message":message,"capture_error":""});
        if let Some(locked)=self.locked(){state["locked"]=json!(locked)}
        if !request.is_empty(){state["request_id"]=json!(request);state["ok"]=json!(ok)}
        let encoded=state.to_string();
        if !request.is_empty()||encoded!=self.last_state{let _=self.bridge.send_desktop_state(&state);self.last_state=encoded;}
    }
}
fn file_root()->Result<PathBuf,String> {
    use std::os::unix::fs::PermissionsExt;
    let root=dirs::home_dir().ok_or("缺少用户目录")?.join("HiLinka Shared");
    std::fs::create_dir_all(&root).map_err(|e|e.to_string())?;
    let metadata=std::fs::symlink_metadata(&root).map_err(|e|e.to_string())?;
    if !metadata.is_dir()||metadata.file_type().is_symlink(){return Err("共享目录不能是符号链接".into())}
    std::fs::set_permissions(&root,std::fs::Permissions::from_mode(0o700)).map_err(|e|e.to_string())?;
    root.canonicalize().map_err(|e|e.to_string())
}
/// 固定计划可独立测试；不会接受远端提交的程序、路径或参数。
fn system_plan(action:&str)->Result<(String,Vec<String>),String> {
    match action {
        "restart"=>Ok(("/usr/bin/systemctl".into(),vec!["reboot".into(),"--no-block".into()])),
        "shutdown"=>Ok(("/usr/bin/systemctl".into(),vec!["poweroff".into(),"--no-block".into()])),
        "task_manager"=>Ok(("/usr/bin/gnome-system-monitor".into(),vec![])),
        _=>Err("不支持的系统操作".into()),
    }
}
fn run(path:&str,args:&[String])->Result<(),String> {
    let mut child=Command::new(path).args(args).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn().map_err(|_|"系统操作启动失败")?;
    let deadline=Instant::now()+Duration::from_secs(3);
    loop { if let Some(status)=child.try_wait().map_err(|_|"无法读取系统操作结果")? {return if status.success(){Ok(())}else{Err("系统拒绝操作，请检查登录会话与权限".into())}} if Instant::now()>=deadline{let _=child.kill();let _=child.wait();return Err("系统操作确认超时".into())}std::thread::sleep(Duration::from_millis(20)); }
}
fn clipboard_supported()->bool { std::path::Path::new(if std::env::var_os("WAYLAND_DISPLAY").is_some(){"/usr/bin/wl-copy"}else{"/usr/bin/xclip"}).exists() }
fn output(path:&str,args:&[&str])->Result<String,String> {
    // 输出有界且来自固定系统程序；超时杀掉子进程并回收，避免阻塞桌面事件线程。
    use std::io::Read;
    let mut child=Command::new(path).args(args).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().map_err(|_|"系统组件不可用")?;
    let stdout=child.stdout.take().ok_or("无法读取系统组件")?;
    let reader=std::thread::spawn(move||{let mut bytes=Vec::new();let result=stdout.take(65537).read_to_end(&mut bytes);(result,bytes)});
    let deadline=Instant::now()+Duration::from_secs(2);
    let success=loop{match child.try_wait(){Ok(Some(status))=>break status.success(),Err(_)=>break false,_=>{}}if Instant::now()>=deadline{let _=child.kill();let _=child.wait();break false}std::thread::sleep(Duration::from_millis(20));};
    let (result,bytes)=reader.join().map_err(|_|"系统组件读取失败")?;
    if !success||result.is_err()||bytes.len()>65536{return Err("系统组件请求失败或超时".into())}
    String::from_utf8(bytes).map_err(|_|"系统组件输出编码错误".into())
}
fn read_clipboard()->Result<String,String>{if std::env::var_os("WAYLAND_DISPLAY").is_some(){output("/usr/bin/wl-paste",&["--no-newline"])}else{output("/usr/bin/xclip",&["-selection","clipboard","-o"])}}
fn write_clipboard(text:&str)->Result<(),String>{
    use std::io::Write;
    let wayland=std::env::var_os("WAYLAND_DISPLAY").is_some();
    let mut child=Command::new(if wayland{"/usr/bin/wl-copy"}else{"/usr/bin/xclip"}).args(if wayland{vec![]}else{vec!["-selection","clipboard"]}).stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::null()).spawn().map_err(|_|"剪贴板组件不可用")?;
    let mut stdin=child.stdin.take().ok_or("剪贴板组件不可写")?;let bytes=text.as_bytes().to_vec();
    let writer=std::thread::spawn(move||stdin.write_all(&bytes));
    let deadline=Instant::now()+Duration::from_secs(2);
    let success=loop{match child.try_wait(){Ok(Some(status))=>break status.success(),Err(_)=>break false,_=>{}}if Instant::now()>=deadline{let _=child.kill();let _=child.wait();break false}std::thread::sleep(Duration::from_millis(20));};
    if writer.join().map_err(|_|"剪贴板写入失败")?.is_ok()&&success{Ok(())}else{Err("剪贴板写入被拒绝或超时".into())}
}
#[cfg(test)] mod tests {
    use super::*;
    #[test]fn power_plans_are_fixed_without_execution(){assert_eq!(system_plan("restart").unwrap().1,["reboot","--no-block"]);assert_eq!(system_plan("shutdown").unwrap().1,["poweroff","--no-block"]);for action in ["reboot","restart;id","exec","Restart",""]{assert!(system_plan(action).is_err())}}
}
