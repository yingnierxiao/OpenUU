mod session;
#[cfg(feature = "native-sdk")]
mod surface;
mod frame;
mod frame_input;
mod viewer;
use serde_json::{json, Value};
use session::NativeHostSession;
use std::{
    cell::RefCell,
    ffi::{c_char, c_void, CStr, CString},
    path::Path,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    thread,
    time::Duration,
};

thread_local! { static LAST_ERROR: RefCell<String> = const { RefCell::new(String::new()) }; }

struct Handle {
    session: Arc<Mutex<NativeHostSession>>,
    stop: Arc<AtomicBool>,
    timer: Option<thread::JoinHandle<()>>,
}

#[cfg(feature = "native-sdk")]
#[no_mangle]
pub unsafe extern "C" fn hilinka_desktop_surface(
    handle: *mut c_void,
    parent: *mut c_void,
    request: *const c_char,
) -> *mut c_char {
    let result = std::panic::catch_unwind(|| -> Result<Value, String> {
        let handle = (handle as *mut Handle).as_ref().ok_or("无效原生句柄")?;
        if request.is_null() {
            return Err("缺少画面请求".into());
        }
        let bytes = CStr::from_ptr(request).to_bytes();
        if bytes.len() > 4096 {
            return Err("画面请求过大".into());
        }
        let request: Value = serde_json::from_slice(bytes).map_err(|error| error.to_string())?;
        handle
            .session
            .lock()
            .map_err(|_| "原生状态已损坏")?
            .surface(parent, request)
    })
    .unwrap_or_else(|_| Err("原生画面操作异常".into()));
    owned(
        match result {
            Ok(result) => json!({"ok":true,"result":result}),
            Err(error) => json!({"ok":false,"error":error}),
        }
        .to_string(),
    )
}

fn owned(value: String) -> *mut c_char {
    CString::new(value)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn hilinka_desktop_create(
    directory: *const c_char,
    name: *const c_char,
) -> *mut c_void {
    let result = std::panic::catch_unwind(|| -> Result<Handle, String> {
        if directory.is_null() || name.is_null() {
            return Err("缺少私有目录或设备名称".into());
        }
        let directory = CStr::from_ptr(directory)
            .to_str()
            .map_err(|error| error.to_string())?;
        let name = CStr::from_ptr(name)
            .to_str()
            .map_err(|error| error.to_string())?;
        let session = Arc::new(Mutex::new(NativeHostSession::new(
            Path::new(directory),
            name,
        )?));
        let stop = Arc::new(AtomicBool::new(false));
        let session_ref = session.clone();
        let stop_ref = stop.clone();
        let timer = thread::Builder::new()
            .name("hilinka-remote-lease".into())
            .spawn(move || {
                while !stop_ref.load(Ordering::Acquire) {
                    if let Ok(mut session) = session_ref.lock() {
                        session.expire();
                    }
                    thread::park_timeout(Duration::from_secs(1));
                }
            })
            .map_err(|error| error.to_string())?;
        Ok(Handle {
            session,
            stop,
            timer: Some(timer),
        })
    })
    .unwrap_or_else(|_| Err("原生远控初始化异常".into()));
    match result {
        Ok(handle) => {
            LAST_ERROR.with(|e| e.borrow_mut().clear());
            Box::into_raw(Box::new(handle)).cast()
        }
        Err(error) => {
            LAST_ERROR.with(|e| *e.borrow_mut() = error);
            std::ptr::null_mut()
        }
    }
}

#[no_mangle]
pub extern "C" fn hilinka_desktop_last_error() -> *mut c_char {
    LAST_ERROR.with(|e| owned(e.borrow().clone()))
}

#[no_mangle]
pub unsafe extern "C" fn hilinka_desktop_action(
    handle: *mut c_void,
    request: *const c_char,
) -> *mut c_char {
    let result = std::panic::catch_unwind(|| -> Result<Value, String> {
        let handle = (handle as *mut Handle).as_ref().ok_or("无效原生句柄")?;
        if request.is_null() {
            return Err("缺少操作请求".into());
        }
        let bytes = CStr::from_ptr(request).to_bytes();
        if bytes.len() > 262144 {
            return Err("操作请求过大".into());
        }
        let value = serde_json::from_slice(bytes).map_err(|error| error.to_string())?;
        handle
            .session
            .lock()
            .map_err(|_| "原生状态已损坏")?
            .action(value)
    })
    .unwrap_or_else(|_| Err("原生远控操作异常".into()));
    owned(
        match result {
            Ok(result) => json!({"ok":true,"result":result}),
            Err(error) => json!({"ok":false,"error":error}),
        }
        .to_string(),
    )
}

#[no_mangle]
pub unsafe extern "C" fn hilinka_desktop_free_string(value: *mut c_char) {
    if !value.is_null() {
        drop(CString::from_raw(value));
    }
}

#[no_mangle]
pub unsafe extern "C" fn hilinka_desktop_destroy(handle: *mut c_void) {
    if handle.is_null() {
        return;
    }
    let _ = std::panic::catch_unwind(|| {
        let mut handle = Box::from_raw(handle as *mut Handle);
        handle.stop.store(true, Ordering::Release);
        if let Some(timer) = handle.timer.take() {
            timer.thread().unpark();
            let _ = timer.join();
        }
    });
}
