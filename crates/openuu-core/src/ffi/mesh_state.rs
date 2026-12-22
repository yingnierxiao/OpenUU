use super::mesh_profile::MeshProfile;
use crate::mesh::MeshHost;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, Mutex,
};

/// 每个原生桥独立持有私网监听与配置，和独立 OpenUU 的公网模式隔离。
#[derive(Default)]
pub(super) struct MeshState {
    pub enabled: AtomicBool,
    pub profile: Mutex<Option<MeshProfile>>,
    pub host: Mutex<Option<Arc<MeshHost>>>,
}
impl MeshState {
    pub fn enabled(&self) -> bool {
        self.enabled.load(Ordering::Acquire)
    }
    pub fn stop(&self) {
        if let Some(host) = self.host.lock().unwrap().take() {
            host.close();
        }
    }
}
