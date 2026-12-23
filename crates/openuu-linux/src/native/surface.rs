use super::viewer::NativeViewer;
use crate::{bridge::CoreBridge, keycode, media::video_decoder::DecodedRgbaFrame};
use gdk::prelude::GdkContextExt;
use glib::translate::FromGlibPtrNone;
use gtk3::{gdk, glib, prelude::*};
use serde_json::{json, Value};
use std::{
    cell::RefCell,
    collections::HashMap,
    rc::Rc,
    sync::{atomic::Ordering, Arc},
    time::Duration,
};

struct Surface {
    area: gtk3::DrawingArea,
    parent: gtk3::Overlay,
    frame: Rc<RefCell<Option<(gdk_pixbuf3::Pixbuf, u32, u32)>>>,
}
thread_local! { static SURFACES: RefCell<HashMap<(String,u32),Surface>> = RefCell::new(HashMap::new()); }

fn modifiers(value: gdk::ModifierType) -> u32 {
    u32::from(value.contains(gdk::ModifierType::SHIFT_MASK))
        | (u32::from(value.contains(gdk::ModifierType::CONTROL_MASK)) << 1)
        | (u32::from(value.contains(gdk::ModifierType::MOD1_MASK)) << 2)
        | (u32::from(value.contains(gdk::ModifierType::SUPER_MASK)) << 3)
}

fn point(
    area: &gtk3::DrawingArea,
    frame: &RefCell<Option<(gdk_pixbuf3::Pixbuf, u32, u32)>>,
    x: f64,
    y: f64,
) -> Option<(f32, f32)> {
    let frame = frame.borrow();
    let (image, lw, lh) = frame.as_ref()?;
    let width = area.allocated_width() as f64;
    let height = area.allocated_height() as f64;
    let scale = (width / image.width() as f64).min(height / image.height() as f64);
    let (w, h) = (image.width() as f64 * scale, image.height() as f64 * scale);
    let (left, top) = ((width - w) / 2.0, (height - h) / 2.0);
    if x < left || y < top || x >= left + w || y >= top + h {
        return None;
    }
    Some((
        ((x - left) / w * (*lw as f64)) as f32,
        ((y - top) / h * (*lh as f64)) as f32,
    ))
}

