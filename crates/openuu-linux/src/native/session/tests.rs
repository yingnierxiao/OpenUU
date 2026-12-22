use super::*;
use crate::{
    bridge::BridgeEvent,
    media::video_decoder::VideoStreamDecoder,
    models::{FULL_DESKTOP_BUNDLE_ID, FULL_DESKTOP_WINDOW_ID},
};
use std::{
    thread,
    time::{Duration, Instant},
};

fn profile(ip: &str, host_enabled: bool, peers: Vec<Value>) -> Value {
    json!({"version":1,"network":"10.126.126.0/24","local_ip":ip,
        "lease_expires_at":now()+120,"host_enabled":host_enabled,"peers":peers})
}
fn peer(identity: &Value, ip: &str) -> Value {
    json!({"device_id":identity["device_id"],"public_key":identity["public_key"],
        "certificate_fingerprint":identity["certificate_fingerprint"],"ip":ip,"allow_control":true,"path":"direct"})
}

#[test]
fn private_identity_persists_and_invalid_configuration_revokes_host_permission() {
    let root = std::env::temp_dir().join(format!("hilinka-native-{}", uuid::Uuid::new_v4()));
    let identity;
    {
        let mut host = NativeHostSession::new(&root, "Linux test").unwrap();
        identity = host.action(json!({"action":"identity"})).unwrap();
        assert_eq!(identity.as_object().unwrap().len(), 4);
        assert!(identity.get("private_key").is_none());
        assert!(host
            .action(json!({"action":"host","enabled":true,"port":39482,"access_code":"test-only"}))
            .is_err());
        host.action(json!({"action":"configure","profile":profile("10.126.126.2",true,vec![])}))
            .unwrap();
        assert!(host.host_allowed);
        assert!(host
            .action(json!({"action":"configure","profile":{}}))
            .is_err());
        assert!(!host.host_allowed);
        assert_eq!(host.lease, 0);
        assert!(host.action(json!({"action":"connect"})).is_err());
    }
    {
        let mut restored = NativeHostSession::new(&root, "Linux test").unwrap();
        assert_eq!(
            restored.action(json!({"action":"identity"})).unwrap()["device_id"],
            identity["device_id"]
        );
        assert_eq!(
            restored.action(json!({"action":"status"})).unwrap()["host_running"],
            false
        );
    }
    std::fs::remove_dir_all(root).unwrap();
}

