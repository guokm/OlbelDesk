#[cfg(not(any(target_os = "android", target_os = "ios")))]
use crate::clipboard::{update_clipboard, ClipboardSide};
use base::message_proto::*;
use hbb_common::ResultType;
use std::collections::HashMap;
use std::sync::Mutex;

const MAX_CACHED_SESSIONS: usize = 16;

lazy_static::lazy_static! {
    static ref SCREENSHOT: Mutex<Screenshot> = Default::default();
}

pub enum ScreenshotAction {
    SaveAs(String),
    CopyToClipboard,
    Discard,
}

impl Default for ScreenshotAction {
    fn default() -> Self {
        Self::Discard
    }
}

impl From<&str> for ScreenshotAction {
    fn from(value: &str) -> Self {
        match value.chars().next() {
            Some('0') => {
                if let Some((pos, _)) = value.char_indices().nth(2) {
                    let substring = &value[pos..];
                    Self::SaveAs(substring.to_string())
                } else {
                    Self::default()
                }
            }
            Some('1') => Self::CopyToClipboard,
            Some('2') => Self::default(),
            _ => Self::default(),
        }
    }
}

impl Into<String> for ScreenshotAction {
    fn into(self) -> String {
        match self {
            Self::SaveAs(p) => format!("0:{p}"),
            Self::CopyToClipboard => "1".to_owned(),
            Self::Discard => "2".to_owned(),
        }
    }
}

#[derive(Default)]
pub struct Screenshot {
    /// Per-session cached PNG bytes keyed by `sid` (session ID), preventing cross-session overwrites.
    by_session: HashMap<String, bytes::Bytes>,
    order: Vec<String>,
}

impl Screenshot {
    fn set_screenshot_for(&mut self, sid: &str, data: bytes::Bytes) {
        // A failed reply can arrive while another session is saving its screenshot.
        if data.is_empty() {
            return;
        }
        let key = sid.to_owned();
        self.order.retain(|k| k != &key);
        self.order.push(key.clone());
        self.by_session.insert(key, data);
        while self.order.len() > MAX_CACHED_SESSIONS {
            let evicted = self.order.remove(0);
            self.by_session.remove(&evicted);
        }
    }

    fn handle_screenshot_for(&mut self, sid: &str, action: String) -> String {
        let lookup = if self.by_session.contains_key(sid) {
            sid.to_owned()
        } else if self.by_session.len() == 1 {
            self.by_session.keys().next().cloned().unwrap_or_default()
        } else {
            return "No cached screenshot".to_owned();
        };
        let Some(data) = self.by_session.get(&lookup).cloned() else {
            return "No cached screenshot".to_owned();
        };
        let parsed = ScreenshotAction::from(action.as_str());
        let clear_after = matches!(parsed, ScreenshotAction::Discard);
        match Self::handle_screenshot_(data, parsed) {
            Ok(()) => {
                // Keep cached PNG when copying so user can both copy and save the same screenshot.
                if clear_after {
                    self.by_session.remove(&lookup);
                    self.order.retain(|k| k != &lookup);
                }
                "".to_owned()
            }
            Err(e) => e.to_string(),
        }
    }

    fn handle_screenshot_(data: bytes::Bytes, action: ScreenshotAction) -> ResultType<()> {
        match action {
            ScreenshotAction::SaveAs(p) => {
                std::fs::write(p, data)?;
            }
            ScreenshotAction::CopyToClipboard => {
                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                {
                    let clips = vec![Clipboard {
                        compress: false,
                        content: data,
                        format: ClipboardFormat::ImagePng.into(),
                        ..Default::default()
                    }];
                    update_clipboard(clips, ClipboardSide::Client);
                }
            }
            ScreenshotAction::Discard => {}
        }
        Ok(())
    }
}

pub fn set_screenshot(data: bytes::Bytes) {
    set_screenshot_for("", data);
}

pub fn set_screenshot_for(sid: &str, data: bytes::Bytes) {
    SCREENSHOT
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .set_screenshot_for(sid, data);
}

pub fn handle_screenshot(action: String) -> String {
    handle_screenshot_for("", action)
}

pub fn handle_screenshot_for(sid: &str, action: String) -> String {
    SCREENSHOT
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .handle_screenshot_for(sid, action)
}

#[cfg(test)]
mod tests {
    use super::Screenshot;
    use std::time::{SystemTime, UNIX_EPOCH};

    #[test]
    fn preserves_cached_screenshot_when_reply_is_empty() {
        let data = b"screenshot data";
        let mut screenshot = Screenshot::default();
        screenshot.set_screenshot_for("s1", bytes::Bytes::from_static(data));
        screenshot.set_screenshot_for("s1", bytes::Bytes::new());

        let unique = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let path = std::env::temp_dir().join(format!("rustdesk-screenshot-reply-{unique}.png"));
        assert_eq!(
            screenshot.handle_screenshot_for("s1", format!("0:{}", path.display())),
            ""
        );
        let saved = std::fs::read(&path).unwrap();
        std::fs::remove_file(path).unwrap();
        assert_eq!(saved, data);
    }

    #[test]
    fn preserves_cached_screenshot_when_save_fails() {
        let data = bytes::Bytes::from_static(b"screenshot data");
        let mut screenshot = Screenshot::default();
        screenshot.set_screenshot_for("s1", data.clone());
        let unique = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let missing_parent = std::env::temp_dir()
            .join(format!("rustdesk-screenshot-missing-parent-{unique}"))
            .join("screenshot.png");
        let valid_path = std::env::temp_dir().join(format!("rustdesk-screenshot-{unique}.png"));

        let error =
            screenshot.handle_screenshot_for("s1", format!("0:{}", missing_parent.display()));

        assert!(!error.is_empty());
        assert_eq!(
            screenshot.by_session.get("s1").map(|b| b.as_ref()),
            Some(data.as_ref())
        );
        assert_eq!(
            screenshot.handle_screenshot_for("s1", format!("0:{}", valid_path.display())),
            ""
        );
        assert_eq!(std::fs::read(&valid_path).unwrap(), data.as_ref());
        std::fs::remove_file(valid_path).unwrap();
        assert_eq!(screenshot.handle_screenshot_for("s1", "2".to_owned()), "");
        assert!(!screenshot.by_session.contains_key("s1"));
    }

    #[test]
    fn isolates_screenshots_between_concurrent_sessions() {
        let mut screenshot = Screenshot::default();
        screenshot.set_screenshot_for("session-a", bytes::Bytes::from_static(b"PNG_A"));
        screenshot.set_screenshot_for("session-b", bytes::Bytes::from_static(b"PNG_B"));

        let unique = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let path_a = std::env::temp_dir().join(format!("olbel-ss-a-{unique}.png"));
        let path_b = std::env::temp_dir().join(format!("olbel-ss-b-{unique}.png"));

        assert_eq!(
            screenshot.handle_screenshot_for("session-a", format!("0:{}", path_a.display())),
            ""
        );
        assert_eq!(
            screenshot.handle_screenshot_for("session-b", format!("0:{}", path_b.display())),
            ""
        );
        assert_eq!(std::fs::read(&path_a).unwrap(), b"PNG_A");
        assert_eq!(std::fs::read(&path_b).unwrap(), b"PNG_B");
        std::fs::remove_file(path_a).unwrap();
        std::fs::remove_file(path_b).unwrap();
    }
}
