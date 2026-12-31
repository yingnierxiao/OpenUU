use crate::bridge::CoreBridge;
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

/// 跟踪已按下按键和鼠标，失焦时释放，避免远端出现粘键。
#[derive(Default)]
pub(super) struct FrameInput {
    keys: BTreeSet<(u32, u32)>,
    buttons: BTreeMap<(u32, u32), (f32, f32)>,
}

impl FrameInput {
    /// 仅接受已授权窗口的有限输入，所有坐标必须为有限数值。
    pub fn apply(&mut self, bridge: &CoreBridge, id: u32, input: &Value) -> Result<(), String> {
        let mods = input["modifiers"].as_u64().unwrap_or(0) as u32 & 15;
        let number = |key: &str| -> Result<f32, String> {
            input[key]
                .as_f64()
                .map(|n| n as f32)
                .filter(|n| n.is_finite() && n.abs() <= 65536.0)
                .ok_or_else(|| format!("无效输入坐标: {key}"))
        };
        let result = match input["kind"].as_str().unwrap_or("") {
            "release" => {
                for (window, key) in std::mem::take(&mut self.keys) {
                    bridge.send_key_event(window, key, false, false, 0);
                }
                for ((window, button), (x, y)) in std::mem::take(&mut self.buttons) {
                    bridge.send_mouse_event(window, x, y, 2, button, 1, 0);
                }
                0
            }
            "mouse" => {
                let (x, y) = (number("x")?, number("y")?);
                let event = input["event"]
                    .as_u64()
                    .filter(|n| *n <= 2)
                    .ok_or("无效鼠标事件")? as u8;
                let button = input["button"]
                    .as_u64()
                    .filter(|n| *n <= 2)
                    .ok_or("无效鼠标按键")? as u32;
                if event == 1 {
                    self.buttons.insert((id, button), (x, y));
                }
                if event == 2 {
                    self.buttons.remove(&(id, button));
                }
                bridge.send_mouse_event(id, x, y, event, button, 1, mods)
            }
            "scroll" => bridge.send_scroll_event(
                id,
                number("x")?,
                number("y")?,
                number("dx")?,
                number("dy")?,
                true,
                mods,
            ),
            "key" => {
                let key = input["code"]
                    .as_u64()
                    .filter(|n| *n <= 255)
                    .ok_or("无效键码")? as u32;
                let down = input["down"].as_bool().ok_or("缺少按键状态")?;
                let repeat = down && !self.keys.insert((id, key));
                if !down {
                    self.keys.remove(&(id, key));
                }
                bridge.send_key_event(id, key, down, repeat, mods)
            }
            _ => return Err("不支持的帧输入".into()),
        };
        if result == 0 {
            Ok(())
        } else {
            Err("远控输入发送失败".into())
        }
    }
}
