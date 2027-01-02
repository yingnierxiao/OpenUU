use super::*;

/// 校验受限原生控制对象，禁止任意 RPC、超长内容和意外的秘密字段。
fn validate(json: &str, command: bool) -> bool {
    if json.len() > 70_000 { return false; }
    let Ok(value) = serde_json::from_str::<serde_json::Value>(json) else { return false; };
    let Some(object) = value.as_object() else { return false; };
    if !object.keys().all(|key| matches!(key.as_str(), "files_supported"|"files_enabled"|"displays"|"display_supported"|"selected_display"|"display_id"|"system_supported"|"restore_sound"|"restore_sound_supported"|"action"|"request_id"|"challenge"|"user"|"secret"|"text"|"enabled"|"locked"|"unlock_supported"|"clipboard_supported"|"privacy_supported"|"mute_supported"|"lock_supported"|"privacy"|"mute"|"lock_on_exit"|"clipboard"|"message"|"ok"|"capture_error"|"unlock_state")) { return false; }
    // 状态扩展仍然有界；错误与解锁结果不能携带任意结构或秘密字段。
    if object.get("capture_error").is_some_and(|value| value.as_str().is_none_or(|text| text.len() > 4096)) { return false; }
    if object.get("unlock_state").is_some_and(|value| !matches!(value.as_str(), Some("idle"|"submitted"|"succeeded"|"failed"))) { return false; }
    if command {
        let action = value["action"].as_str().unwrap_or("");
        if !matches!(action, "status"|"unlock"|"lock"|"lock_on_exit"|"clipboard"|"clipboard_push"|"clipboard_pull"|"mute"|"privacy"|"file_access"|"select_display"|"restore_sound"|"restart"|"shutdown"|"task_manager"|"end") { return false; }
        if object.contains_key("secret") && (action != "unlock" || value["secret"].as_str().is_none_or(|text| text.is_empty() || text.len() > 1024)) { return false; }
    } else if object.contains_key("secret") { return false; }
    value["text"].as_str().is_none_or(|text| text.len() <= 65_536)
}

/// 将只在原生层生成的控制命令发送至当前已认证会话，不记录内容。
#[no_mangle]
pub unsafe extern "C" fn openuu_send_desktop_command(rt: *mut OpenUURuntime, json: *const c_char) -> i32 {
    send(rt, json, true)
}
/// 返回原生桌面状态，凭据不得出现在响应中。
#[no_mangle]
pub unsafe extern "C" fn openuu_send_desktop_state(rt: *mut OpenUURuntime, json: *const c_char) -> i32 {
    send(rt, json, false)
}
/// 共用传输检查，保持既有会话和 QUIC 加密边界。
unsafe fn send(rt: *mut OpenUURuntime, json: *const c_char, command: bool) -> i32 {
    if rt.is_null() || json.is_null() { return -1; }
    let Ok(value) = CStr::from_ptr(json).to_str() else { return -2; };
    if !validate(value, command) { return -2; }
    let payload = if command { pb::control_envelope::Payload::DesktopCommand(pb::DesktopCommand { payload_json: value.into() }) }
        else { pb::control_envelope::Payload::DesktopState(pb::DesktopState { payload_json: value.into() }) };
    send_control_async(&*rt, payload)
}

#[cfg(test)]
mod tests {
    use super::*;
    /// 真实宿主状态必须整体通过校验，否则锁屏与解锁能力会随采集错误一起丢失。
    #[test]
    fn host_capture_and_unlock_state_are_deliverable() {
        assert!(validate(r#"{"capture_error":"","locked":true,"user":"test","unlock_supported":true,"challenge":"once","unlock_state":"submitted","message":"等待系统确认"}"#, false));
        assert!(!validate(r#"{"capture_error":"","secret":"must-not-return"}"#, false));
    }

    /// 系统操作只验证受限传输对象，本测试不调用宿主执行器。
    #[test]
    fn system_operations_are_bounded_and_cannot_carry_shell_or_credentials() {
        for action in ["restart","shutdown","task_manager","file_access","select_display","restore_sound"] {
            assert!(validate(&format!(r#"{{"action":"{action}","enabled":true}}"#),true));
            assert!(!validate(&format!(r#"{{"action":"{action}","secret":"dummy"}}"#),true));
        }
        assert!(!validate(r#"{"action":"restart","arguments":"/f"}"#,true));
        assert!(!validate(r#"{"action":"shutdown /f"}"#,true));
        assert!(validate(r#"{"files_supported":true,"display_supported":true,"displays":[{"id":"display1","name":"screen","width":1920,"height":1080}]}"#,false));
    }

    /// 回归普通命令不能夹带凭据，响应不能回显密码，日志不能输出秘密。
    #[test]
    fn credentials_are_confined_and_redacted() {
        assert!(!validate(r#"{"action":"status","secret":"dummy"}"#, true));
        assert!(!validate(r#"{"secret":"dummy"}"#, false));
        assert!(!validate(r#"{"action":"exec"}"#, true));
        assert!(validate(r#"{"action":"unlock","challenge":"once","user":"test","secret":"dummy"}"#, true));
        let msg = pb::DesktopCommand { payload_json: "dummy-private-value".into() };
        let envelope = pb::ControlEnvelope { seq: 1, payload: Some(pb::control_envelope::Payload::DesktopCommand(msg)) };
        assert!(!format!("{envelope:?}").contains("dummy-private-value"));
    }
}
