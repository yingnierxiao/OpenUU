use super::*;
use crate::native::session::NativeHostSession;
use serde_json::{json, Value};
use std::{
    sync::{atomic::AtomicBool, Arc, Mutex},
    time::{Duration, Instant},
};

/// 独立 Xvfb 验收真实 QUIC、解码回调与授权撤销，不依赖 GTK 或用户桌面。
#[test]
#[ignore = "requires OPENUU_NATIVE_TEST_DESKTOP=isolated-xvfb and OPENUU_NATIVE_TEST_IP"]
fn framework_free_frame_callback_and_revocation() {
    let _ = tracing_subscriber::fmt()
        .with_env_filter("openuu_linux=debug,openuu_core=info")
        .try_init();
    assert_eq!(
        std::env::var("OPENUU_NATIVE_TEST_DESKTOP").as_deref(),
        Ok("isolated-xvfb")
    );
    let ip = std::env::var("OPENUU_NATIVE_TEST_IP").unwrap();
    let root = std::env::temp_dir().join(format!("hilinka-frame-{}", uuid::Uuid::new_v4()));
    let mut host = NativeHostSession::new(&root.join("host"), "Frame host").unwrap();
    let mut client = NativeHostSession::new(&root.join("client"), "Rune controller").unwrap();
    let host_id = host.action(json!({"action":"identity"})).unwrap();
    let client_id = client.action(json!({"action":"identity"})).unwrap();
    let peer = |identity: &Value| {
        json!({"device_id":identity["device_id"],"public_key":identity["public_key"],
        "certificate_fingerprint":identity["certificate_fingerprint"],"ip":ip,"allow_control":true,"path":"direct"})
    };
    let profile = |host: bool, peers: Vec<Value>| {
        json!({"version":1,"network":"10.126.126.0/24","local_ip":ip,
        "lease_expires_at":std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs()+120,
        "host_enabled":host,"peers":peers})
    };
    host.action(json!({"action":"configure","profile":profile(true,vec![peer(&client_id)])}))
        .unwrap();
    client
        .action(json!({"action":"configure","profile":profile(false,vec![peer(&host_id)])}))
        .unwrap();
    let status = host
        .action(json!({"action":"host","enabled":true,"port":0,"access_code":"frame-test-code"}))
        .unwrap();
    client
        .action(
            json!({"action":"connect","target":ip,"name":"Frame host","port":status["host_port"],
        "access_code":"frame-test-code"}),
        )
        .unwrap();
    let mut handle = Handle {
        session: Arc::new(Mutex::new(client)),
        stop: Arc::new(AtomicBool::new(false)),
        timer: None,
    };
    let pointer = (&mut handle as *mut Handle).cast();
    let mut request =
        json!({"action":"frame","target":ip,"window_id":crate::models::FULL_DESKTOP_WINDOW_ID});
    let deadline = Instant::now() + Duration::from_secs(15);
    let mut dimensions: Option<(u32, u32)> = None;
    while Instant::now() < deadline {
        let status = handle
            .session
            .lock()
            .unwrap()
            .action(json!({"action":"status"}))
            .unwrap();
        if let Some(id) = status["sessions"][0]["session_id"].as_str() {
            request["session_id"] = json!(id);
            let encoded = std::ffi::CString::new(request.to_string()).unwrap();
            unsafe {
                hilinka_desktop_frame(
                    pointer,
                    encoded.as_ptr(),
                    (&mut dimensions as *mut Option<(u32, u32)>).cast(),
                    Some(capture),
                );
            }
            if dimensions.is_some() {
                break;
            }
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    assert_eq!(
        dimensions,
        Some((1280, 800)),
        "status={} ffi_error={}",
        handle
            .session
            .lock()
            .unwrap()
            .action(json!({"action":"status"}))
            .unwrap(),
        LAST_ERROR.with(|message| message.borrow().clone())
    );
    // 通过新输入接口验证真实 XTest 按下与失焦释放，不依赖测试终端的焦点。
    use x11rb::{
        connection::Connection,
        protocol::{
            xproto::{ConnectionExt, CreateWindowAux, EventMask, InputFocus, WindowClass},
            Event,
        },
    };
    let (probe, screen) = x11rb::connect(None).unwrap();
    let window = probe.generate_id().unwrap();
    probe
        .create_window(
            x11rb::COPY_DEPTH_FROM_PARENT,
            window,
            probe.setup().roots[screen].root,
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
                    EventMask::BUTTON_PRESS
                        | EventMask::BUTTON_RELEASE
                        | EventMask::KEY_PRESS
                        | EventMask::KEY_RELEASE,
                ),
        )
        .unwrap()
        .check()
        .unwrap();
    probe.map_window(window).unwrap().check().unwrap();
    probe
        .set_input_focus(InputFocus::PARENT, window, x11rb::CURRENT_TIME)
        .unwrap()
        .check()
        .unwrap();
    probe.flush().unwrap();
    let mut input = request.clone();
    input["action"] = json!("frame_input");
    for event in [
        json!({"kind":"mouse","event":1,"button":0,"x":160.0,"y":160.0}),
        json!({"kind":"key","code":0,"down":true}),
        json!({"kind":"release"}),
    ] {
        input["input"] = event;
        handle
            .session
            .lock()
            .unwrap()
            .action(input.clone())
            .unwrap();
    }
    let mut observed = [false; 4];
    let deadline = Instant::now() + Duration::from_secs(5);
    while Instant::now() < deadline && observed.iter().any(|value| !value) {
        while let Some(event) = probe.poll_for_event().unwrap() {
            match event {
                Event::ButtonPress(e) if e.event == window => observed[0] = true,
                Event::ButtonRelease(e) if e.event == window => observed[1] = true,
                Event::KeyPress(e) if e.event == window => observed[2] = true,
                Event::KeyRelease(e) if e.event == window => observed[3] = true,
                _ => {}
            }
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(observed, [true; 4], "鼠标与键盘必须成对到达独立 X11 窗口");
    probe.destroy_window(window).unwrap().check().unwrap();
    request["session_id"] = json!("stale-session");
    let invalid = std::ffi::CString::new(request.to_string()).unwrap();
    assert_eq!(
        unsafe {
            hilinka_desktop_frame(
                pointer,
                invalid.as_ptr(),
                std::ptr::null_mut(),
                Some(capture),
            )
        },
        -1
    );
    handle
        .session
        .lock()
        .unwrap()
        .action(json!({"action":"configure","profile":{}}))
        .unwrap_err();
    let revoked = std::ffi::CString::new(request.to_string()).unwrap();
    assert_eq!(
        unsafe {
            hilinka_desktop_frame(
                pointer,
                revoked.as_ptr(),
                std::ptr::null_mut(),
                Some(capture),
            )
        },
        -1
    );
    drop(handle);
    drop(host);
    std::fs::remove_dir_all(root).unwrap();
}

/// 在回调有效期内读取帧头，检查缓冲长度，无须复制视频或创建视图。
unsafe extern "C" fn capture(context: *mut c_void, frame: *const BorrowedFrame) {
    let frame = &*frame;
    assert!(frame.length >= frame.stride * (frame.height as usize - 1) + frame.width as usize * 4);
    if let Some(output) = (context as *mut Option<(u32, u32)>).as_mut() {
        *output = Some((frame.logical_width, frame.logical_height));
    }
}
