use std::{
    net::{Ipv4Addr, SocketAddr},
    time::Duration,
};

use bytes::Bytes;

use crate::{
    identity::DeviceIdentity,
    protocol::{pb, VideoCodec, VideoFrame, VIDEO_FLAG_KEYFRAME},
};

use super::{connect_mesh, MeshHost, MeshNetwork, MeshPeer};

fn peer(identity: &DeviceIdentity) -> MeshPeer {
    MeshPeer::from_identity(identity, Ipv4Addr::LOCALHOST, Duration::from_secs(30)).unwrap()
}

fn host(identity: DeviceIdentity, peers: Vec<MeshPeer>) -> MeshHost {
    MeshHost::bind(
        identity,
        "127.0.0.1:0".parse().unwrap(),
        MeshNetwork::loopback(),
        peers,
        "mesh-test-code".into(),
    )
    .unwrap()
}

#[test]
fn rejects_public_wildcard_foreign_network_and_overlong_authorization() {
    let network = MeshNetwork::new("10.0.0.0".parse().unwrap(), 24).unwrap();
    assert!(!network.contains("10.0.1.1".parse().unwrap()));
    assert!(!network.contains("::1".parse().unwrap()));
    assert!(MeshNetwork::new("0.0.0.0".parse().unwrap(), 0).is_err());
    assert!(MeshNetwork::new("8.8.8.0".parse().unwrap(), 24).is_err());
    assert!(MeshNetwork::new("10.0.0.1".parse().unwrap(), 24).is_err());
    for address in ["0.0.0.0:0", "8.8.8.8:0", "10.0.1.1:0"] {
        let identity = DeviceIdentity::ephemeral("host").unwrap();
        assert!(MeshHost::bind(
            identity,
            address.parse().unwrap(),
            network,
            vec![],
            "mesh-test-code".into()
        )
        .is_err());
    }
    let id = DeviceIdentity::ephemeral("client").unwrap();
    assert!(MeshPeer::from_identity(&id, Ipv4Addr::LOCALHOST, Duration::from_secs(301)).is_err());
}

#[tokio::test]
async fn authenticated_quic_carries_input_and_large_video_without_public_services() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let client_id = DeviceIdentity::ephemeral("client").unwrap();
    let target = peer(&host_id);
    let host = host(host_id, vec![peer(&client_id)]);
    let address = host.local_addr().unwrap();
    assert_eq!(address.ip(), Ipv4Addr::LOCALHOST);
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &client_id,
            MeshNetwork::loopback(),
            &target,
            address.port(),
            "mesh-test-code"
        )
    );
    let mut accepted = accepted.unwrap();
    let mut connected = connected.unwrap();
    let input = pb::ControlEnvelope {
        seq: 2,
        payload: Some(pb::control_envelope::Payload::TextCommit(
            pb::TextCommitEvent {
                window_id: 7,
                text: "HiLinka 私网远控".into(),
            },
        )),
    };
    connected.session.send_control(&input).await.unwrap();
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(2), accepted.channels.control_rx.recv())
            .await
            .unwrap()
            .unwrap(),
        input
    );
    let frame = VideoFrame {
        codec: VideoCodec::H264,
        flags: VIDEO_FLAG_KEYFRAME,
        window_id: 7,
        timestamp_us: 12345,
        width: 1920,
        height: 1080,
        payload: Bytes::from(vec![0x5a; 256 * 1024]),
    };
    accepted.session.send_video_frame(&frame).await.unwrap();
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(3), connected.channels.video_rx.recv())
            .await
            .unwrap()
            .unwrap(),
        frame
    );
    // 文件策略由实际服务端执行，不能仅检查配置字段。
    connected
        .session
        .send_control(&pb::ControlEnvelope {
            seq: 3,
            payload: Some(pb::control_envelope::Payload::FsReq(pb::FsRequest {
                req_id: 1,
                op: Some(pb::fs_request::Op::GetRoots(pb::FsGetRootsReq {})),
            })),
        })
        .await
        .unwrap();
    let response =
        tokio::time::timeout(Duration::from_secs(2), connected.channels.control_rx.recv())
            .await
            .unwrap()
            .unwrap();
    let Some(pb::control_envelope::Payload::FsResp(response)) = response.payload else {
        panic!("missing file policy response")
    };
    assert!(!response.ok);
}

#[tokio::test]
async fn rejects_wrong_code_and_unapproved_authenticated_identity() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let target = peer(&host_id);
    let client_id = DeviceIdentity::ephemeral("client").unwrap();
    let host = host(host_id, vec![peer(&client_id)]);
    let port = host.local_addr().unwrap().port();
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &client_id,
            MeshNetwork::loopback(),
            &target,
            port,
            "wrong-code"
        )
    );
    assert!(accepted.is_err());
    assert!(connected.is_err());
    let outsider = DeviceIdentity::ephemeral("not admitted").unwrap();
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &outsider,
            MeshNetwork::loopback(),
            &target,
            port,
            "mesh-test-code"
        )
    );
    assert!(accepted.is_err());
    if let Ok(mut connected) = connected {
        assert!(
            tokio::time::timeout(Duration::from_secs(2), connected.channels.control_rx.recv())
                .await
                .unwrap()
                .is_none()
        );
    }
}

