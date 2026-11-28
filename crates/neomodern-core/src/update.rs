//! "A new version is available" check and verified in-app downloader against
//! the project's GitHub releases.
//!
//! Supported in-app update targets:
//! - Windows x64: `NeoModern_*_x64-setup.exe` (NSIS installer)
//! - Linux x86_64 AppImage (when `$APPIMAGE` is set): `NeoModern-*-linux-x86_64.AppImage`
//! - Android arm64: `NeoModern-*-android-arm64.apk` (release-signed; skips `-testkey`)
//!
//! Every downloaded artifact is verified against the release's `SHA256SUMS.txt`
//! before being exposed to the platform installer.

use crate::net::{Feature, NetPolicy};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use std::time::Duration;

const LATEST_URL: &str = "https://api.github.com/repos/r0madeus/neomodern/releases/latest";
/// Only release pages of this project may be opened from the app.
pub const RELEASES_PREFIX: &str = "https://github.com/r0madeus/neomodern/releases/";
/// Release files are only downloaded from here.
const DOWNLOAD_PREFIX: &str = "https://github.com/r0madeus/neomodern/releases/download/";
/// Unified checksum list uploaded by the release workflow.
const UNIFIED_SUMS: &str = "SHA256SUMS.txt";
/// Legacy/per-platform checksum lists accepted as fallback.
const APK_SUMS: &str = "SHA256SUMS-android.txt";
const WINDOWS_SUMS: &str = "SHA256SUMS-windows.txt";
const LINUX_SUMS: &str = "SHA256SUMS-linux.txt";

#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UpdateInfo {
    /// Version of the latest release, without the leading `v`.
    pub version: String,
    /// Release page.
    pub url: String,
    /// This copy can download and install it from inside the app (see `can_install`).
    pub installable: bool,
}

/// Progress of an in-app update download.
#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct DownloadProgress {
    pub received: u64,
    pub total: Option<u64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum PlatformTarget {
    WindowsX64,
    LinuxAppImage,
    AndroidArm64,
}

impl PlatformTarget {
    fn current() -> Option<Self> {
        if cfg!(target_os = "android") && std::env::consts::ARCH == "aarch64" {
            return Some(Self::AndroidArm64);
        }
        if cfg!(target_os = "windows") && std::env::consts::ARCH == "x86_64" {
            return Some(Self::WindowsX64);
        }
        if cfg!(target_os = "linux")
            && std::env::consts::ARCH == "x86_64"
            && std::env::var_os("APPIMAGE").is_some_and(|v| !v.is_empty())
        {
            return Some(Self::LinuxAppImage);
        }
        None
    }

    fn matches_asset(self, name: &str) -> bool {
        match self {
            Self::WindowsX64 => name.starts_with("NeoModern") && name.ends_with("-setup.exe"),
            Self::LinuxAppImage => name.starts_with("NeoModern") && name.ends_with(".AppImage"),
            // A `-testkey.apk` is skipped: it is signed with a throwaway key
            // and cannot be installed over the release-signed app.
            Self::AndroidArm64 => {
                name.starts_with("NeoModern-") && name.ends_with("-android-arm64.apk")
            }
        }
    }

    fn fallback_sums_name(self) -> &'static str {
        match self {
            Self::WindowsX64 => WINDOWS_SUMS,
            Self::LinuxAppImage => LINUX_SUMS,
            Self::AndroidArm64 => APK_SUMS,
        }
    }

    fn missing_asset_message(self) -> &'static str {
        match self {
            Self::WindowsX64 => "This release has no Windows installer.",
            Self::LinuxAppImage => "This release has no Linux AppImage.",
            Self::AndroidArm64 => "This release has no APK for this phone.",
        }
    }
}

#[derive(Deserialize)]
struct Release {
    tag_name: String,
    html_url: String,
    #[serde(default)]
    draft: bool,
    #[serde(default)]
    prerelease: bool,
    #[serde(default)]
    assets: Vec<Asset>,
}

#[derive(Deserialize, Clone)]
struct Asset {
    name: String,
    browser_download_url: String,
}

/// Picks the release artifact and its checksum list for `target`.
fn pick_asset_for(assets: &[Asset], target: PlatformTarget) -> Option<(Asset, Asset)> {
    pick_asset_for_prefix(assets, target, DOWNLOAD_PREFIX)
}

