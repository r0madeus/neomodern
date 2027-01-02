//! "A new version is available" check and verified in-app downloader against
//! the project's GitHub releases.
//!
//! Supported in-app update targets:
//! - Windows x64: `NeoModern_*_x64-setup.exe` (NSIS installer)
//! - Linux x86_64 AppImage (when `$APPIMAGE` is set): `NeoModern-*-linux-x86_64.AppImage`
//! - Android arm64: `NeoModern-*-android-arm64.apk` (release-signed; skips `-testkey`)
//!
//! Every downloaded artifact is verified against the release's `SHA256SUMS.txt`
//! and its detached Minisign signature before being exposed to the platform
//! installer. The public key is compiled into the app, so even a compromised
//! GitHub account cannot publish an update this copy would install.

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
/// Detached Minisign signature of [`UNIFIED_SUMS`] (`minisign -S ... -x`).
const UNIFIED_SUMS_SIGNATURE: &str = "SHA256SUMS.txt.minisig";
/// Minisign (Ed25519) public key that signs the release checksum list.
/// The matching secret key lives only in the release workflow's
/// `MINISIGN_SECRET_KEY` secret (docs/UPDATE-SIGNING.md).
pub const UPDATE_PUBLIC_KEY: &str = "RWSPJSbadTp/0WY156M5N0VuYyCMYHtGjODjx6BAX0OlSqkajdoMYQrY";
/// Upper bounds for the two small metadata downloads.
const MAX_SUMS_BYTES: usize = 1024 * 1024;
const MAX_SIGNATURE_BYTES: usize = 64 * 1024;
/// Shown when a release's checksum list is missing, unsigned or tampered with.
const BAD_SIGNATURE: &str = "The update signature is invalid. Refusing the update.";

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
        Self::for_runtime(
            std::env::consts::OS,
            std::env::consts::ARCH,
            crate::platform::is_flatpak(),
            std::env::var_os("APPIMAGE").is_some_and(|v| !v.is_empty()),
        )
    }

    fn for_runtime(os: &str, arch: &str, flatpak: bool, appimage: bool) -> Option<Self> {
        if os == "android" && arch == "aarch64" {
            return Some(Self::AndroidArm64);
        }
        if os == "windows" && arch == "x86_64" {
            return Some(Self::WindowsX64);
        }
        // Flatpak builds update through Flathub, never through the in-app
        // AppImage/installer updater.
        if os == "linux" && arch == "x86_64" && !flatpak && appimage {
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

    fn missing_asset_message(self) -> &'static str {
        match self {
            Self::WindowsX64 => "This release has no Windows installer.",
            Self::LinuxAppImage => "This release has no Linux AppImage.",
            Self::AndroidArm64 => "This release has no APK for this phone.",
        }
    }

    fn delta_asset_name(self, artifact_name: &str, current_version: &str) -> Option<String> {
        let cur = current_version.trim().trim_start_matches('v');
        if cur.is_empty() {
            return None;
        }
        let stem = match self {
            Self::WindowsX64 => artifact_name.strip_suffix(".exe")?,
            Self::LinuxAppImage => artifact_name.strip_suffix(".AppImage")?,
            Self::AndroidArm64 => artifact_name.strip_suffix(".apk")?,
        };
        Some(format!("{stem}.from-{cur}.nmd1"))
    }

    fn find_base_package(
        self,
        current_version: &str,
        updates_dir: &Path,
        explicit_base: Option<&Path>,
    ) -> Option<PathBuf> {
        if let Some(p) = explicit_base
            && p.is_file()
        {
            return Some(p.to_path_buf());
        }
        if let Some(override_path) = std::env::var_os("NEOMODERN_BASE_PACKAGE") {
            let p = PathBuf::from(override_path);
            if p.is_file() {
                return Some(p);
            }
        }
        match self {
            Self::LinuxAppImage => {
                let p = PathBuf::from(std::env::var_os("APPIMAGE")?);
                p.is_file().then_some(p)
            }
            Self::AndroidArm64 => find_installed_android_apk(),
            Self::WindowsX64 => {
                let cur = current_version.trim().trim_start_matches('v');
                let filename = format!("NeoModern_{cur}_x64-setup.exe");
                let cached = updates_dir.join(&filename);
                if cached.is_file() {
                    return Some(cached);
                }
                if let Some(home) = std::env::var_os("USERPROFILE") {
                    let dl = PathBuf::from(home).join("Downloads").join(&filename);
                    if dl.is_file() {
                        return Some(dl);
                    }
                }
                None
            }
        }
    }
}

/// Parses `/proc/self/maps` text to locate the running Android app's `base.apk`.
fn parse_android_apk_from_maps(maps: &str) -> Option<PathBuf> {
    for line in maps.lines() {
        let Some(path_start) = line.find('/') else {
            continue;
        };
        let path = line[path_start..].trim();
        if path.ends_with("/base.apk") && path.contains("neomodern") {
            return Some(PathBuf::from(path));
        }
    }
    None
}

