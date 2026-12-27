//! olbel Desk branding, the only place to edit the name on the Rust side.
//!
//! It goes through the same globals as the upstream custom-client file, so upstream code that
//! asks `is_custom_client()` already does the right thing (no update checks against rustdesk.com,
//! app name replaced in translations). `libs/hbb_common` stays untouched.
use hbb_common::config;

/// Used in file paths, plist labels and shell scripts: letters, digits and hyphens only.
/// Must equal PRODUCT_NAME in flutter/macos/Runner/Configs/AppInfo.xcconfig.
pub const APP_NAME: &str = "OlbelDesk";
/// Must equal PRODUCT_BUNDLE_IDENTIFIER in flutter/macos/Runner/Configs/AppInfo.xcconfig.
#[cfg(feature = "flutter")]
pub const BUNDLE_ID: &str = "com.olbel.desk";
/// The version of this brand's releases: the upstream version, a dash, and our own count. Raise it
/// for every package handed out, the update check compares it.
#[cfg(feature = "flutter")]
pub const RELEASE: &str = "1.5.5-11";
/// Shown to people.
pub const DISPLAY_NAME: &str = "olbel Desk";
/// Shown on a controlled computer in privacy mode unless its owner sets another text.
#[cfg(target_os = "macos")]
pub const PRIVACY_NOTICE: &str = "此电脑正在被远程控制\n请勿操作，结束后会自动恢复";
/// Must match the `com.olbel` prefix in src/platform/privileges_scripts and src/platform/macos.rs.
pub const ORG: &str = "com.olbel";
/// The server is not part of the source: build.rs reads it from the environment or from the
/// untracked `brand.local.env` (see `brand.example.env`). Release builds refuse to compile
/// without it. The key is the content of `id_ed25519.pub` on the server.
pub const RENDEZVOUS_SERVER: &str = env!("OLBEL_SERVER");
pub const SERVER_PUB_KEY: &str = env!("OLBEL_SERVER_PUB_KEY");
/// "Y": reach the server through its HTTPS reverse proxy (wss on port 443) by default. Needs a
/// domain, and sends every session through the relay.
const WEBSOCKET: &str = env!("OLBEL_WEBSOCKET");

#[cfg(not(debug_assertions))]
const _: () = assert!(
    !RENDEZVOUS_SERVER.is_empty() && !SERVER_PUB_KEY.is_empty(),
    "set OLBEL_SERVER and OLBEL_SERVER_PUB_KEY, see brand.example.env"
);

/// Must run before anything loads `Config`: config paths are derived from ORG and APP_NAME.
pub fn apply() {
    *config::ORG.write().unwrap() = ORG.to_owned();
    *config::APP_NAME.write().unwrap() = APP_NAME.to_owned();
    *config::PROD_RENDEZVOUS_SERVER.write().unwrap() = RENDEZVOUS_SERVER.to_owned();
    // The open source server has no account API, so hide login, address book sync and groups.
    config::HARD_SETTINGS
        .write()
        .unwrap()
        .insert("disable-account".to_owned(), "Y".to_owned());
    // Fit the remote screen into the window. At the upstream default, original size, a larger
    // screen scrolls along with the mouse, which reads as "I cannot click anything".
    let mut display_defaults = config::DEFAULT_DISPLAY_SETTINGS
        .write()
        .unwrap_or_else(|e| e.into_inner());
    display_defaults.insert("view_style".to_owned(), "adaptive".to_owned());
    // Default to scrollbar instead of scrollauto so zooming or Original mode never slides the
    // viewport unexpectedly under the cursor while aiming to click.
    display_defaults.insert("scroll_style".to_owned(), "scrollbar".to_owned());
    drop(display_defaults);
    // Our own texts are Chinese. Without this the rest follows the system and mixes in English.
    config::DEFAULT_LOCAL_SETTINGS
        .write()
        .unwrap_or_else(|e| e.into_inner())
        .insert("lang".to_owned(), "zh-cn".to_owned());
    {
        let mut defaults = config::DEFAULT_SETTINGS
            .write()
            .unwrap_or_else(|e| e.into_inner());
        defaults.insert("allow-multi-edge-toolbar-dock".to_owned(), "Y".to_owned());
        if WEBSOCKET == "Y" {
            defaults.insert("allow-websocket".to_owned(), "Y".to_owned());
            // hbb_common picks wss over ws only when the API server is https.
            defaults.insert("api-server".to_owned(), api_placeholder());
        }
    }
}

fn api_placeholder() -> String {
    format!("https://{RENDEZVOUS_SERVER}")
}

/// Our server has no account API: requests to it would only fail.
pub fn has_no_api(server: &str) -> bool {
    server == RENDEZVOUS_SERVER || server == api_placeholder()
}

pub fn display_name() -> String {
    let name = crate::get_app_name();
    if name == APP_NAME {
        DISPLAY_NAME.to_owned()
    } else {
        name
    }
}