fn pick_asset_for_prefix(
    assets: &[Asset],
    target: PlatformTarget,
    allowed_prefix: &str,
) -> Option<(Asset, Asset)> {
    let ok = |a: &&Asset| a.browser_download_url.starts_with(allowed_prefix);
    let artifact = assets
        .iter()
        .filter(ok)
        .find(|a| target.matches_asset(&a.name))?;
    let sums = assets
        .iter()
        .filter(ok)
        .find(|a| a.name == UNIFIED_SUMS)
        .or_else(|| {
            let fallback = target.fallback_sums_name();
            assets.iter().filter(ok).find(|a| a.name == fallback)
        })?;
    Some((artifact.clone(), sums.clone()))
}

/// The SHA-256 listed for `name` in a `sha256sum` list.
fn checksum_for(list: &str, name: &str) -> Option<String> {
    list.lines().find_map(|line| {
        let mut parts = line.split_whitespace();
        let hash = parts.next()?;
        let file = parts.next()?.trim_start_matches('*');
        (file == name && hash.len() == 64 && hash.bytes().all(|b| b.is_ascii_hexdigit()))
            .then(|| hash.to_ascii_lowercase())
    })
}

/// Whether this copy can download and install `release` from inside the app.
fn can_install(release: &Release) -> bool {
    PlatformTarget::current()
        .is_some_and(|target| pick_asset_for(&release.assets, target).is_some())
}

/// Whether `release` has finished uploading the files needed for this
/// platform. A release created manually on GitHub before CI finishes has no
/// assets at first; waiting prevents caching `installable: false` mid-build.
fn is_release_complete(release: &Release) -> bool {
    if release.assets.is_empty() {
        return false;
    }
    if let Some(target) = PlatformTarget::current() {
        return pick_asset_for(&release.assets, target).is_some();
    }
    true
}

fn client(timeout: Duration) -> Result<reqwest::Client, reqwest::Error> {
    crate::net::client_builder()
        .user_agent(concat!("NeoModern/", env!("CARGO_PKG_VERSION")))
        .connect_timeout(Duration::from_secs(10))
        .read_timeout(Duration::from_secs(60))
        .timeout(timeout)
        .build()
}

/// `x.y.z` (a leading `v`, missing parts and a `-suffix` are allowed) as
/// numbers; `None` if it is not a version.
fn parse(version: &str) -> Option<[u64; 3]> {
    let core = version.trim().trim_start_matches('v');
    let core = core.split(['-', '+']).next()?;
    let mut out = [0u64; 3];
    let mut parts = core.split('.');
    for slot in out.iter_mut() {
        match parts.next() {
            Some(p) => *slot = p.parse().ok()?,
            None => break,
        }
    }
    if parts.next().is_some() {
        return None;
    }
    Some(out)
}

/// Whether `latest` is a newer version than `current`.
pub fn is_newer(latest: &str, current: &str) -> bool {
    match (parse(latest), parse(current)) {
        (Some(l), Some(c)) => l > c,
        _ => false,
    }
}

/// The latest release if it is newer than `current`.
pub async fn check(current: &str, policy: &NetPolicy) -> Result<Option<UpdateInfo>, String> {
    check_at(LATEST_URL, current, policy).await
}

/// [`check`] against another address (tests).
async fn check_at(
    url: &str,
    current: &str,
    policy: &NetPolicy,
) -> Result<Option<UpdateInfo>, String> {
    policy.require(Feature::Updates).map_err(str::to_owned)?;
    fetch_release(url, current).await.map_err(|e| e.to_string())
}

async fn fetch_release(url: &str, current: &str) -> Result<Option<UpdateInfo>, reqwest::Error> {
    Ok(newer_release(url, current).await?.map(|r| UpdateInfo {
        version: r.tag_name.trim_start_matches('v').to_string(),
        installable: can_install(&r),
        url: r.html_url,
    }))
}

/// The latest release when it is newer than `current`.
async fn newer_release(url: &str, current: &str) -> Result<Option<Release>, reqwest::Error> {
    let release: Release = client(Duration::from_secs(10))?
        .get(url)
        .header("Accept", "application/vnd.github+json")
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?;
    if release.draft
        || release.prerelease
        || !release.html_url.starts_with(RELEASES_PREFIX)
        || !is_newer(&release.tag_name, current)
        || !is_release_complete(&release)
    {
        return Ok(None);
    }
    Ok(Some(release))
}