/// Discovers the running app's installed `base.apk` path on Android by reading
/// `/proc/self/maps`. Returns `None` on non-Android or if unreadable.
fn find_installed_android_apk() -> Option<PathBuf> {
    let maps = std::fs::read_to_string("/proc/self/maps").ok()?;
    let p = parse_android_apk_from_maps(&maps)?;
    p.is_file().then_some(p)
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

/// Picks the release artifact, its checksum list and the detached Minisign
/// signature of that list for `target`. Releases without a signature are not
/// installable.
fn pick_asset_for_prefix(
    assets: &[Asset],
    target: PlatformTarget,
    allowed_prefix: &str,
) -> Option<(Asset, Asset, Asset)> {
    let ok = |a: &&Asset| a.browser_download_url.starts_with(allowed_prefix);
    let artifact = assets
        .iter()
        .filter(ok)
        .find(|a| target.matches_asset(&a.name))?;
    let sums = assets.iter().filter(ok).find(|a| a.name == UNIFIED_SUMS)?;
    let signature = assets
        .iter()
        .filter(ok)
        .find(|a| a.name == UNIFIED_SUMS_SIGNATURE)?;
    Some((artifact.clone(), sums.clone(), signature.clone()))
}

/// Picks the release artifact and its signed checksum list from the project's
/// own release downloads.
fn pick_asset_for(assets: &[Asset], target: PlatformTarget) -> Option<(Asset, Asset, Asset)> {
    pick_asset_for_prefix(assets, target, DOWNLOAD_PREFIX)
}

/// Downloads a small metadata file (checksum list or signature) with an
/// upper bound on its size.
async fn fetch_small(http: &reqwest::Client, url: &str, limit: usize) -> Result<Vec<u8>, String> {
    let resp = http
        .get(url)
        .send()
        .await
        .and_then(reqwest::Response::error_for_status)
        .map_err(|e| e.to_string())?;
    crate::net::read_body_limited(resp, limit)
        .await
        .map_err(|e| e.to_string())
}

/// Verifies the detached Minisign signature of `SHA256SUMS.txt` against the
/// compiled-in public key and returns the signed list as text. Only pre-hashed
/// Ed25519 signatures are accepted (`allow_legacy = false`).
fn verify_checksum_list(list: &[u8], signature: &str, public_key: &str) -> Result<String, String> {
    let key = minisign_verify::PublicKey::from_base64(public_key.trim())
        .map_err(|_| "The built-in update public key is invalid.".to_owned())?;
    let sig =
        minisign_verify::Signature::decode(signature).map_err(|_| BAD_SIGNATURE.to_owned())?;
    key.verify(list, &sig, false)
        .map_err(|_| BAD_SIGNATURE.to_owned())?;
    String::from_utf8(list.to_vec()).map_err(|_| BAD_SIGNATURE.to_owned())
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

/// Outcome of an in-app update download (delta or full).
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct DownloadOutcome {
    pub path: PathBuf,
    pub used_delta: bool,
    pub downloaded_bytes: u64,
    pub final_bytes: u64,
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
    download_update_detailed(current, policy, dir, None, progress)
        .await
        .map(|o| o.path)
}

/// Same as [`download_update`], accepting an optional platform-provided base
/// package path (e.g. Android `applicationInfo.sourceDir`) and returning
/// whether a binary delta patch was used along with byte counts.
pub async fn download_update_detailed(
    current: &str,
    policy: &NetPolicy,
    dir: &Path,
    explicit_base: Option<&Path>,
    progress: &(dyn Fn(DownloadProgress) + Sync),
) -> Result<DownloadOutcome, String> {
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
        explicit_base,
        UPDATE_PUBLIC_KEY,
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
        None,
        UPDATE_PUBLIC_KEY,
        progress,
    )
    .await
    .map(|o| o.path)
}

/// Removes older update packages in `dir` after a new verified artifact is
/// ready, keeping `keep_path` (so Windows retains its base installer for the
/// next delta update without accumulating stale builds).
fn prune_stale_updates(dir: &Path, keep_path: &Path) {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    let keep_name = keep_path.file_name();
    for entry in entries.flatten() {
        let path = entry.path();
        if !path.is_file() || path.file_name() == keep_name {
            continue;
        }
        let Some(name) = path.file_name().and_then(|s| s.to_str()) else {
            continue;
        };
        if name.starts_with("NeoModern")
            && (name.ends_with(".apk")
                || name.ends_with(".AppImage")
                || name.ends_with("-setup.exe")
                || name.ends_with(".part"))
        {
            let _ = std::fs::remove_file(&path);
        }
    }
}

#[allow(clippy::too_many_arguments)]
async fn download_for_target_at(
    url: &str,
    allowed_download_prefix: &str,
    target: PlatformTarget,
    current: &str,
    policy: &NetPolicy,
    dir: &Path,
    explicit_base: Option<&Path>,
    public_key: &str,
    progress: &(dyn Fn(DownloadProgress) + Sync),
) -> Result<DownloadOutcome, String> {
    let gate = || policy.require(Feature::Updates).map_err(str::to_owned);
    gate()?;
    let release = newer_release(url, current)
        .await
        .map_err(|e| e.to_string())?
        .ok_or("NeoModern is up to date.")?;
    let (artifact, sums, signature_asset) =
        pick_asset_for_prefix(&release.assets, target, allowed_download_prefix)
            .ok_or_else(|| target.missing_asset_message().to_owned())?;
    let expected_ver = release
        .tag_name
        .trim()
        .trim_start_matches(['v', 'V'])
        .split('+')
        .next()
        .unwrap_or("");
    if !expected_ver.is_empty() && !artifact.name.contains(expected_ver) {
        return Err(format!(
            "Release asset {} does not match advertised version {}",
            artifact.name, release.tag_name
        ));
    }
    let http = client(Duration::from_secs(15 * 60)).map_err(|e| e.to_string())?;

    // The checksum list only counts if its Minisign signature verifies against
    // the compiled-in public key; nothing is downloaded or installed otherwise.
    gate()?;
    let list_bytes = fetch_small(&http, &sums.browser_download_url, MAX_SUMS_BYTES).await?;
    let sig_bytes = fetch_small(
        &http,
        &signature_asset.browser_download_url,
        MAX_SIGNATURE_BYTES,
    )
    .await?;
    let sig_text = std::str::from_utf8(&sig_bytes).map_err(|_| BAD_SIGNATURE.to_owned())?;
    let list = verify_checksum_list(&list_bytes, sig_text, public_key)?;
    let expected = checksum_for(&list, &artifact.name)
        .ok_or_else(|| format!("{} is not in {}", artifact.name, sums.name))?;

    std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let safe_name = Path::new(&artifact.name)
        .file_name()
        .and_then(|s| s.to_str())
        .ok_or("Invalid release asset filename.")?;
    let target_path = dir.join(safe_name);
    let partial_path = dir.join(format!("{safe_name}.part"));

    // Try verified NMD1 delta patch first when we have the installed base file
    // and the release provides a matching `.from-<current>.nmd1` asset.
    if let (Some(base_path), Some(delta_name)) = (
        target.find_base_package(current, dir, explicit_base),
        target.delta_asset_name(&artifact.name, current),
    ) && let Some(delta_asset) = release.assets.iter().find(|a| {
        a.name == delta_name && a.browser_download_url.starts_with(allowed_download_prefix)
    }) && let Some(delta_expected) = checksum_for(&list, &delta_asset.name)
    {
        let patch_path = dir.join(format!("{safe_name}.nmd1.part"));
        let delta_res = async {
            gate()?;
            let downloaded_bytes = download_verified_file(
                &http,
                &delta_asset.browser_download_url,
                &patch_path,
                &delta_expected,
                &gate,
                progress,
            )
            .await?;
            let base_clone = base_path.clone();
            let patch_clone = patch_path.clone();
            let partial_clone = partial_path.clone();
            let actual = tokio::task::spawn_blocking(move || {
                apply_delta(&base_clone, &patch_clone, &partial_clone)
            })
            .await
            .map_err(|e| format!("Delta apply task failed: {e}"))??;
            if actual != expected {
                return Err("Reconstructed update checksum mismatch.".to_owned());
            }
            let final_bytes = std::fs::metadata(&partial_path)
                .map(|m| m.len())
                .unwrap_or(downloaded_bytes);
            #[cfg(unix)]
            if target == PlatformTarget::LinuxAppImage {
                use std::os::unix::fs::PermissionsExt;
                let perms = std::fs::Permissions::from_mode(0o755);
                std::fs::set_permissions(&partial_path, perms).map_err(|e| e.to_string())?;
            }
            std::fs::rename(&partial_path, &target_path).map_err(|e| e.to_string())?;
            prune_stale_updates(dir, &target_path);
            Ok::<DownloadOutcome, String>(DownloadOutcome {
                path: target_path.clone(),
                used_delta: true,
                downloaded_bytes,
                final_bytes,
            })
        }
        .await;
        let _ = std::fs::remove_file(&patch_path);
        match delta_res {
            Ok(outcome) => {
                log::info!(
                    "Applied delta update {} ({} B -> {} B)",
                    delta_asset.name,
                    outcome.downloaded_bytes,
                    outcome.final_bytes
                );
                return Ok(outcome);
            }
            Err(err) => {
                log::warn!("Delta update failed ({err}); falling back to full download");
                let _ = std::fs::remove_file(&partial_path);
            }
        }
    }

    let result = async {
        gate()?;
        let downloaded_bytes = download_verified_file(
            &http,
            &artifact.browser_download_url,
            &partial_path,
            &expected,
            &gate,
            progress,
        )
        .await?;
        let final_bytes = std::fs::metadata(&partial_path)
            .map(|m| m.len())
            .unwrap_or(downloaded_bytes);
        #[cfg(unix)]
        if target == PlatformTarget::LinuxAppImage {
            use std::os::unix::fs::PermissionsExt;
            let perms = std::fs::Permissions::from_mode(0o755);
            std::fs::set_permissions(&partial_path, perms).map_err(|e| e.to_string())?;
        }
        std::fs::rename(&partial_path, &target_path).map_err(|e| e.to_string())?;
        prune_stale_updates(dir, &target_path);
        Ok(DownloadOutcome {
            path: target_path.clone(),
            used_delta: false,
            downloaded_bytes,
            final_bytes,
        })
    }
    .await;
    if result.is_err() {
        let _ = std::fs::remove_file(&partial_path);
    }
    result
}

async fn download_verified_file(
    http: &reqwest::Client,
    url: &str,
    dest: &Path,
    expected_sha256: &str,
    gate: &(dyn Fn() -> Result<(), String> + Sync),
    progress: &(dyn Fn(DownloadProgress) + Sync),
) -> Result<u64, String> {
    let mut resp = http
        .get(url)
        .send()
        .await
        .and_then(reqwest::Response::error_for_status)
        .map_err(|e| e.to_string())?;
    let total = resp.content_length();
    let mut file = std::fs::File::create(dest).map_err(|e| e.to_string())?;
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
    if actual != expected_sha256 {
        return Err("The download is damaged (checksum mismatch). Try again.".to_owned());
    }
    Ok(received)
}

/// Applies an `NMD1` delta patch (`scripts/make-delta.py`) to `base_path`,
/// writing the reconstructed release artifact to `out_path` and returning its
/// lowercase hex SHA-256.
pub fn apply_delta(base_path: &Path, patch_path: &Path, out_path: &Path) -> Result<String, String> {
    use std::io::{Read, Seek, SeekFrom, Write};

    const MAGIC: &[u8; 4] = b"NMD1";
    const OP_EOF: u8 = 0x00;
    const OP_COPY: u8 = 0x01;
    const OP_INSERT: u8 = 0x02;
    const MAX_DELTA_OUTPUT_BYTES: u64 = 512 * 1024 * 1024;

    let mut patch_file = std::fs::File::open(patch_path).map_err(|e| e.to_string())?;
    let mut header = [0u8; 76];
    patch_file
        .read_exact(&mut header)
        .map_err(|e| format!("Invalid delta header: {e}"))?;
    if &header[0..4] != MAGIC {
        return Err("Invalid delta magic.".to_owned());
    }
    let old_expected = &header[4..36];
    let new_expected = &header[36..68];
    let new_size = u64::from_le_bytes(header[68..76].try_into().unwrap());
    if new_size > MAX_DELTA_OUTPUT_BYTES {
        return Err(format!(
            "Delta output size {new_size} exceeds safety limit ({MAX_DELTA_OUTPUT_BYTES} bytes)."
        ));
    }

    // Verify base file SHA-256 before copying slices from it.
    let mut base_file = std::fs::File::open(base_path).map_err(|e| e.to_string())?;
    let mut base_hasher = Sha256::new();
    let mut buf = vec![0u8; 64 * 1024];
    loop {
        let n = base_file.read(&mut buf).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        base_hasher.update(&buf[..n]);
    }
    let base_actual = base_hasher.finalize();
    if base_actual.as_slice() != old_expected {
        return Err("Installed base package checksum does not match delta patch.".to_owned());
    }

    let mut gz = flate2::read::GzDecoder::new(patch_file);
    let mut out_file = std::fs::File::create(out_path).map_err(|e| e.to_string())?;
    let mut out_hasher = Sha256::new();
    let mut written: u64 = 0;

    loop {
        let mut op = [0u8; 1];
        gz.read_exact(&mut op)
            .map_err(|e| format!("Unexpected EOF in delta stream: {e}"))?;
        match op[0] {
            OP_EOF => break,
            OP_COPY => {
                let mut args = [0u8; 12];
                gz.read_exact(&mut args)
                    .map_err(|e| format!("Truncated COPY op: {e}"))?;
                let offset = u64::from_le_bytes(args[0..8].try_into().unwrap());
                let mut rem = u32::from_le_bytes(args[8..12].try_into().unwrap()) as usize;
                if written.saturating_add(rem as u64) > new_size {
                    return Err("Delta stream exceeds declared output size.".to_owned());
                }
                base_file
                    .seek(SeekFrom::Start(offset))
                    .map_err(|e| e.to_string())?;
                while rem > 0 {
                    let take = rem.min(buf.len());
                    base_file
                        .read_exact(&mut buf[..take])
                        .map_err(|e| format!("Delta COPY out of bounds: {e}"))?;
                    out_file
                        .write_all(&buf[..take])
                        .map_err(|e| e.to_string())?;
                    out_hasher.update(&buf[..take]);
                    written += take as u64;
                    rem -= take;
                }
            }
            OP_INSERT => {
                let mut len_bytes = [0u8; 4];
                gz.read_exact(&mut len_bytes)
                    .map_err(|e| format!("Truncated INSERT op: {e}"))?;
                let mut rem = u32::from_le_bytes(len_bytes) as usize;
                if written.saturating_add(rem as u64) > new_size {
                    return Err("Delta stream exceeds declared output size.".to_owned());
                }
                while rem > 0 {
                    let take = rem.min(buf.len());
                    gz.read_exact(&mut buf[..take])
                        .map_err(|e| format!("Truncated INSERT payload: {e}"))?;
                    out_file
                        .write_all(&buf[..take])
                        .map_err(|e| e.to_string())?;
                    out_hasher.update(&buf[..take]);
                    written += take as u64;
                    rem -= take;
                }
            }
            other => return Err(format!("Unknown delta opcode: 0x{other:02x}")),
        }
    }

    out_file.flush().map_err(|e| e.to_string())?;
    drop(out_file);

    if written != new_size {
        return Err(format!(
            "Delta output size mismatch: expected {new_size}, got {written}"
        ));
    }
    let out_digest = out_hasher.finalize();
    if out_digest.as_slice() != new_expected {
        return Err("Delta output checksum mismatch.".to_owned());
    }
    Ok(out_digest.iter().map(|b| format!("{b:02x}")).collect())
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

    /// Test-only Minisign key pair (generated for these tests; never the
    /// production key in `UPDATE_PUBLIC_KEY`).
    const TEST_PUBLIC_KEY: &str = "RWRBPBiBlO3FRvBfNJ5KDTML0hqYKOybVamkZ70j0AEny3H0qKNbDrhY";
    const TEST_ASSET: &str = "NeoModern_99.0.0_x64-setup.exe";
    const TEST_DIGEST: &str = "dd2aa8e0d42d199f041ad8801d416b8b1aa939b0fb679d1cc646b0aad7b5e352";
    const TEST_SIG_GOOD: &str = "untrusted comment: signature from minisign secret key
RURBPBiBlO3FRmhCwd2zNVHsdnMApNOQn8vH/H7ALk4ELDUaPpCmO+OnfYS3VUocibU8YKKdy+qb95fttGeNfgO8yYr8PAiCLQs=
trusted comment: timestamp:1798118312\tfile:test-sums-good.txt\thashed
cULq9MeADHhnC93TijQDo2wx0vpGtKaJmdfPTl63hBj274f6JBJCU1Y/az0sriPHtujtqoBhrOGt4bEiOeKaBQ==";
    const TEST_SIG_BAD: &str = "untrusted comment: signature from minisign secret key
RURBPBiBlO3FRtVmRkwBu8ixK5cY2IgTGDgEWCEHkuFxgUt/XVnMPNO8N7vA3c7WasJhHGsJ8TsZ+QmSEOLFCpJTsCbMol4VQwA=
trusted comment: timestamp:1798118312\tfile:test-sums-bad.txt\thashed
tul/tZ/JosEzAGe+g6mtB21GKT9Vd3b2kc6TAm2kqpDcrnxcoVF2djP3Vgg60Pts7VmdtN8j6AK4ZbeXoVPdAw==";
    const TEST_BAD_DIGEST: &str =
        "0000000000000000000000000000000000000000000000000000000000000000";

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

            let unsigned = Release {
                tag_name: "v1.0.0".into(),
                html_url: "https://github.com/r0madeus/neomodern/releases/tag/v1.0.0".into(),
                draft: false,
                prerelease: false,
                assets: vec![
                    asset("NeoModern_1.0.0_x64-setup.exe", &format!("{base}a.exe")),
                    asset("SHA256SUMS.txt", &format!("{base}SHA256SUMS.txt")),
                ],
            };
            assert!(!is_release_complete(&unsigned));
            assert!(!can_install(&unsigned));

            let complete = Release {
                tag_name: "v1.0.0".into(),
                html_url: "https://github.com/r0madeus/neomodern/releases/tag/v1.0.0".into(),
                draft: false,
                prerelease: false,
                assets: vec![
                    asset("NeoModern_1.0.0_x64-setup.exe", &format!("{base}a.exe")),
                    asset("SHA256SUMS.txt", &format!("{base}SHA256SUMS.txt")),
                    asset(
                        UNIFIED_SUMS_SIGNATURE,
                        &format!("{base}{UNIFIED_SUMS_SIGNATURE}"),
                    ),
                ],
            };
            assert!(is_release_complete(&complete));
            assert!(can_install(&complete));
        }
    }

    #[test]
    fn flatpak_never_installs_updates_in_app() {
        assert_eq!(
            PlatformTarget::for_runtime("linux", "x86_64", true, true),
            None
        );
        assert_eq!(
            PlatformTarget::for_runtime("linux", "x86_64", false, true),
            Some(PlatformTarget::LinuxAppImage)
        );
        assert_eq!(
            PlatformTarget::for_runtime("linux", "x86_64", false, false),
            None
        );
        assert_eq!(
            PlatformTarget::for_runtime("windows", "x86_64", false, false),
            Some(PlatformTarget::WindowsX64)
        );
        assert_eq!(
            PlatformTarget::for_runtime("android", "aarch64", false, false),
            Some(PlatformTarget::AndroidArm64)
        );
    }

    #[test]
    fn picks_platform_assets_with_signed_checksums() {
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
            asset(
                UNIFIED_SUMS_SIGNATURE,
                &format!("{base}{UNIFIED_SUMS_SIGNATURE}"),
            ),
        ];

        let (win, sums, sig) = pick_asset_for(&assets, PlatformTarget::WindowsX64).unwrap();
        assert_eq!(win.name, "NeoModern_1.0.0_x64-setup.exe");
        assert_eq!(sums.name, "SHA256SUMS.txt");
        assert_eq!(sig.name, "SHA256SUMS.txt.minisig");

        let (lin, sums, sig) = pick_asset_for(&assets, PlatformTarget::LinuxAppImage).unwrap();
        assert_eq!(lin.name, "NeoModern-1.0.0-linux-x86_64.AppImage");
        assert_eq!(sums.name, "SHA256SUMS.txt");
        assert_eq!(sig.name, "SHA256SUMS.txt.minisig");

        let (apk, sums, sig) = pick_asset_for(&assets, PlatformTarget::AndroidArm64).unwrap();
        assert_eq!(apk.name, "NeoModern-1.0.0-android-arm64.apk");
        assert_eq!(sums.name, "SHA256SUMS.txt");
        assert_eq!(sig.name, "SHA256SUMS.txt.minisig");

        // A release with a checksum list but no signature is not installable,
        // and the old per-platform lists are no longer accepted.
        assert!(pick_asset_for(&assets[..6], PlatformTarget::AndroidArm64).is_none());
        assert!(pick_asset_for(&assets[..6], PlatformTarget::WindowsX64).is_none());
        let legacy_android = vec![
            asset("NeoModern-1.0.0-android-arm64.apk", &format!("{base}r.apk")),
            asset("SHA256SUMS-android.txt", &format!("{base}sums")),
            asset(
                UNIFIED_SUMS_SIGNATURE,
                &format!("{base}{UNIFIED_SUMS_SIGNATURE}"),
            ),
        ];
        assert!(pick_asset_for(&legacy_android, PlatformTarget::AndroidArm64).is_none());

        // Only a test-key APK, or any asset hosted off the release prefix:
        // rejected.
        assert!(pick_asset_for(&assets[..4], PlatformTarget::AndroidArm64).is_none());
        assert!(pick_asset_for(&assets[..5], PlatformTarget::AndroidArm64).is_none());
        let foreign_artifact = vec![
            asset(
                "NeoModern-1.0.0-android-arm64.apk",
                "https://example.com/r.apk",
            ),
            assets[5].clone(),
            assets[6].clone(),
        ];
        assert!(pick_asset_for(&foreign_artifact, PlatformTarget::AndroidArm64).is_none());
        let foreign_signature = vec![
            assets[4].clone(),
            assets[5].clone(),
            asset(
                UNIFIED_SUMS_SIGNATURE,
                "https://example.com/SHA256SUMS.txt.minisig",
            ),
        ];
        assert!(pick_asset_for(&foreign_signature, PlatformTarget::AndroidArm64).is_none());
    }

    #[test]
    fn verifies_the_minisign_signature_of_the_checksum_list() {
        let good = format!("{TEST_DIGEST}  {TEST_ASSET}\n");
        assert_eq!(
            verify_checksum_list(good.as_bytes(), TEST_SIG_GOOD, TEST_PUBLIC_KEY).unwrap(),
            good
        );

        // A tampered list no longer matches the signature.
        let tampered = format!("{}  {TEST_ASSET}\n", "f".repeat(64));
        assert_eq!(
            verify_checksum_list(tampered.as_bytes(), TEST_SIG_GOOD, TEST_PUBLIC_KEY).unwrap_err(),
            BAD_SIGNATURE
        );
        // A signature made for a different list is refused too.
        let bad = format!("{TEST_BAD_DIGEST}  {TEST_ASSET}\n");
        assert_eq!(
            verify_checksum_list(bad.as_bytes(), TEST_SIG_GOOD, TEST_PUBLIC_KEY).unwrap_err(),
            BAD_SIGNATURE
        );
        // Empty, garbage or foreign-key signatures never pass.
        assert!(verify_checksum_list(good.as_bytes(), "", TEST_PUBLIC_KEY).is_err());
        assert!(verify_checksum_list(good.as_bytes(), "not a signature", TEST_PUBLIC_KEY).is_err());
        // Public example key from the minisign-verify docs; not a secret.
        let other_key = "RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3"; // gitleaks:allow
        assert!(verify_checksum_list(good.as_bytes(), TEST_SIG_GOOD, other_key).is_err());
        // The production key is a valid Minisign public key.
        assert!(minisign_verify::PublicKey::from_base64(UPDATE_PUBLIC_KEY).is_ok());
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
                None,
                TEST_PUBLIC_KEY,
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

    fn release_json(base: &str, include_signature: bool) -> String {
        let mut assets = format!(
            r#"{{"name":"{TEST_ASSET}","browser_download_url":"{base}/setup.exe"}},{{"name":"SHA256SUMS.txt","browser_download_url":"{base}/SHA256SUMS.txt"}}"#
        );
        if include_signature {
            assets.push_str(&format!(
                r#",{{"name":"SHA256SUMS.txt.minisig","browser_download_url":"{base}/SHA256SUMS.txt.minisig"}}"#
            ));
        }
        format!(
            r#"{{"tag_name":"v99.0.0","html_url":"https://github.com/r0madeus/neomodern/releases/tag/v99.0.0","assets":[{assets}]}}"#
        )
    }

    #[test]
    fn downloads_and_verifies_signed_checksums_and_rejects_corruption() {
        let payload = "fake-installer-binary-payload-for-neomodern";
        // The test fixture digest is the real SHA-256 of the payload.
        let digest: String = Sha256::digest(payload.as_bytes())
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        assert_eq!(digest, TEST_DIGEST);

        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let policy = NetPolicy::default();

        // Happy path: valid signature and matching SHA-256.
        let base_ok = serve_routes(vec![
            ("/SHA256SUMS.txt", format!("{digest}  {TEST_ASSET}\n")),
            ("/SHA256SUMS.txt.minisig", TEST_SIG_GOOD.to_owned()),
            ("/setup.exe", payload.to_owned()),
        ]);
        let latest_ok = serve_routes(vec![("/latest", release_json(&base_ok, true))]);
        let dir = tempfile::tempdir().unwrap();
        let last_progress = std::sync::Mutex::new(None::<DownloadProgress>);
        let outcome = rt
            .block_on(download_for_target_at(
                &format!("{latest_ok}/latest"),
                &base_ok,
                PlatformTarget::WindowsX64,
                "0.12.0",
                &policy,
                dir.path(),
                None,
                TEST_PUBLIC_KEY,
                &|p| {
                    *last_progress.lock().unwrap() = Some(p);
                },
            ))
            .unwrap();
        assert_eq!(outcome.path, dir.path().join(TEST_ASSET));
        assert!(!outcome.used_delta);
        assert_eq!(outcome.downloaded_bytes, payload.len() as u64);
        assert_eq!(outcome.final_bytes, payload.len() as u64);
        assert_eq!(std::fs::read_to_string(&outcome.path).unwrap(), payload);
        let prog = last_progress.lock().unwrap().clone().unwrap();
        assert_eq!(prog.received, payload.len() as u64);
        assert_eq!(prog.total, Some(payload.len() as u64));

        // Signed list with the wrong digest for the payload: checksum
        // mismatch, partial file cleaned up.
        let base_bad = serve_routes(vec![
            (
                "/SHA256SUMS.txt",
                format!("{TEST_BAD_DIGEST}  {TEST_ASSET}\n"),
            ),
            ("/SHA256SUMS.txt.minisig", TEST_SIG_BAD.to_owned()),
            ("/setup.exe", payload.to_owned()),
        ]);
        let latest_bad = serve_routes(vec![("/latest", release_json(&base_bad, true))]);
        let dir_bad = tempfile::tempdir().unwrap();
        let err = rt
            .block_on(download_for_target_at(
                &format!("{latest_bad}/latest"),
                &base_bad,
                PlatformTarget::WindowsX64,
                "0.12.0",
                &policy,
                dir_bad.path(),
                None,
                TEST_PUBLIC_KEY,
                &|_| {},
            ))
            .unwrap_err();
        assert!(err.contains("checksum mismatch"), "unexpected error: {err}");
        assert!(!dir_bad.path().join(format!("{TEST_ASSET}.part")).exists());
        assert!(!dir_bad.path().join(TEST_ASSET).exists());

        // Tampered checksum list under a valid signature for another list:
        // refused before the installer is downloaded.
        let base_tampered = serve_routes(vec![
            (
                "/SHA256SUMS.txt",
                format!("{}  {TEST_ASSET}\n", "f".repeat(64)),
            ),
            ("/SHA256SUMS.txt.minisig", TEST_SIG_GOOD.to_owned()),
            ("/setup.exe", payload.to_owned()),
        ]);
        let latest_tampered = serve_routes(vec![("/latest", release_json(&base_tampered, true))]);
        let dir_tampered = tempfile::tempdir().unwrap();
        let err = rt
            .block_on(download_for_target_at(
                &format!("{latest_tampered}/latest"),
                &base_tampered,
                PlatformTarget::WindowsX64,
                "0.12.0",
                &policy,
                dir_tampered.path(),
                None,
                TEST_PUBLIC_KEY,
                &|_| {},
            ))
            .unwrap_err();
        assert_eq!(err, BAD_SIGNATURE);
        assert!(!dir_tampered.path().join(TEST_ASSET).exists());
        assert!(
            !dir_tampered
                .path()
                .join(format!("{TEST_ASSET}.part"))
                .exists()
        );

        // A release without the signature asset is not installable.
        let base_unsigned = serve_routes(vec![
            ("/SHA256SUMS.txt", format!("{digest}  {TEST_ASSET}\n")),
            ("/setup.exe", payload.to_owned()),
        ]);
        let latest_unsigned = serve_routes(vec![("/latest", release_json(&base_unsigned, false))]);
        let dir_unsigned = tempfile::tempdir().unwrap();
        let err = rt
            .block_on(download_for_target_at(
                &format!("{latest_unsigned}/latest"),
                &base_unsigned,
                PlatformTarget::WindowsX64,
                "0.12.0",
                &policy,
                dir_unsigned.path(),
                None,
                TEST_PUBLIC_KEY,
                &|_| {},
            ))
            .unwrap_err();
        assert!(
            err.contains("no Windows installer"),
            "unexpected error: {err}"
        );
        assert!(!dir_unsigned.path().join(TEST_ASSET).exists());
    }

    #[test]
    fn parse_android_apk_from_maps_skips_anonymous_mappings() {
        let sample = "\
12c00000-12d00000 rw-p 00000000 00:00 0          [anon:dalvik-main space]
70000000-70010000 rw-p 00000000 00:00 0
7f8a000000-7f8a001000 r-xp 00000000 fe:01 1234   /system/lib64/libc.so
7f9b000000-7f9b200000 r--s 00000000 fe:20 5678   /data/app/~~abc==/io.github.r0madeus.neomodern-xyz==/base.apk
";
        assert_eq!(
            parse_android_apk_from_maps(sample),
            Some(PathBuf::from(
                "/data/app/~~abc==/io.github.r0madeus.neomodern-xyz==/base.apk"
            ))
        );
    }

    #[test]
    fn prune_stale_updates_keeps_only_current_artifact() {
        let dir = tempfile::tempdir().unwrap();
        let old_apk = dir.path().join("NeoModern-0.15.0-android-arm64.apk");
        let new_apk = dir.path().join("NeoModern-0.17.1-android-arm64.apk");
        let unrelated = dir.path().join("notes.txt");
        std::fs::write(&old_apk, b"old").unwrap();
        std::fs::write(&new_apk, b"new").unwrap();
        std::fs::write(&unrelated, b"keep").unwrap();

        prune_stale_updates(dir.path(), &new_apk);

        assert!(!old_apk.exists());
        assert!(new_apk.exists());
        assert!(unrelated.exists());
    }

    #[test]
    fn delta_asset_names_match_all_platforms() {
        assert_eq!(
            PlatformTarget::AndroidArm64
                .delta_asset_name("NeoModern-0.13.1-android-arm64.apk", "0.13.0")
                .as_deref(),
            Some("NeoModern-0.13.1-android-arm64.from-0.13.0.nmd1")
        );
        assert_eq!(
            PlatformTarget::LinuxAppImage
                .delta_asset_name("NeoModern-0.13.1-linux-x86_64.AppImage", "0.13.0")
                .as_deref(),
            Some("NeoModern-0.13.1-linux-x86_64.from-0.13.0.nmd1")
        );
        assert_eq!(
            PlatformTarget::WindowsX64
                .delta_asset_name("NeoModern_0.13.1_x64-setup.exe", "v0.13.0")
                .as_deref(),
            Some("NeoModern_0.13.1_x64-setup.from-0.13.0.nmd1")
        );
    }

    #[test]
    fn apply_delta_reconstructs_bytes_and_rejects_wrong_base() {
        use std::io::Write;

        let dir = tempfile::tempdir().unwrap();
        let old_path = dir.path().join("old.bin");
        let patch_path = dir.path().join("patch.nmd1");
        let out_path = dir.path().join("new.bin");

        let old_data = b"HEADER_UNCHANGED_BLOCK_0123456789_TAIL_UNCHANGED_BLOCK";
        let inserted = b"__UPDATED_MIDDLE__";
        let mut new_data = Vec::new();
        new_data.extend_from_slice(&old_data[0..22]);
        new_data.extend_from_slice(inserted);
        new_data.extend_from_slice(&old_data[33..]);

        std::fs::write(&old_path, old_data).unwrap();

        let old_sha = Sha256::digest(old_data);
        let new_sha = Sha256::digest(&new_data);
        let expected_hex: String = new_sha.iter().map(|b| format!("{b:02x}")).collect();

        // Build NMD1 patch: COPY(0, 22) + INSERT(inserted) + COPY(33, old_data.len() - 33) + EOF
        let mut raw = Vec::new();
        raw.extend_from_slice(b"NMD1");
        raw.extend_from_slice(&old_sha);
        raw.extend_from_slice(&new_sha);
        raw.extend_from_slice(&(new_data.len() as u64).to_le_bytes());
        {
            let mut gz = flate2::write::GzEncoder::new(&mut raw, flate2::Compression::default());
            gz.write_all(&[0x01]).unwrap();
            gz.write_all(&0u64.to_le_bytes()).unwrap();
            gz.write_all(&22u32.to_le_bytes()).unwrap();
            gz.write_all(&[0x02]).unwrap();
            gz.write_all(&(inserted.len() as u32).to_le_bytes())
                .unwrap();
            gz.write_all(inserted).unwrap();
            gz.write_all(&[0x01]).unwrap();
            gz.write_all(&33u64.to_le_bytes()).unwrap();
            gz.write_all(&((old_data.len() - 33) as u32).to_le_bytes())
                .unwrap();
            gz.write_all(&[0x00]).unwrap();
            gz.finish().unwrap();
        }
        std::fs::write(&patch_path, &raw).unwrap();

        let actual_hex = apply_delta(&old_path, &patch_path, &out_path).unwrap();
        assert_eq!(actual_hex, expected_hex);
        assert_eq!(std::fs::read(&out_path).unwrap(), new_data);

        // Wrong base file must be rejected before copying.
        let wrong_base = dir.path().join("wrong.bin");
        std::fs::write(&wrong_base, b"completely different base").unwrap();
        let err = apply_delta(&wrong_base, &patch_path, &out_path).unwrap_err();
        assert!(err.contains("base package checksum"), "unexpected: {err}");

        // Oversized declared output size must be rejected immediately.
        let bomb_patch = dir.path().join("bomb.nmd1");
        let mut bomb = Vec::new();
        bomb.extend_from_slice(b"NMD1");
        bomb.extend_from_slice(&old_sha);
        bomb.extend_from_slice(&new_sha);
        bomb.extend_from_slice(&(u64::MAX).to_le_bytes());
        std::fs::write(&bomb_patch, &bomb).unwrap();
        let bomb_err = apply_delta(&old_path, &bomb_patch, &out_path).unwrap_err();
        assert!(bomb_err.contains("safety limit"), "unexpected: {bomb_err}");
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
