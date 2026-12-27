use super::{PrivacyMode, PrivacyModeState};
use hbb_common::{
    anyhow::anyhow,
    config::Config,
    libc::{c_char, c_void},
    log, ResultType,
};
use scrap::quartz::{ffi::IOSurfaceRef, set_external_capture, ExternalCapture, FrameCallback};
use std::{ffi::CString, ptr};

/// cbindgen:ignore
extern "C" {
    fn MacSetPrivacyMode(on: bool, notice: *const c_char) -> bool;
    fn MacShowNotice(text: *const c_char) -> bool;
    fn MacHideNotice();
    fn OlbelCaptureStart(
        display: u32,
        width: usize,
        height: usize,
        callback: FrameCallback,
        ctx: *mut c_void,
    ) -> *mut c_void;
    fn OlbelCaptureFailed(handle: *mut c_void) -> bool;
    fn OlbelCaptureStop(handle: *mut c_void);
}

const CAPTURE_WITHOUT_NOTICE: ExternalCapture = ExternalCapture {
    start: OlbelCaptureStart,
    failed: OlbelCaptureFailed,
    stop: OlbelCaptureStop,
};

/// Set on the controlled computer: turn privacy mode on for every remote session.
pub const OPTION_AUTO_NOTICE: &str = "auto-privacy-notice";
/// Set on the controlled computer: what its screens show in privacy mode.
pub const OPTION_NOTICE_TEXT: &str = "privacy-notice-text";

/// Set on the controlled computer: leave it at the system's lock screen after remote control.
pub const OPTION_LOCK_AFTER: &str = "lock-after-remote";

pub fn is_lock_after() -> bool {
    Config::get_option(OPTION_LOCK_AFTER) == "Y"
}

/// How long to wait before locking. Someone who hung up is gone. After a broken link they are on
/// their way back, and would find a lock screen they may not be able to pass from afar.
pub fn lock_after_delay(close_reason: &str) -> std::time::Duration {
    std::time::Duration::from_secs(if close_reason == "Peer close" { 0 } else { 60 })
}

fn notice_text() -> CString {
    let text = Config::get_option(OPTION_NOTICE_TEXT);
    let text = match text.trim() {
        "" => crate::brand::PRIVACY_NOTICE,
        text => text,
    };
    CString::new(text.replace('\0', "")).unwrap_or_default()
}

pub fn is_auto_notice() -> bool {
    Config::get_option(OPTION_AUTO_NOTICE) == "Y"
}

/// Shows `text` for a moment without blocking input.
pub fn preview_notice(text: &str) {
    const PREVIEW: std::time::Duration = std::time::Duration::from_secs(3);
    let text = match text.trim() {
        "" => crate::brand::PRIVACY_NOTICE,
        text => text,
    };
    let Ok(text) = CString::new(text) else {
        return;
    };
    std::thread::spawn(move || {
        // A preview must not end a notice that is there for real.
        if super::is_in_privacy_mode() || !unsafe { MacShowNotice(text.as_ptr()) } {
            return;
        }
        std::thread::sleep(PREVIEW);
        if !super::is_in_privacy_mode() {
            unsafe { MacHideNotice() };
        }
    });
}

extern "C" fn ignore_frame(_ctx: *mut c_void, _surface: IOSurfaceRef) {}

/// Without this capture the remote side would see nothing but the notice.
fn can_capture_without_notice() -> bool {
    let display = scrap::quartz::Display::primary();
    unsafe {
        let handle = OlbelCaptureStart(
            display.id(),
            display.width(),
            display.height(),
            ignore_frame,
            ptr::null_mut(),
        );
        if handle.is_null() {
            return false;
        }
        OlbelCaptureStop(handle);
    }
    true
}

fn set_privacy_mode_off() -> bool {
    set_external_capture(None);
    unsafe { MacSetPrivacyMode(false, ptr::null()) }
}

pub const PRIVACY_MODE_IMPL: &str = "privacy_mode_impl_macos";

pub struct PrivacyModeImpl {
    impl_key: String,
    conn_id: i32,
}

impl PrivacyModeImpl {
    pub fn new(impl_key: &str) -> Self {
        Self {
            impl_key: impl_key.to_owned(),
            conn_id: 0,
        }
    }
}

impl PrivacyMode for PrivacyModeImpl {
    fn is_async_privacy_mode(&self) -> bool {
        false
    }

    fn init(&self) -> ResultType<()> {
        Ok(())
    }

    fn clear(&mut self) {
        set_privacy_mode_off();
        self.conn_id = 0;
    }

    fn turn_on_privacy(&mut self, conn_id: i32) -> ResultType<bool> {
        if self.check_on_conn_id(conn_id)? {
            return Ok(true);
        }
        let notice = if can_capture_without_notice() {
            notice_text()
        } else {
            log::warn!(
                "The privacy notice needs ScreenCaptureKit, blacking the screens out instead"
            );
            CString::default()
        };
        if !notice.as_bytes().is_empty() {
            set_external_capture(Some(CAPTURE_WITHOUT_NOTICE));
        }
        let success = unsafe { MacSetPrivacyMode(true, notice.as_ptr()) };
        if !success {
            set_external_capture(None);
            return Err(anyhow!("Failed to turn on privacy mode"));
        }
        self.conn_id = conn_id;
        Ok(true)
    }

    fn turn_off_privacy(
        &mut self,
        conn_id: i32,
        _state: Option<PrivacyModeState>,
    ) -> ResultType<()> {
        // Note: The `_state` parameter is intentionally ignored on macOS.
        // On Windows, it's used to notify the connection manager about privacy mode state changes
        // (see win_topmost_window.rs). macOS currently has a simpler single-mode implementation
        // without the need for such cross-component state synchronization.
        self.check_off_conn_id(conn_id)?;
        let success = set_privacy_mode_off();
        if !success {
            return Err(anyhow!("Failed to turn off privacy mode"));
        }
        self.conn_id = 0;
        Ok(())
    }

    fn pre_conn_id(&self) -> i32 {
        self.conn_id
    }

    fn get_impl_key(&self) -> &str {
        &self.impl_key
    }
}

impl Drop for PrivacyModeImpl {
    fn drop(&mut self) {
        // Use the same cleanup logic as other code paths to keep conn_id consistent
        // and ensure all cleanup is centralized in one place.
        self.clear();
    }
}

/// Most closes lock before the connection loop turns privacy mode off, and a lock shortcut
/// injected while the tap and the blackout are torn down can be lost (#15875).
pub fn turn_off_before_lock(conn_id: i32) {
    if super::get_privacy_mode_conn_id() == Some(conn_id) {
        if let Some(Err(e)) = super::turn_off_privacy(conn_id, None) {
            hbb_common::log::error!("Failed to turn off privacy mode before locking: {}", e);
        }
    }
}

#[cfg(test)]
mod lock_after_tests {
    #[test]
    fn a_broken_link_gets_time_to_come_back() {
        assert!(super::lock_after_delay("Peer close").is_zero());
        for reason in ["Timeout", "Reset by the peer", "End"] {
            assert_eq!(super::lock_after_delay(reason).as_secs(), 60, "{reason}");
        }
    }
}
