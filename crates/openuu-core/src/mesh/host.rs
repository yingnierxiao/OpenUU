use std::{collections::HashMap, net::SocketAddr, sync::Arc};

use tokio::sync::watch;

use crate::{
    error::Result,
    identity::DeviceIdentity,
    transport::{accept_quinn_incoming_handshake, bind_host_endpoint},
    wan::PinRateLimiter,
};

use super::{MeshConnection, MeshNetwork, MeshPeer, HANDSHAKE_TIMEOUT};

/// 仅监听指定私网地址的被控会话入口；不启用 mDNS、Iroh 或其他公网服务。
pub struct MeshHost {
    endpoint: quinn::Endpoint,
    identity: DeviceIdentity,
    network: MeshNetwork,
    access_code: String,
    limiter: PinRateLimiter,
    grants: watch::Sender<Arc<HashMap<String, MeshPeer>>>,
}

impl MeshHost {
    pub fn bind(
        mut identity: DeviceIdentity,
        address: SocketAddr,
        network: MeshNetwork,
        peers: Vec<MeshPeer>,
        access_code: String,
    ) -> Result<Self> {
        if !network.contains(address.ip()) || access_code.len() < 6 || access_code.len() > 128 {
            return Err(super::invalid(
                "mesh host requires an explicit mesh address and access code",
            ));
        }
        let peers = Self::validate_peers(network, peers)?;
        // 不继承独立客户端的公网、免密、文件和终端默认值，也不修改它的持久配置。
        identity.wan_config.lan_only = true;
        identity.wan_config.enable_public_fallback = false;
        identity.wan_config.coord_url.clear();
        identity.wan_config.relay_url.clear();
        identity.require_pin_always = true;
        identity.allow_remote_files = false;
        identity.allow_remote_terminal = false;
        identity.trusted_peers.clear();
        let endpoint = bind_host_endpoint(&identity, address)?;
        let (grants, _) = watch::channel(Arc::new(peers));
        Ok(Self {
            endpoint,
            identity,
            network,
            access_code,
            limiter: PinRateLimiter::default(),
            grants,
        })
    }

    pub fn close(&self) {
        self.grants.send_replace(Arc::new(HashMap::new()));
        self.endpoint.close(0u32.into(), b"mesh host stopped");
    }

    pub fn local_addr(&self) -> Result<SocketAddr> {
        Ok(self.endpoint.local_addr()?)
    }

    /// 心跳更新或撤销时替换授权快照，已建立的会话同步校验新身份和到期时间。
    pub fn replace_authorized_peers(&self, peers: Vec<MeshPeer>) -> Result<()> {
        let peers = Self::validate_peers(self.network, peers)?;
        self.grants.send_replace(Arc::new(peers));
        Ok(())
    }

    pub async fn accept(&self) -> Result<MeshConnection> {
        let incoming = self
            .endpoint
            .accept()
            .await
            .ok_or_else(|| super::invalid("mesh host stopped"))?;
        let remote_ip = incoming.remote_address().ip();
        if !self.network.contains(remote_ip) {
            incoming.refuse();
            return Err(super::invalid("remote address is outside the mesh network"));
        }
        let grants = self.grants.subscribe();
        let (session, channels, hello, authenticated_key) = tokio::time::timeout(
            HANDSHAKE_TIMEOUT,
            accept_quinn_incoming_handshake(
                incoming,
                &self.identity,
                Some(&self.access_code),
                &self.limiter,
            ),
        )
        .await
        .map_err(|_| super::invalid("mesh host handshake timed out"))??;
        let peer = grants.borrow().get(&hello.device_id).cloned();
        let peer = peer.filter(|peer| {
            peer.remaining().is_ok()
                && remote_ip == std::net::IpAddr::V4(peer.ip)
                && authenticated_key.as_deref() == Some(peer.public_key.as_str())
        });
        let Some(peer) = peer else {
            session.close();
            return Err(super::invalid(
                "remote device is not authorized for this mesh session",
            ));
        };
        Ok(MeshConnection::host(session, channels, peer, grants))
    }

    fn validate_peers(
        network: MeshNetwork,
        peers: Vec<MeshPeer>,
    ) -> Result<HashMap<String, MeshPeer>> {
        if peers.len() > 256 {
            return Err(super::invalid("too many mesh remote authorizations"));
        }
        let mut unique = HashMap::with_capacity(peers.len());
        for peer in peers {
            peer.validate(network)?;
            if unique.insert(peer.device_id.clone(), peer).is_some() {
                return Err(super::invalid("duplicate mesh remote device authorization"));
            }
        }
        Ok(unique)
    }
}

impl Drop for MeshHost {
    fn drop(&mut self) {
        self.grants.send_replace(Arc::new(HashMap::new()));
        self.endpoint.close(0u32.into(), b"mesh host stopped");
    }
}
