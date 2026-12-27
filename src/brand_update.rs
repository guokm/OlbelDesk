//! Update check for olbel Desk builds.
//!
//! The upstream updater trusts RustDesk's own key and releases, and stays off for this brand. This
//! one trusts only what was given at build time: OLBEL_UPDATE_URL, a JSON document on https, and
//! OLBEL_UPDATE_PUB_KEY, the ed25519 key its detached signature (`<url>.sig`) must match. Without
//! both nothing is requested. See docs/update.md.
//!
//! Nothing happens without the user: a download starts on their click, and a verified package is
//! only opened, never installed.
use hbb_common::{
    anyhow::{anyhow, Context},
    bail,
    base64::{engine::general_purpose::STANDARD, Engine as _},
    get_version_number, log,
    sodiumoxide::crypto::sign::{verify_detached, PublicKey, Signature},
    ResultType,
};
use serde_derive::{Deserialize, Serialize};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::{
    fs::File,
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
    time::{Duration, Instant},
};

const URL: &str = env!("OLBEL_UPDATE_URL");
const PUB_KEY: &str = env!("OLBEL_UPDATE_PUB_KEY");
/// Signed along with the document, so that a signature made for something else is worthless here.
const CONTEXT: &[u8] = b"olbel Desk update v1\n";
const MAX_DOCUMENT: u64 = 64 << 10;
const MAX_PACKAGE: u64 = 1 << 30;
const TIMEOUT: Duration = Duration::from_secs(15);
const DOWNLOAD_TIMEOUT: Duration = Duration::from_secs(60 * 60);
const EVENT: &str = "olbel_update";

#[derive(Deserialize, Serialize, Clone, Debug, PartialEq)]
struct Package {
    platform: String,
    arch: String,
    url: String,
    size: u64,
    sha256: String,
}

#[derive(Deserialize, Serialize, Clone, Debug, PartialEq)]
struct Release {
    schema: u32,
    app: String,
    version: String,
    published_at: String,
    #[serde(default)]
    notes: String,
    packages: Vec<Package>,
}

static OFFERED: Mutex<Option<Release>> = Mutex::new(None);
static BUSY: AtomicBool = AtomicBool::new(false);
static CANCEL: AtomicBool = AtomicBool::new(false);

struct Working;

impl Working {
    fn start() -> Option<Self> {
        (!BUSY.swap(true, Ordering::SeqCst)).then_some(Self)
    }
}

impl Drop for Working {
    fn drop(&mut self) {
        BUSY.store(false, Ordering::SeqCst);
    }
}

pub fn is_configured() -> bool {
    URL.starts_with("https://") && key().is_ok()
}

fn key() -> ResultType<PublicKey> {
    let bytes = STANDARD.decode(PUB_KEY)?;
    PublicKey::from_slice(&bytes).ok_or_else(|| anyhow!("the update key is not an ed25519 key"))
}

/// `check`, `download` or `cancel`. Results arrive as events.
pub fn run(command: &str) {
    if command == "cancel" {
        CANCEL.store(true, Ordering::SeqCst);
        return;
    }
    let command = command.to_owned();
    std::thread::spawn(move || {
        let Some(_working) = Working::start() else {
            return;
        };
        let result = match command.as_str() {
            "check" => check(),
            "download" => download_and_open(),
            _ => return,
        };
        if let Err(e) = result {
            log::error!("update {command}: {e:#}");
            push(json!({"state": "error", "step": command, "error": format!("{e:#}")}));
        }
    });
}

fn push(mut event: serde_json::Value) {
    event["name"] = json!(EVENT);
    crate::flutter::push_global_event(crate::flutter::APP_TYPE_MAIN, event.to_string());
}

fn check() -> ResultType<()> {
    if !is_configured() {
        push(json!({"state": "unconfigured"}));
        return Ok(());
    }
    let document = get(URL, MAX_DOCUMENT)?;
    let signature = get(&format!("{URL}.sig"), 1024)?;
    let release = verify(&document, &signature, &key()?)?;
    let newer = is_newer(&release.version, crate::brand::RELEASE);
    push(json!({
        "state": if newer { "available" } else { "latest" },
        "version": release.version,
        "published_at": release.published_at,
        "notes": release.notes,
        "size": package_for_us(&release).map(|p| p.size),
    }));
    *OFFERED.lock().unwrap() = newer.then_some(release);
    Ok(())
}

fn is_newer(offered: &str, current: &str) -> bool {
    // Apart, as get_version_number gives 1.5.5-10 and 1.5.6 the same number.
    let parts = |v: &str| {
        let (version, count) = v.split_once('-').unwrap_or((v, "0"));
        (get_version_number(version), count.parse::<u32>().unwrap_or(0))
    };
    parts(offered) > parts(current)
}