#[tokio::test]
async fn certificate_mismatch_never_establishes_a_session() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let client_id = DeviceIdentity::ephemeral("client").unwrap();
    let mut target = peer(&host_id);
    target.certificate_fingerprint = client_id.cert_fingerprint.clone();
    let host = host(host_id, vec![peer(&client_id)]);
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &client_id,
            MeshNetwork::loopback(),
            &target,
            host.local_addr().unwrap().port(),
            "mesh-test-code"
        )
    );
    assert!(accepted.is_err());
    assert!(connected.is_err());
}

#[tokio::test]
async fn revocation_closes_an_existing_media_session() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let client_id = DeviceIdentity::ephemeral("client").unwrap();
    let target = peer(&host_id);
    let host = host(host_id, vec![peer(&client_id)]);
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &client_id,
            MeshNetwork::loopback(),
            &target,
            host.local_addr().unwrap().port(),
            "mesh-test-code"
        )
    );
    let _accepted = accepted.unwrap();
    let mut connected = connected.unwrap();
    host.replace_authorized_peers(vec![]).unwrap();
    assert!(
        tokio::time::timeout(Duration::from_secs(2), connected.channels.control_rx.recv())
            .await
            .unwrap()
            .is_none()
    );
}

#[tokio::test]
async fn expired_lease_closes_an_existing_session_without_a_control_plane_update() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let client_id = DeviceIdentity::ephemeral("client").unwrap();
    let target = peer(&host_id);
    let grant =
        MeshPeer::from_identity(&client_id, Ipv4Addr::LOCALHOST, Duration::from_secs(1)).unwrap();
    let host = host(host_id, vec![grant]);
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &client_id,
            MeshNetwork::loopback(),
            &target,
            host.local_addr().unwrap().port(),
            "mesh-test-code"
        )
    );
    let _accepted = accepted.unwrap();
    let mut connected = connected.unwrap();
    assert!(
        tokio::time::timeout(Duration::from_secs(3), connected.channels.control_rx.recv())
            .await
            .unwrap()
            .is_none()
    );
}

#[tokio::test]
async fn rejects_duplicate_and_expired_device_grants() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let client_id = DeviceIdentity::ephemeral("client").unwrap();
    let grant = peer(&client_id);
    let duplicate = grant.clone();
    assert!(MeshHost::bind(
        host_id.clone(),
        SocketAddr::from((Ipv4Addr::LOCALHOST, 0)),
        MeshNetwork::loopback(),
        vec![grant, duplicate],
        "mesh-test-code".into()
    )
    .is_err());
    let mut expired = peer(&client_id);
    expired.expires_at = std::time::Instant::now();
    assert!(MeshHost::bind(
        host_id,
        SocketAddr::from((Ipv4Addr::LOCALHOST, 0)),
        MeshNetwork::loopback(),
        vec![expired],
        "mesh-test-code".into()
    )
    .is_err());
}

#[tokio::test]
async fn identity_replacement_revokes_an_existing_session() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let client_id = DeviceIdentity::ephemeral("client").unwrap();
    let target = peer(&host_id);
    let grant = peer(&client_id);
    let host = host(host_id, vec![grant.clone()]);
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &client_id,
            MeshNetwork::loopback(),
            &target,
            host.local_addr().unwrap().port(),
            "mesh-test-code"
        )
    );
    let _accepted = accepted.unwrap();
    let mut connected = connected.unwrap();
    let replacement = DeviceIdentity::ephemeral("new enrollment").unwrap();
    let mut changed = grant;
    changed.public_key = replacement.endpoint_id_str();
    host.replace_authorized_peers(vec![changed]).unwrap();
    assert!(
        tokio::time::timeout(Duration::from_secs(2), connected.channels.control_rx.recv())
            .await
            .unwrap()
            .is_none()
    );
}

