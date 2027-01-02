use super::viewer::NativeViewer;
use crate::bridge::CoreBridge;
use crate::host::{
    host_control::HostUiController, manager::HostSessionCoordinator,
    platform::detect_host_environment,
};
use crate::models::LinuxPrefs;
use serde_json::{json, Value};
use std::{
    path::Path,
    sync::Arc,
    time::{SystemTime, UNIX_EPOCH},
};

/// Linux 主控和被控共用私网授权，不创建独立业务窗口或公网发现服务。
pub struct NativeHostSession {
    bridge: Arc<CoreBridge>,
    host: Option<Arc<HostSessionCoordinator>>,
    binding: String,
    lease: u64,
    host_allowed: bool,
    port: u16,
    directory: std::path::PathBuf,
    device_name: String,
    profile: Value,
    viewers: std::collections::BTreeMap<String, NativeViewer>,
}

impl NativeHostSession {
    pub fn new(directory: &Path, name: &str) -> Result<Self, String> {
        std::fs::create_dir_all(directory).map_err(|error| error.to_string())?;
        crate::logging::init(directory);
        Ok(Self {
            bridge: CoreBridge::new_mesh(name, directory)?,
            host: None,
            binding: String::new(),
            lease: 0,
            host_allowed: false,
            port: 0,
            directory: directory.to_owned(),
            device_name: name.to_owned(),
            profile: json!({}),
            viewers: Default::default(),
        })
    }

    pub fn expire(&mut self) {
        if self.lease <= now() {
            self.viewers.clear();
            self.host_allowed = false;
            if let Some(host) = &self.host {
                let _ = host.set_enabled(false);
            }
        }
    }

    fn invalidate(&mut self) {
        self.lease = 0;
        self.expire();
        let _ = self.bridge.configure_mesh("{}");
    }