fn get(url: &str, limit: u64) -> ResultType<Vec<u8>> {
    let client = crate::hbbs_http::create_http_client_with_url_strict(url)?;
    let response = client.get(url).timeout(TIMEOUT).send()?;
    if !response.status().is_success() {
        bail!("HTTP {}", response.status().as_u16());
    }
    let mut bytes = Vec::new();
    response.take(limit + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > limit {
        bail!("the answer is too large");
    }
    Ok(bytes)
}

fn verify(document: &[u8], signature: &[u8], key: &PublicKey) -> ResultType<Release> {
    let signature = STANDARD
        .decode(std::str::from_utf8(signature)?.trim())
        .context("bad signature")?;
    let signature = Signature::from_bytes(&signature).map_err(|_| anyhow!("bad signature"))?;
    if !verify_detached(&signature, &[CONTEXT, document].concat(), key) {
        bail!("the signature does not match");
    }
    let release: Release = serde_json::from_slice(document).context("bad document")?;
    if release.schema != 1 || release.app != crate::brand::BUNDLE_ID {
        bail!("the document is for another application");
    }
    for p in &release.packages {
        let url = url::Url::parse(&p.url)?;
        if url.scheme() != "https" || !url.username().is_empty() || url.password().is_some() {
            bail!("bad package address");
        }
        if p.size == 0 || p.size > MAX_PACKAGE {
            bail!("bad package size");
        }
        if p.sha256.len() != 64 || !p.sha256.bytes().all(|b| b.is_ascii_hexdigit()) {
            bail!("bad package checksum");
        }
    }
    Ok(release)
}

fn package_for_us(release: &Release) -> Option<&Package> {
    let arch = match std::env::consts::ARCH {
        "aarch64" => "arm64",
        other => other,
    };
    release
        .packages
        .iter()
        .find(|p| p.platform == std::env::consts::OS && p.arch == arch)
}

fn download_and_open() -> ResultType<()> {
    // Only macOS builds are signed so far, and an unverified package must not be opened.
    if !cfg!(target_os = "macos") {
        bail!("not supported on this system");
    }
    let release = OFFERED.lock().unwrap().clone();
    let release = release.ok_or_else(|| anyhow!("check for an update first"))?;
    let package =
        package_for_us(&release).ok_or_else(|| anyhow!("no package for this computer"))?;
    CANCEL.store(false, Ordering::SeqCst);
    let dir = hbb_common::config::Config::path("updates");
    std::fs::create_dir_all(&dir)?;
    // Our own fixed names: nothing from the document becomes part of a path.
    let file = dir.join(format!("OlbelDesk-{}.dmg", get_version_number(&release.version)));
    let partial = file.with_extension("part");
    if !matches(&file, package) {
        for old in std::fs::read_dir(&dir)?.flatten() {
            std::fs::remove_file(old.path()).ok();
        }
        let done = download(package, &partial);
        if done.is_err() {
            std::fs::remove_file(&partial).ok();
        }
        if !done? {
            push(json!({"state": "cancelled"}));
            return Ok(());
        }
        std::fs::rename(&partial, &file)?;
    }
    push(json!({"state": "verifying"}));
    #[cfg(target_os = "macos")]
    {
        if let Err(e) = macos::requirement_of_running_app()
            .and_then(|requirement| macos::verify_package(&file, &requirement)) {
            std::fs::remove_file(&file).ok();
            return Err(e);
        }
        std::process::Command::new("/usr/bin/open")
            .arg(&file)
            .status()?;
    }
    push(json!({"state": "opened", "path": file.to_string_lossy()}));
    Ok(())
}

fn matches(file: &Path, package: &Package) -> bool {
    let check = || -> ResultType<bool> {
        let mut f = File::open(file)?;
        let mut hash = Sha256::new();
        std::io::copy(&mut f, &mut hash)?;
        Ok(f.metadata()?.len() == package.size
            && hex(&hash.finalize()).eq_ignore_ascii_case(&package.sha256))
    };
    check().unwrap_or(false)
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// False when cancelled.
fn download(package: &Package, to: &PathBuf) -> ResultType<bool> {
    let client = crate::hbbs_http::create_http_client_with_url_strict(&package.url)?;
    let mut response = client
        .get(&package.url)
        .timeout(DOWNLOAD_TIMEOUT)
        .send()?;
    if !response.status().is_success() {
        bail!("HTTP {}", response.status().as_u16());
    }
    let mut out = File::create(to)?;
    copy_verified(&mut response, &mut out, package, |received| {
        push(json!({"state": "downloading", "received": received, "size": package.size}));
        !CANCEL.load(Ordering::SeqCst)
    })
}

/// Copies exactly the promised bytes. `progress` returns false to stop.
fn copy_verified(
    from: &mut impl Read,
    to: &mut impl Write,
    package: &Package,
    mut progress: impl FnMut(u64) -> bool,
) -> ResultType<bool> {
    let mut hash = Sha256::new();
    let mut received = 0u64;
    let mut buf = vec![0u8; 128 << 10];
    let mut last: Option<Instant> = None;
    loop {
        if last.map_or(true, |t| t.elapsed() > Duration::from_millis(300)) {
            last = Some(Instant::now());
            if !progress(received) {
                return Ok(false);
            }
        }
        let n = from.read(&mut buf)?;
        if n == 0 {
            break;
        }
        received += n as u64;
        if received > package.size {
            bail!("the package is larger than announced");
        }
        hash.update(&buf[..n]);
        to.write_all(&buf[..n])?;
    }
    to.flush()?;
    if received != package.size {
        bail!("the download is incomplete");
    }
    if !hex(&hash.finalize()).eq_ignore_ascii_case(&package.sha256) {
        bail!("the checksum does not match");
    }
    Ok(true)
}

#[cfg(target_os = "macos")]
mod macos {
    use super::*;
    use std::process::Command;

    /// The app in the package must be signed by the certificate that signed the running one, and
    /// carry the same bundle id.
    pub fn verify_package(dmg: &Path, requirement: &str) -> ResultType<()> {
        let mount = std::env::temp_dir().join(format!("olbel-update-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&mount)?;
        let result = (|| {
            let status = Command::new("/usr/bin/hdiutil")
                .args(["attach", "-readonly", "-nobrowse", "-noautoopen", "-quiet"])
                .arg("-mountpoint")
                .arg(&mount)
                .arg(dmg)
                .status()?;
            if !status.success() {
                bail!("the package cannot be opened");
            }
            let app = mount.join(format!("{}.app", crate::get_app_name()));
            let result = satisfies(&app, requirement);
            Command::new("/usr/bin/hdiutil")
                .args(["detach", "-force", "-quiet"])
                .arg(&mount)
                .status()
                .ok();
            result
        })();
        std::fs::remove_dir(&mount).ok();
        result
    }

    pub fn requirement_of_running_app() -> ResultType<String> {
        let exe = std::env::current_exe()?;
        let app = exe
            .ancestors()
            .find(|p| p.extension().is_some_and(|e| e == "app"))
            .ok_or_else(|| anyhow!("not running from an application"))?;
        requirement_of(app)
    }

    pub fn requirement_of(app: &Path) -> ResultType<String> {
        let out = Command::new("/usr/bin/codesign")
            .args(["-d", "-r-"])
            .arg(app)
            .output()?;
        let text = String::from_utf8_lossy(&out.stdout).into_owned();
        let requirement = text
            .lines()
            .find_map(|l| l.split_once("designated => ").map(|(_, r)| r.trim().to_owned()))
            .ok_or_else(|| anyhow!("this application is not signed"))?;
        // An ad-hoc signature only names this very build, so no update could match it.
        if !requirement.contains("identifier ") || !requirement.contains("certificate ") {
            bail!("this application is not signed with a certificate");
        }
        Ok(requirement)
    }

    pub fn satisfies(app: &Path, requirement: &str) -> ResultType<()> {
        let out = Command::new("/usr/bin/codesign")
            .args(["--verify", "--deep", "--strict"])
            .arg(format!("-R={requirement}"))
            .arg(app)
            .output()?;
        if !out.status.success() {
            bail!(
                "the application in the package is not signed by us: {}",
                String::from_utf8_lossy(&out.stderr).trim()
            );
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::sodiumoxide::crypto::sign::{gen_keypair, sign_detached, SecretKey};

    fn release() -> Release {
        Release {
            schema: 1,
            app: "com.olbel.desk".into(),
            version: "1.5.6".into(),
            published_at: "2026-12-26".into(),
            notes: "说明".into(),
            packages: vec![Package {
                platform: "macos".into(),
                arch: "arm64".into(),
                url: "https://example.com/a.dmg".into(),
                size: 3,
                sha256: hex(&Sha256::digest(b"abc")),
            }],
        }
    }

    fn signed(release: &Release, key: &SecretKey) -> (Vec<u8>, String) {
        let doc = serde_json::to_vec(release).unwrap();
        let sig = sign_detached(&[CONTEXT, &doc].concat(), key);
        (doc, STANDARD.encode(sig.to_bytes()))
    }

    #[test]
    fn accepts_only_our_signature_over_these_bytes() {
        let (public, secret) = gen_keypair();
        let (mut doc, sig) = signed(&release(), &secret);
        assert_eq!(verify(&doc, sig.as_bytes(), &public).unwrap(), release());
        assert!(verify(&doc, sig.as_bytes(), &gen_keypair().0).is_err());
        assert!(verify(&doc, b"", &public).is_err());
        assert!(verify(&doc, b"bm90IGEgc2lnbmF0dXJl", &public).is_err());
        let without_context = sign_detached(&doc, &secret);
        let without_context = STANDARD.encode(without_context.to_bytes());
        assert!(verify(&doc, without_context.as_bytes(), &public).is_err());
        doc.push(b' ');
        assert!(verify(&doc, sig.as_bytes(), &public).is_err());
    }

    #[test]
    fn rejects_signed_but_wrong_documents() {
        let (public, secret) = gen_keypair();
        let changes: [fn(&mut Release); 6] = [
            |r| r.app = "com.other".into(),
            |r| r.schema = 2,
            |r| r.packages[0].url = "http://example.com/a.dmg".into(),
            |r| r.packages[0].url = "file:///etc/passwd".into(),
            |r| r.packages[0].size = MAX_PACKAGE + 1,
            |r| r.packages[0].sha256 = "00".into(),
        ];
        for change in changes {
            let mut r = release();
            change(&mut r);
            let (doc, sig) = signed(&r, &secret);
            assert!(verify(&doc, sig.as_bytes(), &public).is_err(), "{r:?}");
        }
    }

    #[test]
    fn offers_newer_versions_only() {
        assert!(is_newer("1.5.6", "1.5.5-4"));
        assert!(is_newer("1.5.5-5", "1.5.5-4"));
        assert!(is_newer("1.5.5-10", "1.5.5-9"));
        assert!(is_newer("1.5.6", "1.5.5-10"));
        assert!(!is_newer("1.5.5-10", "1.5.6"));
        assert!(!is_newer("1.5.5-4", "1.5.5-4"));
        assert!(!is_newer("1.5.5", "1.5.5-4"));
        assert!(!is_newer("1.4.9", "1.5.5-4"));
    }

    #[test]
    fn download_must_be_complete_and_unchanged() {
        let p = release().packages.remove(0);
        let copy = |data: &[u8]| {
            let mut out = vec![];
            copy_verified(&mut &data[..], &mut out, &p, |_| true).map(|ok| (ok, out))
        };
        assert_eq!(copy(b"abc").unwrap(), (true, b"abc".to_vec()));
        for bad in [&b"ab"[..], b"abd", b"abcd", b""] {
            assert!(copy(bad).is_err());
        }
        let mut out = vec![];
        assert!(!copy_verified(&mut &b"abc"[..], &mut out, &p, |_| false).unwrap());
    }

    /// Checks what res/brand/sign_update.swift and build_mac.sh really produce. OLBEL_TEST_RELEASE
    /// is a directory with desktop-update.json, its .sig, pub-key.txt, new.dmg, and other.dmg, a
    /// package signed by somebody else.
    #[cfg(target_os = "macos")]
    #[test]
    #[ignore = "needs OLBEL_TEST_RELEASE"]
    fn accepts_a_real_release_and_no_other() {
        crate::brand::apply();
        let dir = PathBuf::from(std::env::var("OLBEL_TEST_RELEASE").unwrap());
        let read = |name: &str| std::fs::read(dir.join(name)).unwrap();
        let key = STANDARD
            .decode(String::from_utf8(read("pub-key.txt")).unwrap().trim())
            .unwrap();
        let key = PublicKey::from_slice(&key).unwrap();
        let document = read("desktop-update.json");
        let release = verify(&document, &read("desktop-update.json.sig"), &key).unwrap();
        let package = package_for_us(&release).unwrap();
        let dmg = dir.join("new.dmg");
        assert!(matches(&dmg, package));
        assert!(!matches(&dir.join("other.dmg"), package));
        let app = std::env::var("OLBEL_TEST_APP").unwrap();
        let ours = macos::requirement_of(Path::new(&app)).unwrap();
        macos::verify_package(&dmg, &ours).unwrap();
        let err = macos::verify_package(&dir.join("other.dmg"), &ours).unwrap_err();
        assert!(err.to_string().contains("not signed by us"), "{err}");
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn refuses_apps_that_are_not_signed_by_the_same_certificate() {
        let calculator = Path::new("/System/Applications/Calculator.app");
        let textedit = Path::new("/System/Applications/TextEdit.app");
        assert!(macos::satisfies(calculator, "identifier \"com.apple.calculator\"").is_ok());
        assert!(macos::satisfies(textedit, "identifier \"com.apple.calculator\"").is_err());
        assert!(macos::satisfies(
            calculator,
            "identifier \"com.apple.calculator\" and certificate leaf = H\"0000000000000000000000000000000000000000\""
        )
        .is_err());
        assert!(macos::requirement_of(Path::new("/nonexistent.app")).is_err());
    }
}