/// 只在独立 Xvfb 桌面执行；覆盖新 SDK 的真实 QUIC、采集、解码和输入路径。
#[test]
#[ignore = "requires an isolated X11 desktop with xterm and OPENUU_NATIVE_TEST_IP"]
fn native_mesh_x11_video_input_and_revocation() {
    let _ = tracing_subscriber::fmt()
        .with_env_filter("openuu_linux=debug,openuu_core=info")
        .try_init();
    assert_eq!(
        std::env::var("OPENUU_NATIVE_TEST_DESKTOP").as_deref(),
        Ok("isolated-xvfb")
    );
    let ip = std::env::var("OPENUU_NATIVE_TEST_IP").expect("private local test IP");
    let root = std::env::temp_dir().join(format!("hilinka-native-live-{}", uuid::Uuid::new_v4()));
    let mut host = NativeHostSession::new(&root.join("host"), "Linux native test").unwrap();
    std::fs::create_dir_all(root.join("client")).unwrap();
    let client = CoreBridge::new_mesh("SDK test controller", &root.join("client")).unwrap();
    let host_id = host.bridge.mesh_identity().unwrap();
    let client_id = client.mesh_identity().unwrap();
    host.action(
        json!({"action":"configure","profile":profile(&ip,true,vec![peer(&client_id,&ip)])}),
    )
    .unwrap();
    client
        .configure_mesh(&profile(&ip, false, vec![peer(&host_id, &ip)]).to_string())
        .unwrap();
    let status = host
        .action(json!({"action":"host","enabled":true,"port":0,"access_code":"native-test-code"}))
        .unwrap();
    assert_eq!(status["host_running"], true);
    let port = status["host_port"].as_u64().unwrap() as u16;
    assert_ne!(port, 0);
    let events = client.receiver();
    client.connect_smart(&ip, port, "native-test-code").unwrap();
    let deadline = Instant::now() + Duration::from_secs(12);
    let mut connected = false;
    while Instant::now() < deadline {
        if let Ok(BridgeEvent::Status(status)) = events.try_recv() {
            if status.starts_with("connected to host:") {
                connected = true;
                break;
            }
        }
        thread::sleep(Duration::from_millis(20));
    }
    assert!(
        connected,
        "native mesh client must authenticate with the SDK host"
    );
    assert_eq!(
        client.start_remote_session(FULL_DESKTOP_BUNDLE_ID, FULL_DESKTOP_WINDOW_ID),
        0
    );
    let decoder =
        VideoStreamDecoder::new(FULL_DESKTOP_WINDOW_ID, Arc::new(|_| {}), Arc::new(|_| {}));
    let frames = decoder.frame_receiver();
    let deadline = Instant::now() + Duration::from_secs(12);
    let mut dimensions = None;
    while Instant::now() < deadline {
        while let Ok(event) = events.try_recv() {
            if let BridgeEvent::Video(packet) = event {
                decoder.enqueue(packet);
            }
        }
        if let Ok(frame) = frames.try_recv() {
            dimensions = Some((frame.logical_width, frame.logical_height));
            break;
        }
        thread::sleep(Duration::from_millis(20));
    }
    assert_eq!(
        dimensions,
        Some((1280, 800)),
        "decode actual X11 desktop video through the mesh session"
    );
    // 使用专用 X11 输入窗口验证真实 XTest 事件，避免依赖终端或用户桌面的焦点。
    use x11rb::{
        connection::Connection,
        protocol::{
            xproto::{ConnectionExt, CreateWindowAux, EventMask, InputFocus, WindowClass},
            Event,
        },
    };
    let (probe, screen) = x11rb::connect(None).unwrap();
    let root_window = probe.setup().roots[screen].root;
    let input_window = probe.generate_id().unwrap();
    probe
        .create_window(
            x11rb::COPY_DEPTH_FROM_PARENT,
            input_window,
            root_window,
            40,
            40,
            500,
            300,
            0,
            WindowClass::INPUT_OUTPUT,
            0,
            &CreateWindowAux::new()
                .override_redirect(1)
                .background_pixel(0x22aa55)
                .event_mask(
                    EventMask::KEY_PRESS
                        | EventMask::KEY_RELEASE
                        | EventMask::BUTTON_PRESS
                        | EventMask::BUTTON_RELEASE,
                ),
        )
        .unwrap()
        .check()
        .unwrap();
    probe.map_window(input_window).unwrap().check().unwrap();
    probe
        .set_input_focus(InputFocus::PARENT, input_window, x11rb::CURRENT_TIME)
        .unwrap()
        .check()
        .unwrap();
    probe.flush().unwrap();
    assert_eq!(
        client.send_mouse_event(FULL_DESKTOP_WINDOW_ID, 160.0, 160.0, 1, 0, 1, 0),
        0
    );
    assert_eq!(
        client.send_mouse_event(FULL_DESKTOP_WINDOW_ID, 160.0, 160.0, 2, 0, 1, 0),
        0
    );
    assert_eq!(client.send_text_commit(FULL_DESKTOP_WINDOW_ID, "native"), 0);
    let deadline = Instant::now() + Duration::from_secs(8);
    let mut clicks = 0;
    let mut text = String::new();
    while Instant::now() < deadline && (clicks < 1 || text != "native") {
        while let Some(event) = probe.poll_for_event().unwrap() {
            match event {
                Event::ButtonPress(button) if button.event == input_window => {
                    assert_eq!((button.root_x, button.root_y), (160, 160));
                    clicks += 1;
                }
                Event::KeyPress(key) if key.event == input_window => {
                    let symbols = probe
                        .get_keyboard_mapping(key.detail, 1)
                        .unwrap()
                        .reply()
                        .unwrap();
                    if let Some(ch) = symbols.keysyms.first().copied().and_then(char::from_u32) {
                        text.push(ch);
                    }
                }
                _ => {}
            }
        }
        thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(
        clicks, 1,
        "remote click must reach the dedicated X11 window"
    );
    assert_eq!(
        text, "native",
        "remote text must produce real X11 key events"
    );
    probe.destroy_window(input_window).unwrap().check().unwrap();
    host.action(json!({"action":"configure","profile":profile(&ip,false,vec![])}))
        .unwrap();
    assert_eq!(
        host.action(json!({"action":"status"})).unwrap()["host_running"],
        false
    );
    assert!(host
        .action(
            json!({"action":"host","enabled":true,"port":port,"access_code":"native-test-code"})
        )
        .is_err());
    // 已撤销后，旧会话不能继续发送输入。
    thread::sleep(Duration::from_millis(250));
    assert_ne!(
        client.send_text_commit(FULL_DESKTOP_WINDOW_ID, "never-execute"),
        0
    );
    client.disconnect();
    drop(host);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}
