use super::*;
use std::{
    thread,
    time::{Duration, Instant},
};
use x11rb::{
    connection::Connection,
    protocol::{
        xproto::{
            ConnectionExt, CreateGCAux, CreateWindowAux, EventMask, InputFocus, Rectangle,
            WindowClass,
        },
        Event,
    },
};

/// 显式运行的跨机验收被控端；只采集独立 Xvfb，不访问登录桌面。
#[test]
#[ignore = "requires isolated Xvfb and a real Windows native SDK controller"]
fn windows_controller_virtual_desktop() {
    assert_eq!(
        std::env::var("OPENUU_NATIVE_TEST_DESKTOP").as_deref(),
        Ok("isolated-xvfb")
    );
    let root = std::path::PathBuf::from(
        std::env::var("OPENUU_CROSS_TEST_DIR").expect("private test directory"),
    );
    let ip = std::env::var("OPENUU_NATIVE_TEST_IP").expect("private local test IP");
    let remote_ip = std::env::var("OPENUU_CROSS_CONTROLLER_IP").expect("private controller IP");
    // 验收必须显式指定正在运行的私网，避免把其他 VPN 的连通误认为 mesh 验收。
    let network = std::env::var("OPENUU_CROSS_NETWORK").expect("explicit private test network");
    assert!(matches!(
        network.as_str(),
        "10.126.126.0/24" | "10.0.0.0/24"
    ));
    std::fs::create_dir_all(&root).unwrap();
    let (display, screen) = x11rb::connect(None).unwrap();
    let window = display.generate_id().unwrap();
    display
        .create_window(
            x11rb::COPY_DEPTH_FROM_PARENT,
            window,
            display.setup().roots[screen].root,
            0,
            0,
            1280,
            800,
            0,
            WindowClass::INPUT_OUTPUT,
            0,
            &CreateWindowAux::new()
                .override_redirect(1)
                .background_pixel(0x223344)
                .event_mask(EventMask::KEY_PRESS | EventMask::BUTTON_PRESS | EventMask::EXPOSURE),
        )
        .unwrap()
        .check()
        .unwrap();
    display.map_window(window).unwrap().check().unwrap();
    display
        .set_input_focus(InputFocus::PARENT, window, x11rb::CURRENT_TIME)
        .unwrap()
        .check()
        .unwrap();
    let gc = display.generate_id().unwrap();
    display
        .create_gc(gc, window, &CreateGCAux::new())
        .unwrap()
        .check()
        .unwrap();
    let paint = || {
        for (color, x, y) in [
            (0xcc3333, 0, 0),
            (0x33cc55, 640, 0),
            (0x3355cc, 0, 400),
            (0xcccc33, 640, 400),
        ] {
            display
                .change_gc(
                    gc,
                    &x11rb::protocol::xproto::ChangeGCAux::new().foreground(color),
                )
                .unwrap();
            display
                .poly_fill_rectangle(
                    window,
                    gc,
                    &[Rectangle {
                        x,
                        y,
                        width: 640,
                        height: 400,
                    }],
                )
                .unwrap();
        }
        display.flush().unwrap();
    };
    paint();
    let mut host =
        NativeHostSession::new(&root.join("identity"), "Linux virtual desktop acceptance").unwrap();
    let identity = host.action(json!({"action":"identity"})).unwrap();
    std::fs::write(root.join("host-public.json"), identity.to_string()).unwrap();
    let deadline = Instant::now() + Duration::from_secs(180);
    while !root.join("controller-public.json").exists() || !root.join("grant.json").exists() {
        assert!(
            Instant::now() < deadline,
            "Windows controller did not publish its identity"
        );
        thread::sleep(Duration::from_millis(100));
    }
    let controller: Value =
        serde_json::from_slice(&std::fs::read(root.join("controller-public.json")).unwrap())
            .unwrap();
    let grant: Value =
        serde_json::from_slice(&std::fs::read(root.join("grant.json")).unwrap()).unwrap();
    let mut profile = json!({"version":1,"network":network,"local_ip":ip,
        "lease_expires_at":now()+150,"host_enabled":true,"peers":[{
            "device_id":controller["device_id"],"public_key":controller["public_key"],
            "certificate_fingerprint":controller["certificate_fingerprint"],"ip":remote_ip,"allow_control":true,"path":"test-private-network"}]});
    host.action(json!({"action":"configure","profile":profile}))
        .unwrap();
    let status = host
        .action(
            json!({"action":"host","enabled":true,"port":39581,"access_code":grant["access_code"]}),
        )
        .unwrap();
    assert_eq!(status["host_running"], true);
    std::fs::write(root.join("ready.json"), status.to_string()).unwrap();
    let mut clicks = Vec::new();
    let mut text = String::new();
    while Instant::now() < deadline && !root.join("finish").exists() {
        while let Some(event) = display.poll_for_event().unwrap() {
            match event {
                Event::Expose(_) => paint(),
                Event::ButtonPress(button) if button.event == window => {
                    clicks.push((button.root_x, button.root_y))
                }
                Event::KeyPress(key) if key.event == window => {
                    let symbols = display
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
        std::fs::write(
            root.join("input-result.json"),
            json!({"clicks":clicks,"text":text}).to_string(),
        )
        .unwrap();
        thread::sleep(Duration::from_millis(50));
    }
    // 到期应主动停止监听，不能靠进程退出清理掩盖失效授权。
    profile["lease_expires_at"] = json!(now() + 2);
    host.action(json!({"action":"configure","profile":profile}))
        .unwrap();
    thread::sleep(Duration::from_secs(3));
    host.expire();
    assert_eq!(
        host.action(json!({"action":"status"})).unwrap()["host_running"],
        false
    );
    assert_eq!(
        clicks,
        vec![(160, 100), (1120, 100), (160, 700), (1120, 700)]
    );
    assert_eq!(text, "hilinka-cross-machine");
    display.destroy_window(window).unwrap().check().unwrap();
    std::fs::write(root.join("host-result.json"), json!({"ok":true,"actual_x11_clicks":clicks,"actual_x11_text":text,"host_expiry_stopped_listener":true}).to_string()).unwrap();
}
