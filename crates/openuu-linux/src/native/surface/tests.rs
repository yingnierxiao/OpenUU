use super::*;
use crate::{
    bridge::BridgeEvent,
    media::video_encoder::{compute_stream_params, BgraVideoEncoder},
    models::{ClientStreamQualityConfig, ControlEvent, StreamNetworkTier, FULL_DESKTOP_WINDOW_ID},
};
use glib::translate::ToGlibPtr;
use std::time::Instant;
use x11rb::{connection::Connection, protocol::xtest::ConnectionExt};

/// 在独立 Xvfb 中验收真实 QUIC、H.264 解码、GTK 挂载以及鼠标输入；不操作用户桌面。
#[test]
#[ignore = "requires isolated Xvfb and OPENUU_NATIVE_TEST_IP"]
fn linux_controller_embedded_surface_and_input() {
    assert_eq!(
        std::env::var("OPENUU_NATIVE_TEST_DESKTOP").as_deref(),
        Ok("isolated-xvfb")
    );
    gtk3::init().unwrap();
    let root = std::env::temp_dir().join(format!("hilinka-viewer-{}", uuid::Uuid::new_v4()));
    let ip = std::env::var("OPENUU_NATIVE_TEST_IP").unwrap();
    let host = CoreBridge::new_mesh("Host", &root.join("host")).unwrap();
    let controller = CoreBridge::new_mesh("Controller", &root.join("controller")).unwrap();
    let host_identity = host.mesh_identity().unwrap();
    let controller_identity = controller.mesh_identity().unwrap();
    drop(controller);
    let grant = |identity: &Value| json!({"device_id":identity["device_id"],"public_key":identity["public_key"],"certificate_fingerprint":identity["certificate_fingerprint"],"ip":ip,"allow_control":true,"path":"direct_udp"});
    let profile = |enabled: bool, peer: Value| json!({"version":1,"network":"10.126.126.0/24","local_ip":ip,"lease_expires_at":std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs()+120,"host_enabled":enabled,"peers":[peer]});
    host.configure_mesh(&profile(true, grant(&controller_identity)).to_string())
        .unwrap();
    let (port, _) = host.start_host(0, "native-controller-test").unwrap();
    let events = host.receiver();
    let mut viewer = NativeViewer::connect(
        &root.join("controller"),
        "Controller",
        &profile(false, grant(&host_identity)),
        &json!({"target":ip,"port":port,"access_code":"native-controller-test"}),
    )
    .unwrap();
    let deadline = Instant::now() + Duration::from_secs(10);
    while viewer.snapshot()["connected"] != true && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(20));
    }
    assert_eq!(viewer.snapshot()["connected"], true);
    let params = compute_stream_params(
        320.0,
        240.0,
        320,
        240,
        30,
        false,
        true,
        StreamNetworkTier::Lan,
        5,
        0,
        ClientStreamQualityConfig::default(),
    );
    let sender = host.clone();
    let mut encoder = BgraVideoEncoder::new(
        FULL_DESKTOP_WINDOW_ID,
        320,
        240,
        params,
        Arc::new(move |codec, flags, id, ts, w, h, data| {
            sender.send_video_frame(codec, flags, id, ts, w, h, data);
        }),
    )
    .unwrap();
    for n in 0..12 {
        encoder
            .push_bgrx_frame(&[0x40, 0x80, 0xc0, 0xff].repeat(320 * 240), n == 0)
            .unwrap();
        if viewer.decoder(FULL_DESKTOP_WINDOW_ID).is_ok() {
            break;
        }
        std::thread::sleep(Duration::from_millis(30));
    }
    let window = gtk3::Window::new(gtk3::WindowType::Toplevel);
    window.set_default_size(640, 480);
    let overlay = gtk3::Overlay::new();
    window.add(&overlay);
    window.show_all();
    let context = glib::MainContext::default();
    for _ in 0..20 {
        while context.pending() {
            context.iteration(false);
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    let ptr: *mut gtk3::ffi::GtkOverlay = overlay.to_glib_none().0;
    let request = json!({"action":"attach","window_id":FULL_DESKTOP_WINDOW_ID,"x":0.0,"y":0.0,"width":1.0,"height":1.0});
    unsafe { action(&viewer, ptr.cast(), &request) }.unwrap();
    let key = (viewer.session_id.clone(), FULL_DESKTOP_WINDOW_ID);
    let deadline = Instant::now() + Duration::from_secs(6);
    while Instant::now() < deadline {
        while context.pending() {
            context.iteration(false);
        }
        if SURFACES.with(|items| items.borrow().get(&key).unwrap().frame.borrow().is_some()) {
            break;
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    let (x, y) = SURFACES.with(|items| {
        let items = items.borrow();
        let surface = items.get(&key).unwrap();
        assert!(
            surface.frame.borrow().is_some(),
            "decoded frame must reach the GTK surface"
        );
        let origin = surface.area.window().unwrap().origin();
        (
            origin.1 + surface.area.allocated_width() / 2,
            origin.2 + surface.area.allocated_height() / 2,
        )
    });
    let (x11, _) = x11rb::connect(None).unwrap();
    x11.xtest_fake_input(6, 0, 0, x11rb::NONE, x as i16, y as i16, 0)
        .unwrap();
    x11.xtest_fake_input(4, 1, 0, x11rb::NONE, 0, 0, 0).unwrap();
    x11.xtest_fake_input(5, 1, 0, x11rb::NONE, 0, 0, 0).unwrap();
    x11.flush().unwrap();
    let deadline = Instant::now() + Duration::from_secs(4);
    let mut clicked = false;
    while Instant::now() < deadline && !clicked {
        while context.pending() {
            context.iteration(false);
        }
        while let Ok(event) = events.try_recv() {
            if let BridgeEvent::Control(ControlEvent::Mouse {
                window_id,
                x,
                y,
                event_type,
                ..
            }) = event
            {
                if event_type == 1 {
                    assert_eq!(window_id, FULL_DESKTOP_WINDOW_ID);
                    assert!(
                        (x - 160.0).abs() < 2.0 && (y - 120.0).abs() < 2.0,
                        "input must use logical frame coordinates: {x},{y}"
                    );
                    clicked = true;
                }
            }
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    assert!(
        clicked,
        "native pointer event must reach the authenticated host"
    );
    viewer.disconnect();
    let deadline = Instant::now() + Duration::from_secs(2);
    while Instant::now() < deadline && SURFACES.with(|items| items.borrow().contains_key(&key)) {
        while context.pending() {
            context.iteration(false);
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    assert!(
        !SURFACES.with(|items| items.borrow().contains_key(&key)),
        "disconnect must remove native surface"
    );
    window.close();
    host.stop_host();
    host.close_events();
    drop(host);
    std::fs::remove_dir_all(root).unwrap();
}