#[tokio::test]
async fn renewing_a_grant_keeps_the_session_beyond_the_old_deadline() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let client_id = DeviceIdentity::ephemeral("client").unwrap();
    let target = peer(&host_id);
    let grant =
        MeshPeer::from_identity(&client_id, Ipv4Addr::LOCALHOST, Duration::from_secs(1)).unwrap();
    let old_deadline = grant.expires_at;
    let host = host(host_id, vec![grant]);
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &client_id,
            MeshNetwork::loopback(),
            &target,
            host.local_addr().unwrap().port(),
            "mesh-test-code"
        )
    );
    let mut accepted = accepted.unwrap();
    let connected = connected.unwrap();
    host.replace_authorized_peers(vec![peer(&client_id)])
        .unwrap();
    tokio::time::sleep_until((old_deadline + Duration::from_millis(50)).into()).await;
    let input = pb::ControlEnvelope {
        seq: 2,
        payload: Some(pb::control_envelope::Payload::TextCommit(
            pb::TextCommitEvent {
                window_id: 7,
                text: "授权续期".into(),
            },
        )),
    };
    connected.session.send_control(&input).await.unwrap();
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(2), accepted.channels.control_rx.recv())
            .await
            .unwrap()
            .unwrap(),
        input
    );
}

#[tokio::test]
async fn a_known_device_id_with_a_different_authenticated_key_is_rejected() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let approved_id = DeviceIdentity::ephemeral("approved").unwrap();
    let target = peer(&host_id);
    let host = host(host_id, vec![peer(&approved_id)]);
    let mut other_identity = DeviceIdentity::ephemeral("different device").unwrap();
    other_identity.device_id = approved_id.device_id;
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &other_identity,
            MeshNetwork::loopback(),
            &target,
            host.local_addr().unwrap().port(),
            "mesh-test-code"
        )
    );
    assert!(accepted.is_err());
    if let Ok(mut connected) = connected {
        assert!(
            tokio::time::timeout(Duration::from_secs(2), connected.channels.control_rx.recv())
                .await
                .unwrap()
                .is_none()
        );
    }
}

#[tokio::test]
async fn client_authorization_can_be_renewed_without_reconnecting() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let client_id = DeviceIdentity::ephemeral("client").unwrap();
    let target =
        MeshPeer::from_identity(&host_id, Ipv4Addr::LOCALHOST, Duration::from_secs(1)).unwrap();
    let old_deadline = target.expires_at;
    let replacement = peer(&host_id);
    let host = host(host_id, vec![peer(&client_id)]);
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &client_id,
            MeshNetwork::loopback(),
            &target,
            host.local_addr().unwrap().port(),
            "mesh-test-code"
        )
    );
    let accepted = accepted.unwrap();
    let mut connected = connected.unwrap();
    connected.renew_host_authorization(replacement).unwrap();
    tokio::time::sleep_until((old_deadline + Duration::from_millis(50)).into()).await;
    let input = pb::ControlEnvelope {
        seq: 2,
        payload: Some(pb::control_envelope::Payload::TextCommit(
            pb::TextCommitEvent {
                window_id: 7,
                text: "客户端授权续期".into(),
            },
        )),
    };
    accepted.session.send_control(&input).await.unwrap();
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(2), connected.channels.control_rx.recv())
            .await
            .unwrap()
            .unwrap(),
        input
    );
}

#[tokio::test]
async fn client_authorization_expiry_closes_the_session() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let client_id = DeviceIdentity::ephemeral("client").unwrap();
    let target =
        MeshPeer::from_identity(&host_id, Ipv4Addr::LOCALHOST, Duration::from_secs(1)).unwrap();
    let host = host(host_id, vec![peer(&client_id)]);
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &client_id,
            MeshNetwork::loopback(),
            &target,
            host.local_addr().unwrap().port(),
            "mesh-test-code"
        )
    );
    let mut accepted = accepted.unwrap();
    let _connected = connected.unwrap();
    assert!(
        tokio::time::timeout(Duration::from_secs(3), accepted.channels.control_rx.recv())
            .await
            .unwrap()
            .is_none()
    );
}

#[tokio::test]
async fn native_callbacks_must_retain_the_lease_guard_after_taking_channels() {
    let host_id = DeviceIdentity::ephemeral("host").unwrap();
    let client_id = DeviceIdentity::ephemeral("client").unwrap();
    let target = peer(&host_id);
    let host = host(host_id, vec![peer(&client_id)]);
    let (accepted, connected) = tokio::join!(
        host.accept(),
        connect_mesh(
            &client_id,
            MeshNetwork::loopback(),
            &target,
            host.local_addr().unwrap().port(),
            "mesh-test-code"
        )
    );
    let accepted = accepted.unwrap();
    let (session, _channels, guard) = accepted.into_parts();
    let mut connected = connected.unwrap();
    let input = pb::ControlEnvelope {
        seq: 2,
        payload: Some(pb::control_envelope::Payload::TextCommit(
            pb::TextCommitEvent {
                window_id: 7,
                text: "原生回调生命周期".into(),
            },
        )),
    };
    session.send_control(&input).await.unwrap();
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(2), connected.channels.control_rx.recv())
            .await
            .unwrap()
            .unwrap(),
        input
    );
    drop(guard);
    assert!(
        tokio::time::timeout(Duration::from_secs(2), connected.channels.control_rx.recv())
            .await
            .unwrap()
            .is_none()
    );
}
