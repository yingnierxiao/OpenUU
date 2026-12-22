use std::{
    net::Ipv4Addr,
    time::{Duration, Instant},
};

use crate::{error::Result, identity::DeviceIdentity};

/// 经宿主控制面绑定的公开身份；不携带账号密码或设备私钥。
#[derive(Clone)]
pub struct MeshPeer {
    pub device_id: String,
    pub public_key: String,
    pub certificate_fingerprint: String,
    pub ip: Ipv4Addr,
    pub expires_at: Instant,
}

impl MeshPeer {
    pub const MAX_LEASE: Duration = Duration::from_secs(300);

    pub fn from_identity(identity: &DeviceIdentity, ip: Ipv4Addr, lease: Duration) -> Result<Self> {
        if lease.is_zero() || lease > Self::MAX_LEASE {
            return Err(super::invalid(
                "mesh remote lease must be within 300 seconds",
            ));
        }
        Ok(Self {
            device_id: identity.device_id.clone(),
            public_key: identity.endpoint_id_str(),
            certificate_fingerprint: identity.cert_fingerprint.clone(),
            ip,
            expires_at: Instant::now() + lease,
        })
    }

    pub(super) fn validate(&self, network: super::MeshNetwork) -> Result<()> {
        let ttl = self.remaining()?;
        if !network.contains(self.ip.into())
            || self.device_id.trim().is_empty()
            || self.public_key.trim().is_empty()
            || self.public_key.len() > 128
            || self.certificate_fingerprint.len() != 64
            || !self
                .certificate_fingerprint
                .bytes()
                .all(|byte| byte.is_ascii_hexdigit())
            || ttl > Self::MAX_LEASE
        {
            return Err(super::invalid("invalid mesh remote peer authorization"));
        }
        Ok(())
    }

    pub(super) fn remaining(&self) -> Result<Duration> {
        self.expires_at
            .checked_duration_since(Instant::now())
            .filter(|ttl| !ttl.is_zero())
            .ok_or_else(|| super::invalid("mesh remote authorization expired"))
    }

    pub(super) fn same_identity(&self, other: &Self) -> bool {
        self.device_id == other.device_id
            && self.public_key == other.public_key
            && self
                .certificate_fingerprint
                .eq_ignore_ascii_case(&other.certificate_fingerprint)
            && self.ip == other.ip
    }
}
