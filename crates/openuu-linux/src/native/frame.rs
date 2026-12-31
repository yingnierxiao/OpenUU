use super::{Handle, LAST_ERROR};
use std::ffi::{c_char, c_void, CStr};

/// 只在回调期间借用解码缓冲；分配和释放始终留在媒体库内。
#[repr(C)]
pub struct BorrowedFrame {
    pub data: *const u8,
    pub length: usize,
    pub width: u32,
    pub height: u32,
    pub logical_width: u32,
    pub logical_height: u32,
    pub stride: usize,
}

/// 校验会话授权后取最新帧，不积压旧画面，也不通过 JSON 编码视频。
#[no_mangle]
pub unsafe extern "C" fn hilinka_desktop_frame(
    handle: *mut c_void,
    request: *const c_char,
    context: *mut c_void,
    callback: Option<unsafe extern "C" fn(*mut c_void, *const BorrowedFrame)>,
) -> i32 {
    let result = std::panic::catch_unwind(|| -> Result<bool, String> {
        let handle = (handle as *mut Handle).as_ref().ok_or("无效原生句柄")?;
        if request.is_null() {
            return Err("缺少帧请求".into());
        }
        let callback = callback.ok_or("缺少帧回调")?;
        let bytes = CStr::from_ptr(request).to_bytes();
        if bytes.len() > 4096 {
            return Err("帧请求过大".into());
        }
        let request: serde_json::Value =
            serde_json::from_slice(bytes).map_err(|e| e.to_string())?;
        // 回调前释放会话锁，调用方无需了解媒体库内部的锁顺序。
        let decoder = {
            let session = handle.session.lock().map_err(|_| "会话状态已损坏")?;
            let id = request["window_id"]
                .as_u64()
                .and_then(|id| u32::try_from(id).ok())
                .ok_or("无效窗口编号")?;
            session.selected_viewer(&request)?.decoder(id)?
        };
        let receiver = decoder.frame_receiver();
        let mut latest = None;
        // 解码器的帧队列容量为 3；固定上限防止持续生产导致本次调用不返回。
        for _ in 0..3 {
            match receiver.try_recv() {
                Ok(frame) => latest = Some(frame),
                Err(_) => break,
            }
        }
        let Some(frame) = latest else {
            return Ok(false);
        };
        let header = BorrowedFrame {
            data: frame.rgba.as_ptr(),
            length: frame.rgba.len(),
            width: frame.width,
            height: frame.height,
            logical_width: frame.logical_width,
            logical_height: frame.logical_height,
            stride: frame.stride,
        };
        callback(context, &header);
        Ok(true)
    })
    .unwrap_or_else(|_| Err("解码帧读取异常".into()));
    match result {
        Ok(frame) => i32::from(frame),
        Err(error) => {
            LAST_ERROR.with(|value| *value.borrow_mut() = error);
            -1
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    /// 无效句柄必须返回错误，不允许跨 FFI 展开或调用任意回调。
    #[test]
    fn invalid_handle_is_rejected_without_callback() {
        let request = std::ffi::CString::new("{}").unwrap();
        assert_eq!(
            unsafe {
                hilinka_desktop_frame(
                    std::ptr::null_mut(),
                    request.as_ptr(),
                    std::ptr::null_mut(),
                    None,
                )
            },
            -1
        );
        assert!(LAST_ERROR.with(|message| message.borrow().contains("句柄")));
    }
}

#[cfg(test)]
#[path = "frame_tests.rs"]
mod frame_tests;
