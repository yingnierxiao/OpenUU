use std::{collections::HashMap, sync::Arc};

use tokio::{sync::watch, task::JoinHandle};

use crate::error::Result;
use crate::transport::PeerSession;

use super::{MeshNetwork, MeshPeer};

type Grants = Arc<HashMap<String, MeshPeer>>;

/// 会话与其授权监视任务共用生命周期，释放时关闭 QUIC 和媒体任务。
pub struct MeshLease {
    session: Arc<PeerSession>,
    peer_device_id: String,
    lease_task: JoinHandle<()>,
    client_grants: Option<(MeshNetwork, watch::Sender<Grants>)>,
}

impl MeshLease {
    pub(super) fn client(session: Arc<PeerSession>, peer: MeshPeer, network: MeshNetwork) -> Self {
        let peer_device_id = peer.device_id.clone();
        let initial = Arc::new(HashMap::from([(peer.device_id.clone(), peer.clone())]));
        let (updates, receiver) = watch::channel(initial);
        let lease_task = Self::watch_authorization(&session, peer, receiver);
        Self {
            session,
            peer_device_id,
            lease_task,
            client_grants: Some((network, updates)),
        }
    }

    pub(super) fn host(
        session: Arc<PeerSession>,
        peer: MeshPeer,
        grants: watch::Receiver<Grants>,
    ) -> Self {
        let peer_device_id = peer.device_id.clone();
        let lease_task = Self::watch_authorization(&session, peer, grants);
        Self {
            session,
            peer_device_id,
            lease_task,
            client_grants: None,
        }
    }

    pub fn set_mesh_path(&self, path: &str) {
        self.session.set_mesh_path(path);
    }

    pub fn peer_device_id(&self) -> &str {
        &self.peer_device_id
    }

    pub fn is_client(&self) -> bool {
        self.client_grants.is_some()
    }

    /// 宿主心跳确认被控设备仍获授权后续期，保留当前画面与键鼠连接。
    pub fn renew_host_authorization(&self, peer: MeshPeer) -> Result<()> {
        let Some((network, updates)) = &self.client_grants else {
            return Err(super::invalid("host sessions use replace_authorized_peers"));
        };
        peer.validate(*network)?;
        let authorized = updates
            .borrow()
            .get(&peer.device_id)
            .is_some_and(|current| current.same_identity(&peer) && current.remaining().is_ok());
        if !authorized {
            self.session.close();
            return Err(super::invalid(
                "cannot renew a changed or expired host identity",
            ));
        }
        updates.send_replace(Arc::new(HashMap::from([(peer.device_id.clone(), peer)])));
        Ok(())
    }

    fn watch_authorization(
        session: &Arc<PeerSession>,
        peer: MeshPeer,
        mut grants: watch::Receiver<Grants>,
    ) -> JoinHandle<()> {
        let weak = Arc::downgrade(session);
        tokio::spawn(async move {
            loop {
                let current = grants
                    .borrow()
                    .get(&peer.device_id)
                    .filter(|current| current.same_identity(&peer))
                    .filter(|current| current.remaining().is_ok())
                    .cloned();
                let Some(current) = current else {
                    break;
                };
                tokio::select! {
                    _ = tokio::time::sleep_until(current.expires_at.into()) => {},
                    changed = grants.changed() => { if changed.is_err() { break; } },
                }
            }
            if let Some(session) = weak.upgrade() {
                session.close();
            }
        })
    }
}

impl Drop for MeshLease {
    fn drop(&mut self) {
        self.lease_task.abort();
        self.session.close();
    }
}