    pub fn action(&mut self, request: Value) -> Result<Value, String> {
        self.expire();
        match request["action"].as_str().unwrap_or("") {
            "identity" => return self.bridge.mesh_identity(),
            "configure" => {
                let profile = &request["profile"];
                let binding = format!(
                    "{}|{}",
                    profile["network"].as_str().unwrap_or(""),
                    profile["local_ip"].as_str().unwrap_or("")
                );
                let lease = profile["lease_expires_at"].as_u64().unwrap_or(0);
                if lease <= now() {
                    self.invalidate();
                    return Err("私网授权已失效".into());
                }
                if binding != self.binding {
                    self.viewers.clear();
                    if let Some(host) = &self.host {
                        host.set_enabled(false)?;
                    }
                }
                if let Err(error) = self.bridge.configure_mesh(&profile.to_string()) {
                    self.invalidate();
                    return Err(error);
                }
                for viewer in self.viewers.values() {
                    if let Err(error) = viewer.bridge.configure_mesh(&profile.to_string()) {
                        self.invalidate();
                        return Err(error);
                    }
                }
                self.profile = profile.clone();
                self.binding = binding;
                self.lease = lease;
                self.host_allowed = profile["host_enabled"] == true;
                if !self.host_allowed {
                    if let Some(host) = &self.host {
                        host.set_enabled(false)?;
                    }
                }
            }
            "host" => {
                if request["enabled"] != true {
                    if let Some(host) = &self.host {
                        host.set_enabled(false)?;
                    }
                } else {
                    if !self.host_allowed || self.lease <= now() {
                        return Err("请先取得有效被控授权".into());
                    }
                    let env = detect_host_environment();
                    if !env.has_screen_capture || !env.has_input_injection {
                        return Err("请先登录 Linux 图形桌面并授予采集与输入权限".into());
                    }
                    let port = request["port"]
                        .as_u64()
                        .and_then(|p| u16::try_from(p).ok())
                        .ok_or("无效监听端口")?;
                    let code = request["access_code"].as_str().ok_or("缺少会话授权")?;
                    if !(6..=128).contains(&code.len()) {
                        return Err("无效会话授权".into());
                    }
                    if self.host.is_some() && port != self.port {
                        return Err("监听端口变更需要重建组件".into());
                    }
                    if self.host.is_none() {
                        let prefs = LinuxPrefs {
                            host_enabled: false,
                            host_port: port,
                            host_pin: code.to_owned(),
                            ..Default::default()
                        };
                        self.host = Some(HostSessionCoordinator::start_new(
                            self.bridge.clone(),
                            &prefs,
                        ));
                        self.port = port;
                    }
                    let host = self.host.as_ref().unwrap();
                    host.set_access_code(code)?;
                    host.set_enabled(true)?;
                }
            }
            "connect" => {
                if self.lease <= now() {
                    return Err("请先取得有效私网授权".into());
                }
                let target = request["target"].as_str().ok_or("缺少目标设备")?.to_owned();
                self.viewers.remove(&target);
                let viewer = NativeViewer::connect(
                    &self.directory,
                    &self.device_name,
                    &self.profile,
                    &request,
                )?;
                self.viewers.insert(target, viewer);
            }
            "disconnect" => {
                self.viewers.clear();
            }
            "close_window" | "start_app" | "input_text" => {
                let viewer = self.selected_viewer(&request)?;
                let id = request["window_id"]
                    .as_u64()
                    .and_then(|n| u32::try_from(n).ok())
                    .ok_or("无效窗口编号")?;
                match request["action"].as_str().unwrap_or("") {
                    "close_window" => viewer.close_window(id),
                    "start_app" => viewer
                        .start_app(request["bundle_id"].as_str().ok_or("请选择远端应用")?, id)?,
                    _ => {
                        viewer.decoder(id)?;
                        let text = request["text"]
                            .as_str()
                            .filter(|text| text.len() <= 4096)
                            .ok_or("无效输入文字")?;
                        if viewer.bridge.send_text_commit(id, text) != 0 {
                            return Err("文字输入失败".into());
                        }
                    }
                }
            }
            "frame_input" => {
                let viewer = self.selected_viewer(&request)?;
                let id = request["window_id"]
                    .as_u64()
                    .and_then(|n| u32::try_from(n).ok())
                    .ok_or("无效窗口编号")?;
                viewer.decoder(id)?;
                viewer
                    .frame_input
                    .lock()
                    .map_err(|_| "输入状态已损坏")?
                    .apply(&viewer.bridge, id, &request["input"])?;
            }
            "logs" => {
                let path=self.directory.join("logs/openuu.log");
                let content=std::fs::File::open(path).and_then(|mut file| {
                    use std::io::{Read, Seek, SeekFrom};
                    let len=file.metadata()?.len();file.seek(SeekFrom::Start(len.saturating_sub(128*1024)))?;
                    let mut bytes=Vec::new();file.take(128*1024).read_to_end(&mut bytes)?;Ok(String::from_utf8_lossy(&bytes).into_owned())
                }).map_err(|_|"远控日志尚未生成或不可读")?;
                return Ok(json!({"source":"remote","content":content}));
            }
            "status" => {}
            _ => return Err("不支持的原生远控操作".into()),
        }
        Ok(
            json!({"pid":std::process::id(),"application_shell_created":false,
            "host_running": self.host.as_ref().is_some_and(|host| host.is_running()),
            "host_port": self.host.as_ref().map_or(0, |host| host.active_port()),
            "host_environment": detect_host_environment(),"sessions":self.viewers.values().map(NativeViewer::snapshot).collect::<Vec<_>>(),"controller_supported":true,"host_supported":true,"error":""}),
        )
    }

    pub(super) fn selected_viewer(&self, input: &Value) -> Result<&NativeViewer, String> {
        if self.lease <= now() {
            return Err("远控授权已到期".into());
        }
        let viewer = self
            .viewers
            .get(input["target"].as_str().ok_or("缺少会话目标")?)
            .ok_or("远控会话已结束")?;
        if input["session_id"].as_str() != Some(viewer.session_id.as_str()) {
            return Err("远控会话已失效".into());
        }
        Ok(viewer)
    }

    #[cfg(feature = "native-sdk")]
    pub unsafe fn surface(
        &mut self,
        parent: *mut std::ffi::c_void,
        input: Value,
    ) -> Result<Value, String> {
        self.expire();
        let viewer = self.selected_viewer(&input)?;
        super::surface::action(viewer, parent, &input)
    }
}

impl Drop for NativeHostSession {
    fn drop(&mut self) {
        if let Some(host) = &self.host {
            host.shutdown();
        }
    }
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

#[cfg(test)]
mod tests;

#[cfg(test)]
mod cross_machine;