fn attach_input(
    area: &gtk3::DrawingArea,
    frame: Rc<RefCell<Option<(gdk_pixbuf3::Pixbuf, u32, u32)>>>,
    bridge: Arc<CoreBridge>,
    id: u32,
    stop: Arc<std::sync::atomic::AtomicBool>,
) {
    area.set_can_focus(true);
    area.add_events(
        gdk::EventMask::BUTTON_PRESS_MASK
            | gdk::EventMask::BUTTON_RELEASE_MASK
            | gdk::EventMask::POINTER_MOTION_MASK
            | gdk::EventMask::SCROLL_MASK
            | gdk::EventMask::SMOOTH_SCROLL_MASK
            | gdk::EventMask::KEY_PRESS_MASK
            | gdk::EventMask::KEY_RELEASE_MASK,
    );
    for down in [true, false] {
        let (frame, bridge, stop) = (frame.clone(), bridge.clone(), stop.clone());
        let callback = move |area: &gtk3::DrawingArea, event: &gdk::EventButton| {
            if stop.load(Ordering::Acquire) {
                return glib::Propagation::Proceed;
            }
            let (x, y) = event.position();
            if let Some((x, y)) = point(area, &frame, x, y) {
                if down {
                    area.grab_focus();
                }
                let button = match event.button() {
                    1 => 0,
                    3 => 1,
                    2 => 2,
                    _ => return glib::Propagation::Proceed,
                };
                bridge.send_mouse_event(
                    id,
                    x,
                    y,
                    if down { 1 } else { 2 },
                    button,
                    1,
                    modifiers(event.state()),
                );
                return glib::Propagation::Stop;
            }
            glib::Propagation::Proceed
        };
        if down {
            area.connect_button_press_event(callback);
        } else {
            area.connect_button_release_event(callback);
        }
    }
    let (mf, mb, ms) = (frame.clone(), bridge.clone(), stop.clone());
    area.connect_motion_notify_event(move |area, event| {
        if !ms.load(Ordering::Acquire) {
            let (x, y) = event.position();
            if let Some((x, y)) = point(area, &mf, x, y) {
                mb.send_mouse_event(
                    id,
                    x,
                    y,
                    if event.state().contains(gdk::ModifierType::BUTTON1_MASK) {
                        3
                    } else {
                        0
                    },
                    0,
                    0,
                    modifiers(event.state()),
                );
            }
        }
        glib::Propagation::Stop
    });
    let (sf, sb, ss) = (frame, bridge.clone(), stop.clone());
    area.connect_scroll_event(move |area, event| {
        if !ss.load(Ordering::Acquire) {
            let (x, y) = event.position();
            if let Some((x, y)) = point(area, &sf, x, y) {
                let (dx, dy) = match event.direction() {
                    gdk::ScrollDirection::Up => (0.0, -40.0),
                    gdk::ScrollDirection::Down => (0.0, 40.0),
                    gdk::ScrollDirection::Left => (-40.0, 0.0),
                    gdk::ScrollDirection::Right => (40.0, 0.0),
                    _ => event.delta(),
                };
                sb.send_scroll_event(
                    id,
                    x,
                    y,
                    dx as f32,
                    dy as f32,
                    true,
                    modifiers(event.state()),
                );
            }
        }
        glib::Propagation::Stop
    });
    let ime = gtk3::IMMulticontext::new();
    let (sender, alive) = (bridge.clone(), stop.clone());
    ime.connect_commit(move |_, text| {
        if !alive.load(Ordering::Acquire) && text.len() <= 4096 {
            sender.send_text_commit(id, text);
        }
    });
    for down in [true, false] {
        let (bridge, stop, ime) = (bridge.clone(), stop.clone(), ime.clone());
        let callback = move |_: &gtk3::DrawingArea, event: &gdk::EventKey| {
            if stop.load(Ordering::Acquire) {
                return glib::Propagation::Proceed;
            }
            let modified = event.state().intersects(
                gdk::ModifierType::CONTROL_MASK
                    | gdk::ModifierType::MOD1_MASK
                    | gdk::ModifierType::SUPER_MASK,
            );
            if !modified && ime.filter_keypress(event) {
                return glib::Propagation::Stop;
            }
            if let Some(code) = keycode::x11_keycode_to_cg_keycode(event.hardware_keycode() as u32)
            {
                bridge.send_key_event(id, code, down, false, modifiers(event.state()));
            }
            glib::Propagation::Stop
        };
        if down {
            area.connect_key_press_event(callback);
        } else {
            area.connect_key_release_event(callback);
        }
    }
    let focus = ime.clone();
    area.connect_focus_in_event(move |_, _| {
        focus.focus_in();
        glib::Propagation::Proceed
    });
    area.connect_focus_out_event(move |_, _| {
        ime.focus_out();
        glib::Propagation::Proceed
    });
}

