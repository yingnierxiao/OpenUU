use super::mesh_profile::MeshProfile;
use super::*;
use crate::mesh::{connect_mesh, MeshHost};

/// 在原生桥创建后、任何发现或连接前启用私网模式。
unsafe fn openuu_mesh_enable_inner(rt: *mut OpenUURuntime) -> i32 {
    let Some(rt) = rt.as_ref() else {
        return -1;
    };
    if rt.mesh.enabled() {
        return 0;
    }
    if rt.host_running.load(Ordering::Acquire)
        || rt.active_session.current.lock().unwrap().is_some()
    {
        return -2;
    }
    rt.mesh.enabled.store(true, Ordering::Release);
    let mut id = rt.identity.lock().unwrap();
    id.wan_config.lan_only = true;
    id.wan_config.enable_public_fallback = false;
    id.wan_config.coord_url.clear();
    id.wan_config.relay_url.clear();
    id.require_pin_always = true;
    id.allow_remote_files = false;
    id.allow_remote_terminal = false;
    0
}

/// 仅导出配对需要的公开字段，不能把 identity.json 直接交给界面。
unsafe fn openuu_mesh_identity_json_inner(rt: *mut OpenUURuntime) -> *mut c_char {
    let Some(rt) = rt.as_ref() else {
        return std::ptr::null_mut();
    };
    let id = rt.snapshot_identity();
    let value = serde_json::json!({"device_id":id.device_id,"device_name":id.device_name,"public_key":id.endpoint_id_str(),"certificate_fingerprint":id.cert_fingerprint});
    CString::new(value.to_string())
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

unsafe fn openuu_mesh_configure_inner(rt: *mut OpenUURuntime, json: *const c_char) -> i32 {
    let Some(rt) = rt.as_ref() else {
        return -1;
    };
    if !rt.mesh.enabled() || json.is_null() {
        return -2;
    }
    let parsed = CStr::from_ptr(json)
        .to_str()
        .ok()
        .and_then(|json| serde_json::from_str::<MeshProfile>(json).ok());
    let result = parsed.and_then(|profile| {
        let grants = profile.peers().ok()?;
        let network = profile.network().ok()?;
        let inbound = profile.inbound_peers().ok()?;
        Some((profile, grants, network, inbound))
    });
    let Some((profile, grants, _network, inbound)) = result else {
        rt.mesh.stop();
        rt.host_running.store(false, Ordering::Release);
        rt.active_session.disconnect(None);
        return -3;
    };
    let changed = rt
        .mesh
        .profile
        .lock()
        .unwrap()
        .as_ref()
        .is_some_and(|old| old.local_ip != profile.local_ip || old.network != profile.network);
    if changed || !profile.host_enabled {
        rt.mesh.stop();
        rt.host_running.store(false, Ordering::Release);
    }
    if changed {
        rt.active_session.disconnect(None);
    }
    if let Some(host) = rt.mesh.host.lock().unwrap().as_ref() {
        if host.replace_authorized_peers(inbound).is_err() {
            return -4;
        }
    }
    let client_lease = rt.active_session.mesh.lock().unwrap().clone();
    if let Some(lease) = client_lease.as_ref() {
        let path = profile
            .peers
            .iter()
            .find(|p| p.device_id == lease.peer_device_id())
            .map(|p| p.path.as_str())
            .unwrap_or("unknown");
        lease.set_mesh_path(path);
    }
    if let Some(lease) = client_lease.filter(|lease| lease.is_client()) {
        let peer = grants
            .iter()
            .find(|peer| peer.device_id == lease.peer_device_id());
        if peer.is_none()
            || lease
                .renew_host_authorization(peer.unwrap().clone())
                .is_err()
        {
            rt.active_session.disconnect(None);
        }
    }
    *rt.mesh.profile.lock().unwrap() = Some(profile);
    0
}

pub(super) fn start_host(
    rt: &OpenUURuntime,
    port: u16,
    pin: String,
    on_control: Option<OpenUUControlCallback>,
    on_video: Option<OpenUUVideoCallback>,
    on_status: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> u16 {
    let profile = rt.mesh.profile.lock().unwrap().clone();
    let prepared = profile
        .filter(|p| p.host_enabled)
        .and_then(|p| Some((p.network().ok()?, p.inbound_peers().ok()?, p.local_ip)));
    let Some((network, peers, local_ip)) = prepared else {
        emit_status(
            on_status,
            SendPtr::new(user_ctx),
            "mesh host unavailable: valid private authorization required",
        );
        return 0;
    };
    rt.mesh.stop();
    let host = match rt.tokio_rt.block_on(async {
        MeshHost::bind(
            rt.snapshot_identity(),
            SocketAddr::new(local_ip.into(), port),
            network,
            peers,
            pin,
        )
    }) {
        Ok(host) => Arc::new(host),
        Err(error) => {
            emit_status(
                on_status,
                SendPtr::new(user_ctx),
                &format!("mesh host bind error: {error}"),
            );
            return 0;
        }
    };
    let bound = host.local_addr().map(|addr| addr.port()).unwrap_or(0);
    *rt.mesh.host.lock().unwrap() = Some(host.clone());
    rt.host_running.store(true, Ordering::Release);
    let state = rt.mesh.clone();
    let running = rt.host_running.clone();
    let active = rt.active_session.clone();
    let audio = rt.audio_cb.clone();
    let ctx = SendPtr::new(user_ctx);
    emit_status(
        on_status,
        ctx,
        &format!("host listening on HiLinka mesh port {bound}"),
    );
    rt.tokio_rt.spawn(async move {
        loop {
            let current = state
                .host
                .lock()
                .unwrap()
                .as_ref()
                .is_some_and(|current| Arc::ptr_eq(current, &host));
            if !current || !running.load(Ordering::Acquire) {
                break;
            }
            match host.accept().await {
                Ok(connection) => {
                    if !running.load(Ordering::Acquire) {
                        break;
                    }
                    let (session, channels, lease) = connection.into_parts();
                    if let Some(profile) = state.profile.lock().unwrap().as_ref() {
                        if let Some(peer) = profile
                            .peers
                            .iter()
                            .find(|p| p.device_id == lease.peer_device_id())
                        {
                            lease.set_mesh_path(&peer.path);
                        }
                    }
                    let message =
                        format!("client connected: {} (HiLinka mesh)", session.peer_name());
                    attach_session_callbacks_with_mesh(
                        session,
                        channels,
                        active.clone(),
                        audio.clone(),
                        on_control,
                        on_video,
                        on_status,
                        ctx,
                        &message,
                        "client disconnected",
                        None,
                        Some(lease),
                    );
                }
                Err(error) => tracing::debug!(%error,"mesh incoming session rejected"),
            }
        }
    });
    bound
}

pub(super) unsafe fn connect(
    rt: &OpenUURuntime,
    target: &str,
    port: u16,
    pin: &str,
    on_control: Option<OpenUUControlCallback>,
    on_video: Option<OpenUUVideoCallback>,
    on_status: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    let profile = rt.mesh.profile.lock().unwrap().clone();
    let Some(profile) = profile else {
        return -10;
    };
    let Ok(network) = profile.network() else {
        return -11;
    };
    let Ok(peers) = profile.peers() else {
        return -12;
    };
    let target = target.trim();
    let peer = peers
        .into_iter()
        .find(|peer| peer.device_id == target || peer.ip.to_string() == target);
    let Some(peer) = peer else {
        emit_status(
            on_status,
            SendPtr::new(user_ctx),
            "connect failed: device is not paired for HiLinka remote control",
        );
        return -13;
    };
    let initial_path = profile
        .peers
        .iter()
        .find(|p| p.device_id == peer.device_id)
        .map(|p| p.path.clone())
        .unwrap_or_default();
    let identity = rt.snapshot_identity();
    let pin = pin.to_owned();
    let active = rt.active_session.clone();
    let audio = rt.audio_cb.clone();
    let ctx = SendPtr::new(user_ctx);
    let (attempt, sequence) = rt.begin_connect_attempt();
    let join = rt.tokio_rt.spawn(async move {
        emit_status(on_status, ctx, "connecting through HiLinka mesh...");
        match connect_mesh(&identity, network, &peer, port, &pin).await {
            Ok(connection) => {
                if sequence.load(Ordering::Acquire) != attempt {
                    return;
                }
                let (session, channels, lease) = connection.into_parts();
                lease.set_mesh_path(&initial_path);
                let message = format!("connected to host: {}", session.peer_name());
                attach_session_callbacks_with_mesh(
                    session,
                    channels,
                    active,
                    audio,
                    on_control,
                    on_video,
                    on_status,
                    ctx,
                    &message,
                    "disconnected from host",
                    None,
                    Some(lease),
                );
            }
            Err(error) => {
                if sequence.load(Ordering::Acquire) == attempt {
                    emit_status(on_status, ctx, &format!("connect failed: {error}"));
                }
            }
        }
    });
    rt.register_connect_abort(join.abort_handle());
    0
}

#[no_mangle]
pub unsafe extern "C" fn openuu_mesh_enable(rt: *mut OpenUURuntime) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        openuu_mesh_enable_inner(rt)
    }))
    .unwrap_or(-99)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_mesh_configure(rt: *mut OpenUURuntime, json: *const c_char) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        openuu_mesh_configure_inner(rt, json)
    }))
    .unwrap_or(-99)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_mesh_identity_json(rt: *mut OpenUURuntime) -> *mut c_char {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        openuu_mesh_identity_json_inner(rt)
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_mesh_exports_only_public_identity_and_disables_public_discovery() {
        let directory =
            std::env::temp_dir().join(format!("hilinka-native-ffi-{}", uuid::Uuid::new_v4()));
        let path = CString::new(directory.to_str().unwrap()).unwrap();
        let name = CString::new("native private bridge").unwrap();
        unsafe {
            let runtime = openuu_runtime_create_with_dir(name.as_ptr(), path.as_ptr());
            assert!(!runtime.is_null());
            assert_eq!(openuu_mesh_enable(runtime), 0);
            assert_eq!(openuu_start_discovery(runtime), 0);
            assert!((*runtime).discovery.lock().unwrap().is_none());
            assert!((*runtime).snapshot_identity().wan_config.lan_only);
            let public = openuu_mesh_identity_json(runtime);
            let object: serde_json::Value =
                serde_json::from_str(CStr::from_ptr(public).to_str().unwrap()).unwrap();
            let fields: std::collections::BTreeSet<_> = object
                .as_object()
                .unwrap()
                .keys()
                .map(String::as_str)
                .collect();
            assert_eq!(
                fields,
                std::collections::BTreeSet::from([
                    "device_id",
                    "device_name",
                    "public_key",
                    "certificate_fingerprint"
                ])
            );
            openuu_free_string(public);
            let invalid = CString::new("{}").unwrap();
            assert_ne!(openuu_mesh_configure(runtime, invalid.as_ptr()), 0);
            openuu_runtime_destroy(runtime);
        }
        std::fs::remove_dir_all(directory).unwrap();
    }
}
