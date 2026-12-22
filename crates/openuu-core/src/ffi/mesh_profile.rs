use super::mesh_peer_record::MeshPeerRecord;
use crate::{
    error::{OpenUUError, Result},
    mesh::{MeshNetwork, MeshPeer},
};
use serde::Deserialize;
use std::{
    collections::HashSet,
    net::Ipv4Addr,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

/// 宿主持续更新的短期配置；文件停止更新后，已有会话也会到期关闭。
#[derive(Clone, Deserialize)]
pub(super) struct MeshProfile {
    pub version: u8,
    pub network: String,
    pub local_ip: Ipv4Addr,
    pub lease_expires_at: u64,
    pub host_enabled: bool,
    pub peers: Vec<MeshPeerRecord>,
}
impl MeshProfile {
    pub fn inbound_peers(&self) -> Result<Vec<MeshPeer>> {
        let peers = self.peers()?;
        Ok(peers
            .into_iter()
            .filter(|peer| {
                self.peers
                    .iter()
                    .any(|record| record.device_id == peer.device_id && record.allow_control)
            })
            .collect())
    }
    pub fn network(&self) -> Result<MeshNetwork> {
        let (ip, prefix) = self
            .network
            .split_once('/')
            .ok_or_else(|| Self::invalid("invalid mesh CIDR"))?;
        let network = MeshNetwork::new(
            ip.parse()
                .map_err(|_| Self::invalid("invalid mesh network address"))?,
            prefix
                .parse()
                .map_err(|_| Self::invalid("invalid mesh network prefix"))?,
        )?;
        if self.version != 1 || !network.contains(self.local_ip.into()) {
            return Err(Self::invalid(
                "invalid mesh profile version or local address",
            ));
        }
        Ok(network)
    }
    pub fn peers(&self) -> Result<Vec<MeshPeer>> {
        let network = self.network()?;
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|_| Self::invalid("invalid system clock"))?
            .as_secs();
        let ttl = self
            .lease_expires_at
            .checked_sub(now)
            .filter(|ttl| *ttl > 0 && *ttl <= 300)
            .ok_or_else(|| Self::invalid("mesh profile expired or lease exceeds 300 seconds"))?;
        if self.peers.len() > 256 {
            return Err(Self::invalid("too many mesh profile peers"));
        }
        let deadline = Instant::now() + Duration::from_secs(ttl);
        let mut ids = HashSet::new();
        self.peers
            .iter()
            .map(|record| {
                if !ids.insert(&record.device_id) {
                    return Err(Self::invalid("duplicate mesh profile peer"));
                }
                let grant = record.grant(deadline);
                grant.validate(network)?;
                Ok(grant)
            })
            .collect()
    }
    fn invalid(message: &str) -> OpenUUError {
        OpenUUError::Protocol(message.to_owned())
    }
}
