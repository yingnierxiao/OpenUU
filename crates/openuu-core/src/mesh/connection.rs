use super::{MeshLease, MeshNetwork, MeshPeer};
use crate::{
    error::Result,
    transport::{IncomingChannels, PeerSession},
};
use std::collections::HashMap;
use std::sync::Arc;
use tokio::sync::watch;

/// 通道可交给平台回调，授权守卫必须一直保留到原生会话结束。
pub struct MeshConnection {
    pub session: Arc<PeerSession>,
    pub channels: IncomingChannels,
    lease: Arc<MeshLease>,
}
impl MeshConnection {
    pub(super) fn client(
        session: Arc<PeerSession>,
        channels: IncomingChannels,
        peer: MeshPeer,
        network: MeshNetwork,
    ) -> Self {
        session.set_mesh_path("unknown");
        let lease = Arc::new(MeshLease::client(session.clone(), peer, network));
        Self {
            session,
            channels,
            lease,
        }
    }
    pub(super) fn host(
        session: Arc<PeerSession>,
        channels: IncomingChannels,
        peer: MeshPeer,
        grants: watch::Receiver<Arc<HashMap<String, MeshPeer>>>,
    ) -> Self {
        session.set_mesh_path("unknown");
        let lease = Arc::new(MeshLease::host(session.clone(), peer, grants));
        Self {
            session,
            channels,
            lease,
        }
    }
    pub fn renew_host_authorization(&self, peer: MeshPeer) -> Result<()> {
        self.lease.renew_host_authorization(peer)
    }
    #[must_use = "原生回调必须持有返回的授权守卫，否则会话会立即关闭"]
    pub fn into_parts(self) -> (Arc<PeerSession>, IncomingChannels, Arc<MeshLease>) {
        (self.session, self.channels, self.lease)
    }
}
