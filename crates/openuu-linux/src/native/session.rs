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

/// Linux 仅提供被控组件；GTK 主窗口和公网发现不随 SDK 启动。
pub struct NativeHostSession {
    bridge: Arc<CoreBridge>,
    host: Option<Arc<HostSessionCoordinator>>,
    binding: String,
    lease: u64,
    host_allowed: bool,
    port: u16,
}

impl NativeHostSession {
    pub fn new(directory: &Path, name: &str) -> Result<Self, String> {
        std::fs::create_dir_all(directory).map_err(|error| error.to_string())?;
        Ok(Self {
            bridge: CoreBridge::new_mesh(name, directory)?,
            host: None,
            binding: String::new(),
            lease: 0,
            host_allowed: false,
            port: 0,
        })
    }

    pub fn expire(&mut self) {
        if self.lease <= now() {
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
                    if let Some(host) = &self.host {
                        host.set_enabled(false)?;
                    }
                }
                if let Err(error) = self.bridge.configure_mesh(&profile.to_string()) {
                    self.invalidate();
                    return Err(error);
                }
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
            "status" => {}
            _ => return Err("Linux 当前只提供被控功能".into()),
        }
        Ok(
            json!({"pid":std::process::id(),"application_shell_created":false,
            "host_running": self.host.as_ref().is_some_and(|host| host.is_running()),
            "host_port": self.host.as_ref().map_or(0, |host| host.active_port()),
            "host_environment": detect_host_environment(),"sessions":[],"error":""}),
        )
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