pub unsafe fn action(
    viewer: &NativeViewer,
    parent: *mut std::ffi::c_void,
    input: &Value,
) -> Result<Value, String> {
    if !gtk3::is_initialized_main_thread() {
        gtk3::init().map_err(|error| error.to_string())?;
    }
    let id = input["window_id"]
        .as_u64()
        .and_then(|n| u32::try_from(n).ok())
        .ok_or("无效画面编号")?;
    let key = (viewer.session_id.clone(), id);
    SURFACES.with(|surfaces| {
        let mut surfaces = surfaces.borrow_mut();
        match input["action"].as_str().unwrap_or("") {
            "detach" => {
                if let Some(surface) = surfaces.remove(&key) {
                    surface.parent.remove(&surface.area);
                }
                return Ok(json!({}));
            }
            "focus" => {
                if input["focused"] == true {
                    if let Some(surface) = surfaces.get(&key) {
                        surface.area.grab_focus();
                    }
                }
                return Ok(json!({}));
            }
            "attach" | "resize" => {}
            _ => return Err("不支持的画面操作".into()),
        }
        let decoder = viewer.decoder(id)?;
        let values: [f64; 4] =
            ["x", "y", "width", "height"].map(|key| input[key].as_f64().unwrap_or(f64::NAN));
        let [x, y, w, h] = values;
        if !values
            .iter()
            .all(|n| n.is_finite() && (0.0..=1.0).contains(n))
            || w <= 0.0
            || h <= 0.0
            || x + w > 1.000001
            || y + h > 1.000001
        {
            return Err("画面区域无效".into());
        }
        if parent.is_null() {
            return Err("缺少 Tauri GTK 宿主".into());
        }
        let parent: gtk3::Overlay = gtk3::Overlay::from_glib_none(parent.cast());
        if !surfaces.contains_key(&key) {
            let area = gtk3::DrawingArea::new();
            let frame: Rc<RefCell<Option<(gdk_pixbuf3::Pixbuf, u32, u32)>>> =
                Rc::new(RefCell::new(None));
            let draw = frame.clone();
            area.connect_draw(move |area, context| {
                context.set_source_rgb(0.0, 0.0, 0.0);
                let _ = context.paint();
                if let Some((image, _, _)) = draw.borrow().as_ref() {
                    let scale = (area.allocated_width() as f64 / image.width() as f64)
                        .min(area.allocated_height() as f64 / image.height() as f64);
                    context.translate(
                        (area.allocated_width() as f64 - image.width() as f64 * scale) / 2.0,
                        (area.allocated_height() as f64 - image.height() as f64 * scale) / 2.0,
                    );
                    context.scale(scale, scale);
                    context.set_source_pixbuf(image, 0.0, 0.0);
                    let _ = context.paint();
                }
                glib::Propagation::Stop
            });
            attach_input(
                &area,
                frame.clone(),
                viewer.bridge.clone(),
                id,
                viewer.stop.clone(),
            );
            parent.add_overlay(&area);
            area.set_halign(gtk3::Align::Start);
            area.set_valign(gtk3::Align::Start);
            area.show();
            let (weak_area, weak_parent, frame_ref) =
                (area.downgrade(), parent.downgrade(), frame.clone());
            let stop = viewer.stop.clone();
            let frames = decoder.frame_receiver();
            glib::timeout_add_local(Duration::from_millis(16), move || {
                let Some(area) = weak_area.upgrade() else {
                    return glib::ControlFlow::Break;
                };
                if stop.load(Ordering::Acquire) || frames.is_closed() {
                    if let Some(parent) = weak_parent.upgrade() {
                        parent.remove(&area);
                    }
                    SURFACES.with(|items| {
                        items.borrow_mut().remove(&key);
                    });
                    return glib::ControlFlow::Break;
                }
                let mut newest: Option<DecodedRgbaFrame> = None;
                while let Ok(frame) = frames.try_recv() {
                    newest = Some(frame);
                }
                if let Some(frame) = newest {
                    let bytes = glib::Bytes::from_owned(frame.rgba);
                    let pixbuf = gdk_pixbuf3::Pixbuf::from_bytes(
                        &bytes,
                        gdk_pixbuf3::Colorspace::Rgb,
                        true,
                        8,
                        frame.width as i32,
                        frame.height as i32,
                        frame.stride as i32,
                    );
                    *frame_ref.borrow_mut() =
                        Some((pixbuf, frame.logical_width, frame.logical_height));
                    area.queue_draw();
                }
                glib::ControlFlow::Continue
            });
            surfaces.insert(
                (viewer.session_id.clone(), id),
                Surface {
                    area,
                    parent: parent.clone(),
                    frame,
                },
            );
        }
        let surface = surfaces.get(&(viewer.session_id.clone(), id)).unwrap();
        surface
            .area
            .set_margin_start((x * parent.allocated_width() as f64).round() as i32);
        surface
            .area
            .set_margin_top((y * parent.allocated_height() as f64).round() as i32);
        surface.area.set_size_request(
            (w * parent.allocated_width() as f64).round() as i32,
            (h * parent.allocated_height() as f64).round() as i32,
        );
        Ok(json!({"attached":true,"has_frame":surface.frame.borrow().is_some()}))
    })
}

#[cfg(test)]
mod tests;
