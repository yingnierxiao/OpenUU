use crate::mesh::MeshPeer;
use serde::Deserialize;
use std::{net::Ipv4Addr, time::Instant};

/// 宿主经过明确配对后保存的公开身份，不包含私钥或登录凭据。
#[derive(Clone, Deserialize)]
pub(super) struct MeshPeerRecord {
    pub device_id: String,
    pub public_key: String,
    pub certificate_fingerprint: String,
    pub ip: Ipv4Addr,
    #[serde(default)]
    pub path: String,
    #[serde(default)]
    pub allow_control: bool,
}
impl MeshPeerRecord {
    pub fn grant(&self, expires_at: Instant) -> MeshPeer {
        MeshPeer {
            device_id: self.device_id.clone(),
            public_key: self.public_key.clone(),
            certificate_fingerprint: self.certificate_fingerprint.clone(),
            ip: self.ip,
            expires_at,
        }
    }
}