/// Downloads the newer release's installer/artifact for the current platform
/// into `dir`, verifies it against the release's SHA-256 list, and returns
/// its path. Needs the updates switch; turning it off stops the download.
pub async fn download_update(
    current: &str,
    policy: &NetPolicy,
    dir: &Path,
    progress: &(dyn Fn(DownloadProgress) + Sync),
) -> Result<PathBuf, String> {
    let target = PlatformTarget::current().ok_or_else(|| {
        "In-app updates are not supported for this installation; download from the release page."
            .to_owned()
    })?;
    download_for_target_at(
        LATEST_URL,
        DOWNLOAD_PREFIX,
        target,
        current,
        policy,
        dir,
        progress,
    )
    .await
}

/// Downloads the APK of the newer release into `dir`, checks it against the
/// release's SHA-256 list and returns its path.
pub async fn download_apk(
    current: &str,
    policy: &NetPolicy,
    dir: &Path,
    progress: &(dyn Fn(DownloadProgress) + Sync),
) -> Result<PathBuf, String> {
    download_for_target_at(
        LATEST_URL,
        DOWNLOAD_PREFIX,
        PlatformTarget::AndroidArm64,
        current,
        policy,
        dir,
        progress,
    )
    .await
}

async fn download_for_target_at(
    url: &str,
    allowed_download_prefix: &str,
    target: PlatformTarget,
    current: &str,
    policy: &NetPolicy,
    dir: &Path,
    progress: &(dyn Fn(DownloadProgress) + Sync),
) -> Result<PathBuf, String> {
    let gate = || policy.require(Feature::Updates).map_err(str::to_owned);
    gate()?;
    let release = newer_release(url, current)
        .await
        .map_err(|e| e.to_string())?
        .ok_or("NeoModern is up to date.")?;
    let (artifact, sums) = pick_asset_for_prefix(&release.assets, target, allowed_download_prefix)
        .ok_or_else(|| target.missing_asset_message().to_owned())?;
    let http = client(Duration::from_secs(15 * 60)).map_err(|e| e.to_string())?;

    gate()?;
    let list = http
        .get(&sums.browser_download_url)
        .send()
        .await
        .and_then(reqwest::Response::error_for_status)
        .map_err(|e| e.to_string())?
        .text()
        .await
        .map_err(|e| e.to_string())?;
    let expected = checksum_for(&list, &artifact.name)
        .ok_or_else(|| format!("{} is not in {}", artifact.name, sums.name))?;

    std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let safe_name = Path::new(&artifact.name)
        .file_name()
        .and_then(|s| s.to_str())
        .ok_or("Invalid release asset filename.")?;
    let target_path = dir.join(safe_name);
    let partial_path = dir.join(format!("{safe_name}.part"));
    let result = async {
        gate()?;
        let mut resp = http
            .get(&artifact.browser_download_url)
            .send()
            .await
            .and_then(reqwest::Response::error_for_status)
            .map_err(|e| e.to_string())?;
        let total = resp.content_length();
        let mut file = std::fs::File::create(&partial_path).map_err(|e| e.to_string())?;
        let mut hasher = Sha256::new();
        let mut received = 0u64;
        let mut last = std::time::Instant::now();
        while let Some(chunk) = resp.chunk().await.map_err(|e| e.to_string())? {
            gate()?;
            std::io::Write::write_all(&mut file, &chunk).map_err(|e| e.to_string())?;
            hasher.update(&chunk);
            received += chunk.len() as u64;
            if last.elapsed() >= Duration::from_millis(250) {
                last = std::time::Instant::now();
                progress(DownloadProgress { received, total });
            }
        }
        progress(DownloadProgress { received, total });
        drop(file);
        let actual: String = hasher
            .finalize()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        if actual != expected {
            return Err("The download is damaged (checksum mismatch). Try again.".to_owned());
        }
        #[cfg(unix)]
        if target == PlatformTarget::LinuxAppImage {
            use std::os::unix::fs::PermissionsExt;
            let perms = std::fs::Permissions::from_mode(0o755);
            std::fs::set_permissions(&partial_path, perms).map_err(|e| e.to_string())?;
        }
        std::fs::rename(&partial_path, &target_path).map_err(|e| e.to_string())?;
        Ok(target_path.clone())
    }
    .await;
    if result.is_err() {
        let _ = std::fs::remove_file(&partial_path);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compares_versions() {
        assert!(is_newer("v0.4", "0.3.0"));
        assert!(is_newer("v0.3.1", "0.3.0"));
        assert!(is_newer("1.0.0", "0.9.9"));
        assert!(is_newer("v0.10.0", "0.9.0"));
        assert!(!is_newer("v0.3", "0.3.0"));
        assert!(!is_newer("v0.2.9", "0.3.0"));
        assert!(!is_newer("v0.4.0-beta", "0.4.0"));
    }

    #[test]
    fn rejects_non_versions() {
        assert!(!is_newer("nightly", "0.3.0"));
        assert!(!is_newer("v1.2.3.4", "0.3.0"));
        assert!(!is_newer("v1.0", "dev"));
    }

    /// A one-shot HTTP server that counts the requests it receives.
    fn serve(body: &'static str) -> (String, std::sync::Arc<std::sync::atomic::AtomicUsize>) {
        use std::io::{Read, Write};
        use std::sync::atomic::{AtomicUsize, Ordering};
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/latest", listener.local_addr().unwrap());
        let count = std::sync::Arc::new(AtomicUsize::new(0));
        let seen = std::sync::Arc::clone(&count);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { break };
                let mut buf = [0u8; 2048];
                let _ = stream.read(&mut buf);
                seen.fetch_add(1, Ordering::SeqCst);
                let reply = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(reply.as_bytes());
            }
        });
        (url, count)
    }

    #[test]
    fn update_check_is_refused_without_a_request_when_off() {
        use std::sync::atomic::Ordering;
        let (url, count) = serve(
            r#"{"tag_name":"v99.0.0","html_url":"https://github.com/r0madeus/neomodern/releases/tag/v99.0.0","assets":[{"name":"NeoModern_99.0.0_x64-setup.exe","browser_download_url":"https://github.com/r0madeus/neomodern/releases/download/v99.0.0/NeoModern_99.0.0_x64-setup.exe"},{"name":"NeoModern_99.0.0_amd64.AppImage","browser_download_url":"https://github.com/r0madeus/neomodern/releases/download/v99.0.0/NeoModern_99.0.0_amd64.AppImage"},{"name":"latest.json","browser_download_url":"https://github.com/r0madeus/neomodern/releases/download/v99.0.0/latest.json"}]}"#,
        );
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let policy = NetPolicy::default();

        // Offline mode, and the updates switch alone: error, no request.
        policy.set_offline(true);
        let err = rt.block_on(check_at(&url, "0.1.0", &policy)).unwrap_err();
        assert_eq!(err, "disabled in Settings");
        policy.set_offline(false);
        policy.set_feature(Feature::Updates, false);
        let err = rt.block_on(check_at(&url, "0.1.0", &policy)).unwrap_err();
        assert_eq!(err, "disabled in Settings");
        assert_eq!(count.load(Ordering::SeqCst), 0);

        // Other switches off does not stop updates.
        policy.set_feature(Feature::Updates, true);
        for f in [Feature::Lyrics, Feature::Online, Feature::Metadata] {
            policy.set_feature(f, false);
        }
        let found = rt
            .block_on(check_at(&url, "0.1.0", &policy))
            .unwrap()
            .expect("newer release");
        assert_eq!(found.version, "99.0.0");
        assert_eq!(count.load(Ordering::SeqCst), 1);
    }

    fn asset(name: &str, url: &str) -> Asset {
        Asset {
            name: name.into(),
            browser_download_url: url.into(),
        }
    }

    #[test]
    fn skips_incomplete_releases_without_assets_or_checksums() {
        let base = "https://github.com/r0madeus/neomodern/releases/download/v1.0.0/";
        let empty = Release {
            tag_name: "v1.0.0".into(),
            html_url: "https://github.com/r0madeus/neomodern/releases/tag/v1.0.0".into(),
            draft: false,
            prerelease: false,
            assets: Vec::new(),
        };
        assert!(!is_release_complete(&empty));

        if cfg!(target_os = "windows") {
            let without_sums = Release {
                tag_name: "v1.0.0".into(),
                html_url: "https://github.com/r0madeus/neomodern/releases/tag/v1.0.0".into(),
                draft: false,
                prerelease: false,
                assets: vec![asset(
                    "NeoModern_1.0.0_x64-setup.exe",
                    &format!("{base}a.exe"),
                )],
            };
            assert!(!is_release_complete(&without_sums));
            assert!(!can_install(&without_sums));

            let complete = Release {
                tag_name: "v1.0.0".into(),
                html_url: "https://github.com/r0madeus/neomodern/releases/tag/v1.0.0".into(),
                draft: false,
                prerelease: false,
                assets: vec![
                    asset("NeoModern_1.0.0_x64-setup.exe", &format!("{base}a.exe")),
                    asset("SHA256SUMS.txt", &format!("{base}SHA256SUMS.txt")),
                ],
            };
            assert!(is_release_complete(&complete));
            assert!(can_install(&complete));
        }
    }

    #[test]
    fn picks_platform_assets_with_unified_or_fallback_sums() {
        let base = "https://github.com/r0madeus/neomodern/releases/download/v1.0.0/";
        let assets = vec![
            asset(
                "NeoModern_1.0.0_windows-x64-portable.zip",
                &format!("{base}portable.zip"),
            ),
            asset("NeoModern_1.0.0_x64-setup.exe", &format!("{base}setup.exe")),
            asset(
                "NeoModern-1.0.0-linux-x86_64.AppImage",
                &format!("{base}linux.AppImage"),
            ),
            asset(
                "NeoModern-1.0.0-android-arm64-testkey.apk",
                &format!("{base}t.apk"),
            ),
            asset("NeoModern-1.0.0-android-arm64.apk", &format!("{base}r.apk")),
            asset("SHA256SUMS.txt", &format!("{base}SHA256SUMS.txt")),
        ];

        let (win, sums) = pick_asset_for(&assets, PlatformTarget::WindowsX64).unwrap();
        assert_eq!(win.name, "NeoModern_1.0.0_x64-setup.exe");
        assert_eq!(sums.name, "SHA256SUMS.txt");

        let (lin, sums) = pick_asset_for(&assets, PlatformTarget::LinuxAppImage).unwrap();
        assert_eq!(lin.name, "NeoModern-1.0.0-linux-x86_64.AppImage");
        assert_eq!(sums.name, "SHA256SUMS.txt");

        let (apk, sums) = pick_asset_for(&assets, PlatformTarget::AndroidArm64).unwrap();
        assert_eq!(apk.name, "NeoModern-1.0.0-android-arm64.apk");
        assert_eq!(sums.name, "SHA256SUMS.txt");

        // Legacy per-platform checksum fallback still works.
        let legacy_android = vec![
            asset("NeoModern-1.0.0-android-arm64.apk", &format!("{base}r.apk")),
            asset("SHA256SUMS-android.txt", &format!("{base}sums")),
        ];
        let (_, fallback_sums) =
            pick_asset_for(&legacy_android, PlatformTarget::AndroidArm64).unwrap();
        assert_eq!(fallback_sums.name, "SHA256SUMS-android.txt");

        // Only a test-key APK, missing sums, or foreign URL: rejected.
        assert!(pick_asset_for(&assets[..4], PlatformTarget::AndroidArm64).is_none());
        assert!(pick_asset_for(&assets[..5], PlatformTarget::AndroidArm64).is_none());
        let foreign = vec![
            asset(
                "NeoModern-1.0.0-android-arm64.apk",
                "https://example.com/r.apk",
            ),
            assets[5].clone(),
        ];
        assert!(pick_asset_for(&foreign, PlatformTarget::AndroidArm64).is_none());
    }

    #[test]
    fn reads_the_apk_checksum() {
        let list = "767BA9DCE7052AA196F8B12652F433D76DE128BA168966FA84B6394D5E6C6795  NeoModern-v1.0.0-android-arm64.apk\n";
        assert_eq!(
            checksum_for(list, "NeoModern-v1.0.0-android-arm64.apk").as_deref(),
            Some("767ba9dce7052aa196f8b12652f433d76de128ba168966fa84b6394d5e6c6795")
        );
        assert!(checksum_for(list, "other.apk").is_none());
    }

    #[test]
    fn download_is_refused_without_a_request_when_off() {
        use std::sync::atomic::Ordering;
        let (url, count) = serve(r#"{"tag_name":"v99.0.0","html_url":"x"}"#);
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let policy = NetPolicy::default();
        policy.set_feature(Feature::Updates, false);
        let dir = tempfile::tempdir().unwrap();
        let err = rt
            .block_on(download_for_target_at(
                &url,
                DOWNLOAD_PREFIX,
                PlatformTarget::AndroidArm64,
                "0.1.0",
                &policy,
                dir.path(),
                &|_| {},
            ))
            .unwrap_err();
        assert_eq!(err, "disabled in Settings");
        assert_eq!(count.load(Ordering::SeqCst), 0);
    }

    /// Multi-route local HTTP server for testing verified update downloads.
    fn serve_routes(routes: Vec<(&'static str, String)>) -> String {
        use std::io::{Read, Write};
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { break };
                let mut buf = [0u8; 2048];
                let n = stream.read(&mut buf).unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("/");
                if let Some((_, body)) = routes.iter().find(|(p, _)| *p == path) {
                    let reply = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = stream.write_all(reply.as_bytes());
                } else {
                    let _ = stream.write_all(
                        b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                    );
                }
            }
        });
        base
    }

    #[test]
    fn downloads_and_verifies_checksum_and_rejects_corruption() {
        let payload = "fake-installer-binary-payload-for-neomodern";
        let digest: String = Sha256::digest(payload.as_bytes())
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        let asset_name = "NeoModern_99.0.0_x64-setup.exe";

        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        drop(listener);
        let _ = addr;

        // Happy path: valid SHA-256.
        let base_ok = serve_routes(vec![
            ("/SHA256SUMS.txt", format!("{digest}  {asset_name}\n")),
            ("/setup.exe", payload.to_owned()),
        ]);
        let release_ok = format!(
            r#"{{"tag_name":"v99.0.0","html_url":"https://github.com/r0madeus/neomodern/releases/tag/v99.0.0","assets":[{{"name":"{asset_name}","browser_download_url":"{base_ok}/setup.exe"}},{{"name":"SHA256SUMS.txt","browser_download_url":"{base_ok}/SHA256SUMS.txt"}}]}}"#
        );
        let latest_ok = serve_routes(vec![("/latest", release_ok)]);

        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let policy = NetPolicy::default();
        let dir = tempfile::tempdir().unwrap();
        let last_progress = std::sync::Mutex::new(None::<DownloadProgress>);
        let path = rt
            .block_on(download_for_target_at(
                &format!("{latest_ok}/latest"),
                &base_ok,
                PlatformTarget::WindowsX64,
                "0.12.0",
                &policy,
                dir.path(),
                &|p| {
                    *last_progress.lock().unwrap() = Some(p);
                },
            ))
            .unwrap();
        assert_eq!(path, dir.path().join(asset_name));
        assert_eq!(std::fs::read_to_string(&path).unwrap(), payload);
        let prog = last_progress.lock().unwrap().clone().unwrap();
        assert_eq!(prog.received, payload.len() as u64);
        assert_eq!(prog.total, Some(payload.len() as u64));

        // Corrupted payload: rejected and partial file cleaned up.
        let bad_digest = "0".repeat(64);
        let base_bad = serve_routes(vec![
            ("/SHA256SUMS.txt", format!("{bad_digest}  {asset_name}\n")),
            ("/setup.exe", payload.to_owned()),
        ]);
        let release_bad = format!(
            r#"{{"tag_name":"v99.0.0","html_url":"https://github.com/r0madeus/neomodern/releases/tag/v99.0.0","assets":[{{"name":"{asset_name}","browser_download_url":"{base_bad}/setup.exe"}},{{"name":"SHA256SUMS.txt","browser_download_url":"{base_bad}/SHA256SUMS.txt"}}]}}"#
        );
        let latest_bad = serve_routes(vec![("/latest", release_bad)]);
        let dir_bad = tempfile::tempdir().unwrap();
        let err = rt
            .block_on(download_for_target_at(
                &format!("{latest_bad}/latest"),
                &base_bad,
                PlatformTarget::WindowsX64,
                "0.12.0",
                &policy,
                dir_bad.path(),
                &|_| {},
            ))
            .unwrap_err();
        assert!(err.contains("checksum mismatch"), "unexpected error: {err}");
        assert!(!dir_bad.path().join(format!("{asset_name}.part")).exists());
        assert!(!dir_bad.path().join(asset_name).exists());
    }

    /// Hits the real GitHub API: `cargo test -- --ignored live_latest_release`.
    #[test]
    #[ignore]
    fn live_latest_release() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let found = rt
            .block_on(check("0.0.1", &NetPolicy::default()))
            .unwrap()
            .expect("a release newer than 0.0.1");
        assert!(found.url.starts_with(RELEASES_PREFIX), "{found:?}");
        assert_eq!(
            rt.block_on(check("999.0.0", &NetPolicy::default()))
                .unwrap(),
            None
        );
    }
}
