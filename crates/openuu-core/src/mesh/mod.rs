//! 复用宿主私网的远控会话，不创建 TUN，也不启动公网发现和中继。
//!
//! 宿主须先将自身控制面中的设备身份绑定到 OpenUU 公钥与证书，
//! 再下发短期授权。能够访问私网地址本身不构成远控授权。

mod connection;
mod host;
mod lease;
mod network;
mod peer;

pub use connection::MeshConnection;
pub use host::MeshHost;
pub use lease::MeshLease;
pub use network::MeshNetwork;
pub use peer::MeshPeer;

use std::{net::SocketAddr, time::Duration};

use crate::{
    error::{OpenUUError, Result},
    identity::DeviceIdentity,
    transport::connect_to_host_pinned,
};

const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(5);

/// 只连接控制面明确授权的私网设备，同时验证证书、设备编号和认证公钥。
pub async fn connect_mesh(
    identity: &DeviceIdentity,
    network: MeshNetwork,
    peer: &MeshPeer,
    port: u16,
    access_code: &str,
) -> Result<MeshConnection> {
    peer.validate(network)?;
    if port == 0 || access_code.len() < 6 || access_code.len() > 128 {
        return Err(invalid("invalid mesh remote port or access code"));
    }
    let timeout = peer.remaining()?.min(HANDSHAKE_TIMEOUT);
    let (session, channels, ack, _, authenticated_key) = tokio::time::timeout(
        timeout,
        connect_to_host_pinned(
            identity,
            SocketAddr::new(peer.ip.into(), port),
            access_code,
            Some(peer.certificate_fingerprint.to_ascii_lowercase()),
        ),
    )
    .await
    .map_err(|_| invalid("mesh remote handshake timed out"))??;
    if ack.device_id != peer.device_id
        || authenticated_key.as_deref() != Some(peer.public_key.as_str())
        || peer.remaining().is_err()
    {
        session.close();
        return Err(invalid(
            "mesh remote host identity or authorization changed",
        ));
    }
    Ok(MeshConnection::client(
        session,
        channels,
        peer.clone(),
        network,
    ))
}

fn invalid(message: &str) -> OpenUUError {
    OpenUUError::Protocol(message.to_owned())
}

#[cfg(test)]
mod tests;
