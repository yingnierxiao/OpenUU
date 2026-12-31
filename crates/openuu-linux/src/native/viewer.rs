use crate::{
    bridge::{BridgeEvent, CoreBridge},
    media::video_decoder::VideoStreamDecoder,
    models::{ControlEvent, FULL_DESKTOP_BUNDLE_ID, FULL_DESKTOP_WINDOW_ID},
};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, HashSet},
    path::Path,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    thread,
};

#[derive(Default)]
struct ViewerState {
    connected: bool,
    status: String,
    apps: Vec<crate::models::RemoteAppSummary>,
    topology: Vec<crate::models::WindowTopologyItem>,
    decoders: BTreeMap<u32, Arc<VideoStreamDecoder>>,
    closed: HashSet<u32>,
    frames: u64,
}

/// 每次拨号使用独立身份实例和会话编号；画面直接交给 GStreamer，不经过网页 JSON。
pub(super) struct NativeViewer {
    pub(super) frame_input: Mutex<super::frame_input::FrameInput>,
    pub target: String,
    pub session_id: String,
    name: String,
    pub bridge: Arc<CoreBridge>,
    state: Arc<Mutex<ViewerState>>,
    pub stop: Arc<AtomicBool>,
    worker: Option<thread::JoinHandle<()>>,
}

impl NativeViewer {
    pub fn connect(
        directory: &Path,
        device_name: &str,
        profile: &Value,
        input: &Value,
    ) -> Result<Self, String> {
        let target = input["target"].as_str().ok_or("缺少远端地址")?.to_owned();
        let code = input["access_code"]
            .as_str()
            .filter(|code| (6..=128).contains(&code.len()))
            .ok_or("缺少会话授权")?;
        let port = input["port"]
            .as_u64()
            .and_then(|n| u16::try_from(n).ok())
            .filter(|p| *p > 0)
            .ok_or("无效远端端口")?;
        let bridge = CoreBridge::new_mesh(device_name, directory)?;
        bridge.configure_mesh(&profile.to_string())?;
        bridge.set_client_no_trust(true);
        let state = Arc::new(Mutex::new(ViewerState::default()));
        let stop = Arc::new(AtomicBool::new(false));
        let events = bridge.receiver();
        let state_ref = state.clone();
        let stop_ref = stop.clone();
        let sender = bridge.clone();
        let worker = thread::Builder::new()
            .name("hilinka-remote-viewer".into())
            .spawn(move || {
                while !stop_ref.load(Ordering::Acquire) {
                    let event = match events.recv_blocking() {
                        Ok(event) => event,
                        Err(_) => break,
                    };
                    if stop_ref.load(Ordering::Acquire) {
                        break;
                    }
                    let Ok(mut state) = state_ref.lock() else {
                        break;
                    };
                    match event {
                        BridgeEvent::Status(message) => {
                            if message.starts_with("connected to host:") {
                                state.connected = true;
                                sender.send_stream_quality(2, 1920, 30, 6000, false, true);
                                sender.request_app_list(false);
                                sender.start_remote_session(
                                    FULL_DESKTOP_BUNDLE_ID,
                                    FULL_DESKTOP_WINDOW_ID,
                                );
                            } else if message.contains("disconnected")
                                || message.starts_with("connect failed:")
                            {
                                state.connected = false;
                                for (_, decoder) in std::mem::take(&mut state.decoders) {
                                    decoder.stop();
                                }
                            }
                            state.status = message;
                        }
                        BridgeEvent::Video(packet)
                            if state.connected && !state.closed.contains(&packet.window_id) =>
                        {
                            let decoder = state
                                .decoders
                                .entry(packet.window_id)
                                .or_insert_with(|| {
                                    let keyframes = sender.clone();
                                    let quality = sender.clone();
                                    Arc::new(VideoStreamDecoder::new(
                                        packet.window_id,
                                        Arc::new(move |id| {
                                            keyframes.request_keyframe(id);
                                        }),
                                        Arc::new(move |_| {
                                            quality.send_stream_quality(
                                                2, 1920, 30, 6000, false, true,
                                            );
                                        }),
                                    ))
                                })
                                .clone();
                            decoder.enqueue(packet);
                            state.frames += 1;
                        }
                        BridgeEvent::Control(ControlEvent::ListAppsResp { apps }) => {
                            state.apps = apps
                        }
                        BridgeEvent::Control(ControlEvent::WindowTopology { windows }) => {
                            state.topology = windows
                        }
                        _ => {}
                    }
                }
            })
            .map_err(|error| error.to_string())?;
        let mut viewer = Self {
            frame_input: Default::default(),
            name: input["name"].as_str().unwrap_or(&target).to_owned(),
            target,
            session_id: uuid::Uuid::new_v4().to_string(),
            bridge,
            state,
            stop,
            worker: Some(worker),
        };
        if let Err(error) = viewer.bridge.connect_smart(&viewer.target, port, code) {
            viewer.disconnect();
            return Err(error);
        }
        Ok(viewer)
    }

    pub fn snapshot(&self) -> Value {
        let state = self.state.lock().unwrap();
        let windows: Vec<_> = state.decoders.iter().map(|(id, decoder)| {
            let telemetry = decoder.telemetry();
            json!({"window_id":id,"title":state.topology.iter().find(|item|item.window_id==*id).map(|item|item.title.as_str()).unwrap_or(&self.name),"width":telemetry.logical_width,"height":telemetry.logical_height,"decoded_frames":telemetry.decoded_frames})
        }).collect();
        json!({"target":self.target,"session_id":self.session_id,"name":self.name,"connected":state.connected,"status":state.status,"frames_received":state.frames,"windows":windows,"apps":state.apps})
    }

    pub fn decoder(&self, id: u32) -> Result<Arc<VideoStreamDecoder>, String> {
        let state = self.state.lock().map_err(|_| "画面状态不可用")?;
        if !state.connected {
            return Err("远控会话已结束".into());
        }
        state
            .decoders
            .get(&id)
            .cloned()
            .ok_or_else(|| "远控窗口已关闭".into())
    }

    pub fn start_app(&self, bundle: &str, id: u32) -> Result<(), String> {
        let mut state = self.state.lock().map_err(|_| "会话状态不可用")?;
        if !state.connected
            || (bundle != FULL_DESKTOP_BUNDLE_ID
                && !state.apps.iter().any(|app| app.bundle_id == bundle))
        {
            return Err("无效的远端应用".into());
        }
        state.closed.clear();
        if self.bridge.start_remote_session(bundle, id) != 0 {
            return Err("无法打开远端应用".into());
        }
        Ok(())
    }

    pub fn close_window(&self, id: u32) {
        if let Ok(mut state) = self.state.lock() {
            state.closed.insert(id);
            if let Some(decoder) = state.decoders.remove(&id) {
                decoder.stop();
            }
        }
        self.bridge.stop_remote_session(id);
    }

    pub fn disconnect(&mut self) {
        self.stop.store(true, Ordering::Release);
        self.bridge.disconnect();
        self.bridge.close_events();
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
        if let Ok(mut state) = self.state.lock() {
            state.connected = false;
            for (_, decoder) in std::mem::take(&mut state.decoders) {
                decoder.stop();
            }
        }
    }
}
impl Drop for NativeViewer {
    fn drop(&mut self) {
        self.disconnect();
    }
}
