//! A capture the application provides in place of `CGDisplayStream`, for as long as it is set.
use super::{ffi::*, frame::Frame};
use hbb_common::libc::c_void;
use std::sync::Mutex;

pub type FrameCallback = extern "C" fn(ctx: *mut c_void, surface: IOSurfaceRef);

#[derive(Clone, Copy)]
pub struct ExternalCapture {
    /// Null on failure. Delivers BGRA surfaces until `stop` returns.
    pub start: unsafe extern "C" fn(
        display: u32,
        width: usize,
        height: usize,
        callback: FrameCallback,
        ctx: *mut c_void,
    ) -> *mut c_void,
    pub failed: unsafe extern "C" fn(handle: *mut c_void) -> bool,
    pub stop: unsafe extern "C" fn(handle: *mut c_void),
}

static CURRENT: Mutex<Option<ExternalCapture>> = Mutex::new(None);

/// Capturers created from now on use `capture`, or `CGDisplayStream` again with `None`.
pub fn set_external_capture(capture: Option<ExternalCapture>) {
    *CURRENT.lock().unwrap() = capture;
}

pub fn external_capture() -> Option<ExternalCapture> {
    *CURRENT.lock().unwrap()
}

type Handler = Box<dyn Fn(Frame)>;

pub struct ExternalCapturer {
    capture: ExternalCapture,
    handle: *mut c_void,
    // Boxed twice for a thin, stable pointer to hand to the callback.
    _handler: Box<Handler>,
}

extern "C" fn on_frame(ctx: *mut c_void, surface: IOSurfaceRef) {
    // Safety: `ctx` is the handler of a live `ExternalCapturer`, see `drop`.
    let handler = unsafe { &*(ctx as *const Handler) };
    handler(unsafe { Frame::new(surface) });
}

impl ExternalCapturer {
    pub fn new<F: Fn(Frame) + 'static>(
        capture: ExternalCapture,
        display: u32,
        width: usize,
        height: usize,
        handler: F,
    ) -> Option<Self> {
        let handler: Box<Handler> = Box::new(Box::new(handler));
        let ctx = &*handler as *const Handler as *mut c_void;
        let handle = unsafe { (capture.start)(display, width, height, on_frame, ctx) };
        (!handle.is_null()).then_some(Self {
            capture,
            handle,
            _handler: handler,
        })
    }

    pub fn failed(&self) -> bool {
        unsafe { (self.capture.failed)(self.handle) }
    }
}

impl Drop for ExternalCapturer {
    fn drop(&mut self) {
        unsafe { (self.capture.stop)(self.handle) }
    }
}
