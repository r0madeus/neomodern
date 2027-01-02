//! Online search, streaming resolution and downloading (via `yt-dlp` on
//! desktop, built-in InnerTube extractor on Android, and album lookup via
//! the public iTunes Search API).

use crate::library::Library;
use crate::library::scan::{display_path, fnv1a};
use crate::net::{Feature, NetPolicy, client_builder};
use crate::session::SessionStore;
use image::ImageFormat;
use lofty::config::WriteOptions;
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::picture::{MimeType, Picture, PictureType};
use lofty::prelude::{Accessor, ItemKey};
use lofty::tag::Tag;
use lofty::tag::items::Timestamp;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::time::Duration;

#[cfg(not(target_os = "android"))]
use std::process::Command;

#[cfg(not(target_os = "android"))]
pub mod tools;

const HTTP_TIMEOUT: Duration = Duration::from_secs(12);
const USER_AGENT: &str = concat!("NeoModern/", env!("CARGO_PKG_VERSION"));
/// Shared desktop User-Agent passed to both `yt-dlp` and `libmpv` when
/// resolving and playing online audio streams so CDN tokens match.
pub const STREAM_USER_AGENT: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36";
const MAX_COVER_DOWNLOAD_BYTES: usize = 15 * 1024 * 1024;
/// Small JSON APIs (Deezer, Wikipedia).
const MAX_SMALL_JSON_BYTES: usize = 1024 * 1024;
/// iTunes search / lookup answers.
const MAX_SEARCH_JSON_BYTES: usize = 4 * 1024 * 1024;
/// YouTube InnerTube answers (large).
const MAX_INNERTUBE_BYTES: usize = 8 * 1024 * 1024;
const MAX_KEPT_JOBS: usize = 25;
#[cfg_attr(not(target_os = "android"), allow(dead_code))]
const VISIONOS_UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
#[cfg_attr(not(target_os = "android"), allow(dead_code))]
const MAX_AUDIO_DOWNLOAD_BYTES: u64 = 100 * 1024 * 1024;
#[cfg_attr(not(target_os = "android"), allow(dead_code))]
const DOWNLOAD_CHUNK_BYTES: u64 = 2 * 1024 * 1024;
/// Upper bounds for one yt-dlp run; a hung process is killed after them.
#[cfg(not(target_os = "android"))]
const YTDLP_QUERY_TIMEOUT: Duration = Duration::from_secs(90);
#[cfg(not(target_os = "android"))]
const YTDLP_RESOLVE_TIMEOUT: Duration = Duration::from_secs(60);
#[cfg(not(target_os = "android"))]
const YTDLP_DOWNLOAD_TIMEOUT: Duration = Duration::from_secs(20 * 60);

impl From<crate::net::BodyError> for OnlineError {
    fn from(e: crate::net::BodyError) -> Self {
        match e {
            crate::net::BodyError::Http(e) => Self::Http(e),
            crate::net::BodyError::Json(e) => Self::Json(e),
            e @ crate::net::BodyError::TooLarge { .. } => Self::Message(e.to_string()),
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum OnlineError {
    #[error("{0}")]
    Message(String),
    #[error("http error: {0}")]
    Http(#[from] reqwest::Error),
    #[error("json error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
    #[error("cancelled")]
    Cancelled,
    #[error("disabled in Settings")]
    Disabled,
    #[cfg(target_os = "android")]
    #[error("online search and download are only available on desktop")]
    Unsupported,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct OnlineStatus {
    pub ytdlp_available: bool,
    pub ytdlp_version: Option<String>,
    pub ffmpeg_available: bool,
    pub download_dir: String,
    pub ytdlp_path: Option<String>,
    /// The app can download yt-dlp and ffmpeg itself on this machine.
    pub can_install_tools: bool,
    /// yt-dlp / ffmpeg in use are the app's own downloaded copies.
    pub managed_ytdlp: bool,
    pub managed_ffmpeg: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct OnlineAlbum {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub year: Option<i32>,
    pub track_count: u32,
    /// Local cached cover file inside `covers/online`, if downloaded.
    pub cover: Option<String>,
    pub cover_url: Option<String>,
    pub source_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct OnlineTrack {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_artist: String,
    pub track_no: Option<u32>,
    pub disc_no: Option<u32>,
    pub year: Option<i32>,
    /// Normalised genre when the source provides one (catalog lookups).
    #[serde(default)]
    pub genre: Option<String>,
    pub duration_seconds: Option<f64>,
    pub source_url: Option<String>,
    /// Local cached cover file inside `covers/online`, if downloaded.
    pub cover: Option<String>,
    pub cover_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct OnlineArtist {
    pub id: String,
    pub name: String,
    /// Local cached portrait if downloaded.
    pub image: Option<String>,
    pub image_url: Option<String>,
    pub nb_albums: u32,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SearchResults {
    #[serde(default)]
    pub artists: Vec<OnlineArtist>,
    pub albums: Vec<OnlineAlbum>,
    pub tracks: Vec<OnlineTrack>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct OnlineAlbumDetail {
    pub album: OnlineAlbum,
    pub tracks: Vec<OnlineTrack>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq, Default)]
#[serde(rename_all = "camelCase")]
pub struct ArtistOnlineInfo {
    pub image: Option<String>,
    pub bio: Option<String>,
    pub albums: Vec<OnlineAlbum>,
}

#[derive(Debug, Clone, Default, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ArtistScanProgress {
    pub scanning: bool,
    pub done: u32,
    pub total: u32,
    pub updated: u32,
    pub current_artist: Option<String>,
    pub cancelled: bool,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum DownloadKind {
    Track,
    Album,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum DownloadState {
    Queued,
    Downloading,
    Done,
    Failed,
    Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct DownloadJob {
    pub id: u64,
    pub kind: DownloadKind,
    pub title: String,
    pub artist: String,
    pub cover: Option<String>,
    pub state: DownloadState,
    pub done_tracks: usize,
    pub total_tracks: usize,
    pub current_track: Option<String>,
    pub error: Option<String>,
    pub output_dir: Option<String>,
}

#[derive(Debug, Clone)]
pub struct DownloadRequest {
    pub kind: DownloadKind,
    pub title: String,
    pub artist: String,
    pub cover: Option<String>,
    pub tracks: Vec<OnlineTrack>,
}

pub type JobsObserver = Arc<dyn Fn(&[DownloadJob]) + Send + Sync>;

struct DownloadWork {
    job_id: u64,
    tracks: Vec<OnlineTrack>,
    download_dir: PathBuf,
    #[cfg_attr(target_os = "android", allow(dead_code))]
    ytdlp_bin: String,
    #[cfg_attr(target_os = "android", allow(dead_code))]
    ffmpeg_bin: String,
    lib: Arc<Library>,
}

pub type DownloadedObserver = Arc<dyn Fn(Vec<PathBuf>) + Send + Sync>;

pub struct OnlineService {
    covers_dir: PathBuf,
    /// Artist pictures: user data, so a cache clean-up does not mean
    /// downloading them all again. Defaults to `covers_dir`.
    artist_images_dir: PathBuf,
    #[cfg_attr(target_os = "android", allow(dead_code))]
    default_download_dir: PathBuf,
    jobs: Arc<Mutex<Vec<DownloadJob>>>,
    /// Jobs the user cancelled; the worker skips or aborts them.
    cancelled: Arc<Mutex<HashSet<u64>>>,
    next_job_id: AtomicU64,
    stream_covers: Mutex<HashMap<String, String>>,
    on_jobs: JobsObserver,
    on_downloaded: Arc<Mutex<Option<DownloadedObserver>>>,
    client: reqwest::Client,
    net: Arc<NetPolicy>,
    worker_tx: mpsc::Sender<DownloadWork>,
    artist_scan_cancel: Arc<AtomicBool>,
    artist_scan_status: Arc<Mutex<ArtistScanProgress>>,
    search_cache: Mutex<HashMap<String, (std::time::Instant, SearchResults)>>,
    /// Folder for downloaded copies of yt-dlp and ffmpeg.
    #[cfg(not(target_os = "android"))]
    tools: Option<tools::ToolsDir>,
}

/// Online cover cache cap: the directory is trimmed to this size on startup
/// and entries older than [`COVER_CACHE_MAX_AGE`] are dropped.
pub const COVER_CACHE_MAX_BYTES: u64 = 100 * 1024 * 1024;
/// Age after which an online cover is removed from the cache.
pub const COVER_CACHE_MAX_AGE: std::time::Duration =
    std::time::Duration::from_secs(90 * 24 * 60 * 60);

/// Drops files older than `max_age` from `dir` and then the oldest files
/// until the directory fits `max_bytes`. Returns how many files were removed.
pub fn prune_cache_dir(dir: &Path, max_bytes: u64, max_age: std::time::Duration) -> usize {
    let now = std::time::SystemTime::now();
    let Ok(entries) = std::fs::read_dir(dir) else {
        return 0;
    };
    let mut files: Vec<(std::time::SystemTime, u64, PathBuf)> = Vec::new();
    let mut total = 0u64;
    for entry in entries.flatten() {
        let path = entry.path();
        let Ok(meta) = entry.metadata() else {
            continue;
        };
        if !meta.is_file() {
            continue;
        }
        let modified = meta.modified().unwrap_or(std::time::UNIX_EPOCH);
        let size = meta.len();
        total = total.saturating_add(size);
        files.push((modified, size, path));
    }
    files.sort_by_key(|(modified, _, _)| *modified);
    let mut removed = 0usize;
    let mut keep = Vec::new();
    for (modified, size, path) in files {
        if now.duration_since(modified).unwrap_or_default() > max_age {
            if std::fs::remove_file(&path).is_ok() {
                removed += 1;
                total = total.saturating_sub(size);
            }
        } else {
            keep.push((modified, size, path));
        }
    }
    if total > max_bytes {
        for (_, size, path) in keep {
            if total <= max_bytes {
                break;
            }
            if std::fs::remove_file(&path).is_ok() {
                removed += 1;
                total = total.saturating_sub(size);
            }
        }
    }
    removed
}

/// Returns `true` when `path` points to an existing file named `yt-dlp` or `yt-dlp.exe`.
pub fn is_valid_ytdlp_binary_path(path: &Path) -> bool {
    path.is_file()
        && path
            .file_name()
            .and_then(|n| n.to_str())
            .is_some_and(|name| {
                name.eq_ignore_ascii_case("yt-dlp") || name.eq_ignore_ascii_case("yt-dlp.exe")
            })
}

impl OnlineService {
    pub fn new(
        covers_dir: PathBuf,
        default_download_dir: PathBuf,
        on_jobs: JobsObserver,
        net: Arc<NetPolicy>,
    ) -> Self {
        // Keep the re-downloadable online cover cache bounded (images in
        // `artist_images_dir` are user data and untouched).
        let pruned = prune_cache_dir(&covers_dir, COVER_CACHE_MAX_BYTES, COVER_CACHE_MAX_AGE);
        if pruned > 0 {
            log::info!("pruned {pruned} old online cover cache files");
        }
        let (worker_tx, worker_rx) = mpsc::channel::<DownloadWork>();
        let jobs = Arc::new(Mutex::new(Vec::new()));
        let cancelled = Arc::new(Mutex::new(HashSet::new()));
        let on_downloaded: Arc<Mutex<Option<DownloadedObserver>>> = Arc::new(Mutex::new(None));

        let client = client_builder()
            .timeout(HTTP_TIMEOUT)
            .user_agent(USER_AGENT)
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());

        {
            let worker_jobs = Arc::clone(&jobs);
            let worker_cancelled = Arc::clone(&cancelled);
            let worker_observer = Arc::clone(&on_jobs);
            let worker_on_downloaded = Arc::clone(&on_downloaded);
            let worker_covers = covers_dir.clone();
            let worker_client = client.clone();
            let worker_net = Arc::clone(&net);
            let spawned = std::thread::Builder::new()
                .name("online-downloads".into())
                .spawn(move || {
                    download_worker(
                        worker_rx,
                        worker_jobs,
                        worker_cancelled,
                        worker_observer,
                        worker_on_downloaded,
                        worker_covers,
                        worker_client,
                        worker_net,
                    );
                });
            if let Err(e) = spawned {
                log::error!("failed to start online download worker: {e}");
            }
        }

        Self {
            artist_images_dir: covers_dir.clone(),
            covers_dir,
            default_download_dir,
            jobs,
            cancelled,
            next_job_id: AtomicU64::new(1),
            stream_covers: Mutex::new(HashMap::new()),
            on_jobs,
            on_downloaded,
            client,
            net,
            worker_tx,
            artist_scan_cancel: Arc::new(AtomicBool::new(false)),
            artist_scan_status: Arc::new(Mutex::new(ArtistScanProgress::default())),
            search_cache: Mutex::new(HashMap::new()),
            #[cfg(not(target_os = "android"))]
            tools: None,
        }
    }

    /// Invoked with the list of freshly downloaded audio files right after
    /// their folder has been queued for library scanning.
    pub fn with_on_downloaded(self, observer: DownloadedObserver) -> Self {
        *self.on_downloaded.lock().unwrap_or_else(|e| e.into_inner()) = Some(observer);
        self
    }

    /// Where artist pictures are kept (user data, not the cache).
    pub fn with_artist_images_dir(mut self, dir: PathBuf) -> Self {
        self.artist_images_dir = dir;
        self
    }

    /// Where downloaded copies of yt-dlp and ffmpeg live.
    #[cfg(not(target_os = "android"))]
    pub fn with_tools_dir(mut self, dir: PathBuf) -> Self {
        self.tools = Some(tools::ToolsDir::new(dir));
        self
    }

    #[cfg(not(target_os = "android"))]
    fn managed_ytdlp(&self) -> Option<PathBuf> {
        self.tools.as_ref()?.installed_ytdlp()
    }

    #[cfg(target_os = "android")]
    fn managed_ytdlp(&self) -> Option<PathBuf> {
        None
    }

    /// The app's own ffmpeg if it was installed, otherwise `ffmpeg` on PATH.
    /// Flatpak builds always use the runtime's ffmpeg.
    #[cfg(not(target_os = "android"))]
    pub fn resolve_ffmpeg_bin(&self) -> String {
        if crate::platform::is_flatpak() {
            return "ffmpeg".into();
        }
        self.tools
            .as_ref()
            .and_then(tools::ToolsDir::installed_ffmpeg)
            .map(|p| display_path(&p))
            .unwrap_or_else(|| "ffmpeg".into())
    }

    #[cfg(target_os = "android")]
    pub fn resolve_ffmpeg_bin(&self) -> String {
        String::new()
    }

    /// Downloads the official build of `tool` for this machine into the
    /// app's tools folder (see `tools`). Needs online features on.
    #[cfg(not(target_os = "android"))]
    pub async fn install_tool(
        &self,
        tool: tools::Tool,
        progress: &(dyn Fn(tools::InstallProgress) + Sync),
    ) -> Result<String, OnlineError> {
        if crate::platform::is_flatpak() {
            return Err(OnlineError::Message(
                "Downloadable helper tools are disabled in the Flatpak build; use the runtime tools instead."
                    .into(),
            ));
        }
        self.http(Feature::Online)?;
        let dir = self
            .tools
            .as_ref()
            .ok_or_else(|| OnlineError::Message("no folder for downloaded tools".into()))?;
        let net = Arc::clone(&self.net);
        let allowed = move || net.allowed(Feature::Online);
        let path = dir.install(tool, &allowed, progress).await?;
        Ok(display_path(&path))
    }

    /// The HTTP client for `feature`; every request of this service goes
    /// through here (or through the worker's own check), so the switches
    /// in Settings cannot be bypassed.
    fn http(&self, feature: Feature) -> Result<&reqwest::Client, OnlineError> {
        self.net
            .require(feature)
            .map_err(|_| OnlineError::Disabled)?;
        Ok(&self.client)
    }

    pub fn resolve_download_dir(&self, store: &SessionStore, lib: &Library) -> PathBuf {
        let can_write = |dir: &Path| -> bool {
            if std::fs::create_dir_all(dir).is_err() {
                return false;
            }
            let probe = dir.join(".neomodern_write_probe");
            if std::fs::write(&probe, b"").is_ok() {
                let _ = std::fs::remove_file(&probe);
                true
            } else {
                false
            }
        };

        if let Some(dir) = store.download_dir()
            && can_write(&dir)
        {
            return dir;
        }
        if let Ok(folders) = lib.folders()
            && let Some(first) = folders.first()
        {
            let p = PathBuf::from(&first.path);
            if can_write(&p) {
                return p;
            }
        }
        #[cfg(target_os = "android")]
        {
            let public_dir = PathBuf::from("/storage/emulated/0/Music/NeoModern");
            if can_write(&public_dir) {
                return public_dir;
            }
            self.default_download_dir.clone()
        }
        #[cfg(not(target_os = "android"))]
        {
            self.default_download_dir.clone()
        }
    }

    /// The yt-dlp to run: the path set in Settings, else the app's own
    /// downloaded copy, else `yt-dlp` on PATH. Flatpak builds never use a
    /// managed copy (they are not downloadable there).
    pub fn resolve_ytdlp_bin(&self, store: &SessionStore) -> String {
        let custom = store
            .ytdlp_path()
            .map(|p| display_path(&p))
            .filter(|s| !s.trim().is_empty())
            .filter(|custom| is_valid_ytdlp_binary_path(Path::new(custom)));
        if let Some(custom) = custom {
            return custom;
        }
        if !crate::platform::is_flatpak()
            && let Some(managed) = self.managed_ytdlp()
        {
            return display_path(&managed);
        }
        "yt-dlp".into()
    }

    pub fn remember_stream_cover(&self, url: &str, cover: Option<String>) {
        let Some(cover) = cover else { return };
        let mut map = self.stream_covers.lock().unwrap_or_else(|e| e.into_inner());
        if map.len() > 64 {
            map.clear();
        }
        map.insert(url.to_owned(), cover);
    }

    pub fn stream_cover(&self, path: &str) -> Option<String> {
        self.stream_covers
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(path)
            .cloned()
    }

    pub fn downloads(&self) -> Vec<DownloadJob> {
        self.jobs.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    pub fn clear_finished(&self) -> Vec<DownloadJob> {
        let mut jobs = self.jobs.lock().unwrap_or_else(|e| e.into_inner());
        jobs.retain(|j| matches!(j.state, DownloadState::Queued | DownloadState::Downloading));
        jobs.clone()
    }

    /// Cancels a queued or running download. Returns the job list, or `None`
    /// when the job is unknown or already finished.
    pub fn cancel_download(&self, id: u64) -> Option<Vec<DownloadJob>> {
        let snapshot = {
            let mut jobs = self.jobs.lock().unwrap_or_else(|e| e.into_inner());
            let job = jobs.iter_mut().find(|j| j.id == id)?;
            match job.state {
                DownloadState::Queued => {
                    job.state = DownloadState::Cancelled;
                }
                DownloadState::Downloading => {}
                _ => return None,
            }
            self.cancelled
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .insert(id);
            jobs.clone()
        };
        (self.on_jobs)(&snapshot);
        Some(snapshot)
    }

    pub fn next_id(&self) -> u64 {
        self.next_job_id.fetch_add(1, Ordering::Relaxed)
    }

    #[cfg(target_os = "android")]
    pub fn status(&self, store: &SessionStore, lib: &Library) -> OnlineStatus {
        let allowed = self.net.allowed(Feature::Online);
        OnlineStatus {
            ytdlp_available: allowed,
            ytdlp_version: allowed.then(|| "built-in (experimental)".into()),
            ffmpeg_available: false,
            download_dir: display_path(&self.resolve_download_dir(store, lib)),
            ytdlp_path: store.ytdlp_path().map(|p| display_path(&p)),
            can_install_tools: false,
            managed_ytdlp: false,
            managed_ffmpeg: false,
        }
    }

    #[cfg(not(target_os = "android"))]
    pub fn status(&self, store: &SessionStore, lib: &Library) -> OnlineStatus {
        if !self.net.allowed(Feature::Online) {
            // Do not even start yt-dlp: report the tools as unavailable.
            return OnlineStatus {
                ytdlp_available: false,
                ytdlp_version: None,
                ffmpeg_available: false,
                download_dir: display_path(&self.resolve_download_dir(store, lib)),
                ytdlp_path: store.ytdlp_path().map(|p| display_path(&p)),
                can_install_tools: false,
                managed_ytdlp: false,
                managed_ffmpeg: false,
            };
        }
        let ytdlp_bin = self.resolve_ytdlp_bin(store);
        let ffmpeg_bin = self.resolve_ffmpeg_bin();
        let ytdlp_version = command_first_line(&ytdlp_bin, &["--version"]);
        let ffmpeg_available = command_first_line(&ffmpeg_bin, &["-version"]).is_some();
        let flatpak = crate::platform::is_flatpak();
        let managed =
            |bin: &str, path: Option<PathBuf>| path.is_some_and(|p| display_path(&p) == bin);
        OnlineStatus {
            ytdlp_available: ytdlp_version.is_some(),
            ytdlp_version,
            ffmpeg_available,
            download_dir: display_path(&self.resolve_download_dir(store, lib)),
            ytdlp_path: store.ytdlp_path().map(|p| display_path(&p)),
            can_install_tools: !flatpak
                && self.tools.is_some()
                && tools::current_assets().is_some(),
            managed_ytdlp: !flatpak && managed(&ytdlp_bin, self.managed_ytdlp()),
            managed_ffmpeg: !flatpak
                && managed(
                    &ffmpeg_bin,
                    self.tools
                        .as_ref()
                        .and_then(tools::ToolsDir::installed_ffmpeg),
                ),
        }
    }

    fn cache_get_search(&self, key: &str) -> Option<SearchResults> {
        let now = std::time::Instant::now();
        let mut cache = self.search_cache.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((ts, res)) = cache.get(key) {
            if now.duration_since(*ts) < Duration::from_secs(15 * 60) {
                return Some(res.clone());
            }
            cache.remove(key);
        }
        None
    }

    fn cache_put_search(&self, key: String, results: &SearchResults) {
        let mut cache = self.search_cache.lock().unwrap_or_else(|e| e.into_inner());
        if cache.len() >= 30
            && let Some(oldest) = cache
                .iter()
                .min_by_key(|(_, (ts, _))| *ts)
                .map(|(k, _)| k.clone())
        {
            cache.remove(&oldest);
        }
        cache.insert(key, (std::time::Instant::now(), results.clone()));
    }

    /// Returns local autocomplete suggestions from previously cached online
    /// search results (artists, albums, tracks, playlists) with zero network calls.
    pub fn cached_suggestions(&self, query: &str, limit: usize) -> Vec<String> {
        let q = query.trim();
        if q.chars().count() < 2 || limit == 0 {
            return Vec::new();
        }
        let q_key = fold_artist_key(q);
        if q_key.is_empty() {
            return Vec::new();
        }
        let cache = self.search_cache.lock().unwrap_or_else(|e| e.into_inner());
        let mut prefix_hits = Vec::new();
        let mut sub_hits = Vec::new();
        let mut seen = std::collections::HashSet::new();

        let mut consider = |raw: &str| {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                return;
            }
            let key = fold_artist_key(trimmed);
            if key.is_empty() || key == q_key || !key.contains(&q_key) {
                return;
            }
            if !seen.insert(key.clone()) {
                return;
            }
            if key.starts_with(&q_key) {
                prefix_hits.push(trimmed.to_owned());
            } else {
                sub_hits.push(trimmed.to_owned());
            }
        };

        for (_, results) in cache.values() {
            for a in &results.artists {
                consider(&a.name);
            }
            for a in &results.albums {
                consider(&a.title);
            }
            for t in &results.tracks {
                consider(&t.title);
            }
        }

        prefix_hits.sort_by_key(|s| s.to_lowercase());
        sub_hits.sort_by_key(|s| s.to_lowercase());
        prefix_hits.extend(sub_hits);
        prefix_hits.truncate(limit);
        prefix_hits
    }

    #[cfg(target_os = "android")]
    pub async fn search(
        &self,
        query: &str,
        _ytdlp_bin: &str,
    ) -> Result<SearchResults, OnlineError> {
        let client = self.http(Feature::Online)?.clone();
        let q = query.trim();
        if q.is_empty() {
            return Ok(SearchResults::default());
        }
        if is_http_url(q) {
            if let Some(mut results) = resolve_deezer_url(&client, q).await? {
                self.cache_search_covers(&mut results).await;
                return Ok(results);
            }
            if let Some(mut results) = resolve_spotify_playlist_url(&client, q).await? {
                self.cache_search_covers(&mut results).await;
                return Ok(results);
            }
            if let Some(mut results) = resolve_innertube_playlist_url(&client, q).await? {
                self.cache_search_covers(&mut results).await;
                return Ok(results);
            }
            return Err(OnlineError::Message(
                "Unsupported URL on Android; paste a Spotify, YouTube Music, or Deezer playlist link."
                    .into(),
            ));
        }
        let cache_key = q.to_lowercase();
        if let Some(hit) = self.cache_get_search(&cache_key) {
            return Ok(hit);
        }
        let client_artists = client.clone();
        let q_artists = q.to_owned();
        let artists_handle = tokio::task::spawn(async move {
            fetch_deezer_artists(&client_artists, &q_artists)
                .await
                .unwrap_or_default()
        });
        let client_itunes = client.clone();
        let q_itunes = q.to_owned();
        let itunes_handle =
            tokio::task::spawn(async move { fetch_itunes_albums(&client_itunes, &q_itunes).await });
        let client_dz_alb = client.clone();
        let q_dz_alb = q.to_owned();
        let dz_albums_handle = tokio::task::spawn(async move {
            fetch_deezer_albums(&client_dz_alb, &q_dz_alb)
                .await
                .unwrap_or_default()
        });
        let client_dz_pl = client.clone();
        let q_dz_pl = q.to_owned();
        let dz_playlists_handle = tokio::task::spawn(async move {
            fetch_deezer_playlists(&client_dz_pl, &q_dz_pl)
                .await
                .unwrap_or_default()
        });
        let client_tracks = client.clone();
        let covers_dir = self.covers_dir.clone();
        let q_tracks = q.to_owned();
        let tracks_handle = tokio::task::spawn(async move {
            fetch_innertube_tracks(&client_tracks, &covers_dir, &q_tracks).await
        });
        let tracks_res = tracks_handle
            .await
            .map_err(|e| OnlineError::Message(e.to_string()))?;
        let itunes_res = itunes_handle
            .await
            .map_err(|e| OnlineError::Message(e.to_string()))?;
        let artists = artists_handle.await.ok().unwrap_or_default();
        let dz_albums = dz_albums_handle.await.ok().unwrap_or_default();
        let dz_playlists = dz_playlists_handle.await.ok().unwrap_or_default();
        let (itunes_albums, tracks) = match (itunes_res, tracks_res) {
            (Ok(a), Ok(t)) => (a, t),
            (Ok(a), Err(e)) => {
                log::warn!("innertube search failed, returning album results only: {e}");
                (a, Vec::new())
            }
            (Err(e), Ok(t)) => {
                log::warn!("iTunes album search failed, returning track results only: {e}");
                (Vec::new(), t)
            }
            (Err(_), Err(e))
                if artists.is_empty() && dz_albums.is_empty() && dz_playlists.is_empty() =>
            {
                return Err(e);
            }
            (Err(_), Err(_)) => (Vec::new(), Vec::new()),
        };
        let mut albums = rank_and_clean_online_albums(q, itunes_albums, dz_albums);
        albums.extend(rank_online_playlists(q, dz_playlists));
        let tracks = rank_and_clean_online_tracks(q, tracks);
        let mut results = SearchResults {
            artists,
            albums,
            tracks,
        };
        self.cache_search_covers(&mut results).await;
        self.cache_put_search(cache_key, &results);
        Ok(results)
    }

    #[cfg(not(target_os = "android"))]
    pub async fn search(&self, query: &str, ytdlp_bin: &str) -> Result<SearchResults, OnlineError> {
        let client = self.http(Feature::Online)?.clone();
        let q = query.trim();
        if q.is_empty() {
            return Ok(SearchResults::default());
        }
        if is_http_url(q) {
            if let Some(mut results) = resolve_deezer_url(&client, q).await? {
                self.cache_search_covers(&mut results).await;
                return Ok(results);
            }
            if let Some(mut results) = resolve_spotify_playlist_url(&client, q).await? {
                self.cache_search_covers(&mut results).await;
                return Ok(results);
            }
            let url = q.to_owned();
            let bin = ytdlp_bin.to_owned();
            let ytdlp_res = tokio::task::spawn_blocking(move || {
                let raw =
                    run_ytdlp_json(&bin, &["--flat-playlist", "--dump-single-json", "--", &url])?;
                parse_ytdlp_flat_json(&raw, Some(&url))
            })
            .await
            .map_err(|e| OnlineError::Message(e.to_string()))?;
            let mut results = match ytdlp_res {
                Ok(r) => r,
                Err(e) => {
                    if let Some(r) = resolve_innertube_playlist_url(&client, q).await? {
                        r
                    } else {
                        return Err(e);
                    }
                }
            };
            self.cache_search_covers(&mut results).await;
            return Ok(results);
        }

        let cache_key = q.to_lowercase();
        if let Some(hit) = self.cache_get_search(&cache_key) {
            return Ok(hit);
        }

        let client_artists = client.clone();
        let q_artists = q.to_owned();
        let artists_handle = tokio::task::spawn(async move {
            fetch_deezer_artists(&client_artists, &q_artists)
                .await
                .unwrap_or_default()
        });

        let client_itunes = client.clone();
        let q_itunes = q.to_owned();
        let itunes_handle =
            tokio::task::spawn(async move { fetch_itunes_albums(&client_itunes, &q_itunes).await });

        let client_dz_alb = client.clone();
        let q_dz_alb = q.to_owned();
        let dz_albums_handle = tokio::task::spawn(async move {
            fetch_deezer_albums(&client_dz_alb, &q_dz_alb)
                .await
                .unwrap_or_default()
        });

        let client_dz_pl = client.clone();
        let q_dz_pl = q.to_owned();
        let dz_playlists_handle = tokio::task::spawn(async move {
            fetch_deezer_playlists(&client_dz_pl, &q_dz_pl)
                .await
                .unwrap_or_default()
        });

        let bin = ytdlp_bin.to_owned();
        let q_tracks = q.to_owned();
        let tracks_handle = tokio::task::spawn_blocking(move || {
            let target = format!("ytsearch12:{q_tracks}");
            let raw = run_ytdlp_json(
                &bin,
                &[
                    "--flat-playlist",
                    "--dump-single-json",
                    "--default-search",
                    "ytsearch",
                    &target,
                ],
            )?;
            parse_ytdlp_flat_json(&raw, None)
        });

        let tracks_res = tracks_handle
            .await
            .map_err(|e| OnlineError::Message(e.to_string()))?;
        let itunes_res = itunes_handle
            .await
            .map_err(|e| OnlineError::Message(e.to_string()))?;
        let artists = artists_handle.await.ok().unwrap_or_default();
        let dz_albums = dz_albums_handle.await.ok().unwrap_or_default();
        let dz_playlists = dz_playlists_handle.await.ok().unwrap_or_default();

        let (itunes_albums, tracks) = match (itunes_res, tracks_res) {
            (Ok(a), Ok(t)) => (a, t.tracks),
            (Ok(a), Err(e)) => {
                log::warn!("yt-dlp search failed, returning album results only: {e}");
                (a, Vec::new())
            }
            (Err(e), Ok(t)) => {
                log::warn!("iTunes album search failed, returning track results only: {e}");
                (Vec::new(), t.tracks)
            }
            (Err(_), Err(e))
                if artists.is_empty() && dz_albums.is_empty() && dz_playlists.is_empty() =>
            {
                return Err(e);
            }
            (Err(_), Err(_)) => (Vec::new(), Vec::new()),
        };

        let mut albums = rank_and_clean_online_albums(q, itunes_albums, dz_albums);
        albums.extend(rank_online_playlists(q, dz_playlists));
        let tracks = rank_and_clean_online_tracks(q, tracks);
        let mut results = SearchResults {
            artists,
            albums,
            tracks,
        };
        self.cache_search_covers(&mut results).await;
        self.cache_put_search(cache_key, &results);
        Ok(results)
    }

    pub async fn album_detail(
        &self,
        album: &OnlineAlbum,
        #[cfg_attr(target_os = "android", allow(unused_variables))] ytdlp_bin: &str,
    ) -> Result<OnlineAlbumDetail, OnlineError> {
        let client = self.http(Feature::Online)?;
        let mut detail = if let Some(cid) = album.id.strip_prefix("itunes:") {
            fetch_itunes_album_detail(client, cid, album).await?
        } else if let Some(did) = album.id.strip_prefix("deezer-album:") {
            fetch_deezer_album_detail(client, did, album).await?
        } else if let Some(pid) = album.id.strip_prefix("deezer-playlist:") {
            fetch_deezer_playlist_detail(client, pid, album).await?
        } else if let Some(spid) = album.id.strip_prefix("spotify-playlist:") {
            let src = album
                .source_url
                .clone()
                .unwrap_or_else(|| format!("https://open.spotify.com/playlist/{spid}"));
            fetch_spotify_playlist(client, spid, &src).await?
        } else {
            #[cfg(target_os = "android")]
            {
                return Err(OnlineError::Unsupported);
            }
            #[cfg(not(target_os = "android"))]
            {
                let url = album
                    .source_url
                    .clone()
                    .or_else(|| album.id.strip_prefix("ytpl:").map(str::to_owned))
                    .ok_or_else(|| OnlineError::Message("missing album source".into()))?;
                if !is_http_url(&url) {
                    return Err(OnlineError::Message("invalid album source URL".into()));
                }
                let url = url.trim().to_owned();
                let bin = ytdlp_bin.to_owned();
                let raw = tokio::task::spawn_blocking(move || {
                    run_ytdlp_json(&bin, &["--flat-playlist", "--dump-single-json", "--", &url])
                })
                .await
                .map_err(|e| OnlineError::Message(e.to_string()))??;
                let parsed = parse_ytdlp_flat_json(&raw, album.source_url.as_deref())?;
                let resolved_album = parsed
                    .albums
                    .into_iter()
                    .next()
                    .unwrap_or_else(|| album.clone());
                OnlineAlbumDetail {
                    album: resolved_album,
                    tracks: parsed.tracks,
                }
            }
        };

        if detail.album.cover.is_none()
            && let Some(url) = detail.album.cover_url.clone()
        {
            detail.album.cover = ensure_cached_cover(client, &self.covers_dir, &url).await;
        }
        let album_cover = detail.album.cover.clone();
        let album_cover_url = detail.album.cover_url.clone();
        for t in &mut detail.tracks {
            if t.cover.is_none() {
                t.cover = album_cover.clone();
            }
            if t.cover_url.is_none() {
                t.cover_url = album_cover_url.clone();
            }
        }
        Ok(detail)
    }

    #[cfg(target_os = "android")]
    pub async fn resolve_stream(
        &self,
        track: &OnlineTrack,
        _ytdlp_bin: &str,
    ) -> Result<(String, Option<String>), OnlineError> {
        let client = self.http(Feature::Online)?;
        let cover = match (&track.cover, &track.cover_url) {
            (Some(c), _) => Some(c.clone()),
            (None, Some(url)) => ensure_cached_cover(client, &self.covers_dir, url).await,
            (None, None) => None,
        };
        let (stream_url, _len, _dur) = resolve_innertube_m4a(client, track).await?;
        self.remember_stream_cover(&stream_url, cover.clone());
        Ok((stream_url, cover))
    }

    #[cfg(not(target_os = "android"))]
    pub async fn resolve_stream(
        &self,
        track: &OnlineTrack,
        ytdlp_bin: &str,
    ) -> Result<(String, Option<String>), OnlineError> {
        let client = self.http(Feature::Online)?;
        let cover = match (&track.cover, &track.cover_url) {
            (Some(c), _) => Some(c.clone()),
            (None, Some(url)) => ensure_cached_cover(client, &self.covers_dir, url).await,
            (None, None) => None,
        };
        let bin = ytdlp_bin.to_owned();
        let track = track.clone();
        let stream_url = tokio::task::spawn_blocking(move || {
            let target = pick_source(&bin, &track);
            let args = resolve_stream_args(&target);
            let out = run_ytdlp_lines(&bin, &args, YTDLP_RESOLVE_TIMEOUT, &|| false)?;
            out.into_iter()
                .find(|l| !l.trim().is_empty())
                .ok_or_else(|| OnlineError::Message("yt-dlp did not return a stream URL".into()))
        })
        .await
        .map_err(|e| OnlineError::Message(e.to_string()))??;
        self.remember_stream_cover(&stream_url, cover.clone());
        Ok((stream_url, cover))
    }

    pub fn enqueue_download(
        &self,
        req: DownloadRequest,
        store: &SessionStore,
        lib: &Arc<Library>,
    ) -> Result<DownloadJob, OnlineError> {
        self.http(Feature::Online)?;
        if req.tracks.is_empty() {
            return Err(OnlineError::Message("no tracks to download".into()));
        }
        // Deduplicate active jobs: if the same track/album is already queued
        // or downloading, return the existing job instead of downloading twice.
        {
            let jobs = self.jobs.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(existing) = jobs.iter().find(|j| {
                matches!(j.state, DownloadState::Queued | DownloadState::Downloading)
                    && j.kind == req.kind
                    && j.title.trim().eq_ignore_ascii_case(req.title.trim())
                    && j.artist.trim().eq_ignore_ascii_case(req.artist.trim())
            }) {
                return Ok(existing.clone());
            }
        }
        let download_dir = self.resolve_download_dir(store, lib);
        let ytdlp_bin = self.resolve_ytdlp_bin(store);
        let ffmpeg_bin = self.resolve_ffmpeg_bin();
        let job_id = self.next_id();
        let job = DownloadJob {
            id: job_id,
            kind: req.kind,
            title: req.title,
            artist: req.artist,
            cover: req.cover,
            state: DownloadState::Queued,
            done_tracks: 0,
            total_tracks: req.tracks.len(),
            current_track: None,
            error: None,
            output_dir: Some(display_path(&download_dir)),
        };

        let snapshot = {
            let mut jobs = self.jobs.lock().unwrap_or_else(|e| e.into_inner());
            jobs.insert(0, job.clone());
            trim_finished_jobs(&mut jobs);
            jobs.clone()
        };
        (self.on_jobs)(&snapshot);

        self.worker_tx
            .send(DownloadWork {
                job_id,
                tracks: req.tracks,
                download_dir,
                ytdlp_bin,
                ffmpeg_bin,
                lib: Arc::clone(lib),
            })
            .map_err(|_| OnlineError::Message("download worker is not running".into()))?;
        Ok(job)
    }

    async fn cache_search_covers(&self, results: &mut SearchResults) {
        let Ok(client) = self.http(Feature::Online).cloned() else {
            return;
        };
        let mut handles = Vec::new();
        for a in results.albums.iter().take(26) {
            if a.cover.is_none()
                && let Some(url) = a.cover_url.clone()
            {
                let client = client.clone();
                let dir = self.covers_dir.clone();
                handles.push(tokio::task::spawn(async move {
                    let cached = ensure_cached_cover(&client, &dir, &url).await;
                    (url, cached)
                }));
            }
        }
        let mut resolved = HashMap::new();
        for h in handles {
            if let Ok((url, Some(path))) = h.await {
                resolved.insert(url, path);
            }
        }
        for a in &mut results.albums {
            if a.cover.is_none()
                && let Some(url) = &a.cover_url
                && let Some(path) = resolved.get(url)
            {
                a.cover = Some(path.clone());
            }
        }
    }

    /// Portrait, bio and missing albums of an artist: what `artists_meta`
    /// holds, topped up from the internet when the entry is stale or
    /// incomplete. With the artist-info feature off (or offline mode on)
    /// only the cache is returned: no request, and the cache entry (with its
    /// `fetched_at`) stays untouched.
    pub async fn artist_info(
        &self,
        lib: &Library,
        name: &str,
        prefer_tr: bool,
    ) -> Result<ArtistOnlineInfo, String> {
        let existing = lib.artist_meta(name).map_err(|e| e.to_string())?;
        let now = unix_now();
        let fresh = existing
            .as_ref()
            .is_some_and(|m| now.saturating_sub(m.fetched_at) < 30 * 86_400);
        let cached_image = existing
            .as_ref()
            .and_then(|m| m.image.clone())
            .filter(|p| Path::new(p).exists());
        let cached_bio = existing.as_ref().and_then(|m| m.bio.clone());
        let cached_albums = parse_cached_online_albums(
            existing
                .as_ref()
                .and_then(|m| m.online_albums_json.as_deref()),
        );
        if !self.net.allowed(Feature::ArtistInfo) {
            return Ok(ArtistOnlineInfo {
                image: cached_image,
                bio: cached_bio,
                albums: cached_albums,
            });
        }
        let need_image = !fresh || cached_image.is_none();
        let need_bio = !fresh || cached_bio.is_none();
        let need_albums = !fresh || cached_albums.is_empty();

        if !need_image && !need_bio && !need_albums {
            return Ok(ArtistOnlineInfo {
                image: cached_image,
                bio: cached_bio,
                albums: cached_albums,
            });
        }

        let fetched = self
            .enrich_artist(name, prefer_tr, need_image, need_bio, need_albums)
            .await;

        let final_image = fetched.image.or(cached_image);
        let final_bio = fetched.bio.or(cached_bio);
        let final_albums = if !fetched.albums.is_empty() {
            fetched.albums
        } else {
            cached_albums
        };
        if final_image.is_some() || final_bio.is_some() {
            let _ = lib.save_artist_meta(name, final_image.as_deref(), final_bio.as_deref());
        }
        if !final_albums.is_empty()
            && let Ok(json) = serde_json::to_string(&final_albums)
        {
            let _ = lib.save_artist_online_albums(name, &json);
        }
        Ok(ArtistOnlineInfo {
            image: final_image,
            bio: final_bio,
            albums: final_albums,
        })
    }

    pub async fn enrich_artist(
        &self,
        artist: &str,
        prefer_tr: bool,
        need_image: bool,
        need_bio: bool,
        need_albums: bool,
    ) -> ArtistOnlineInfo {
        let q = artist.trim();
        if q.is_empty() {
            return ArtistOnlineInfo::default();
        }
        // Switched off: nothing is fetched (the caller keeps what is cached).
        let Ok(client) = self.http(Feature::ArtistInfo).cloned() else {
            return ArtistOnlineInfo::default();
        };
        let c_alb = client.clone();
        let q_alb = q.to_owned();
        let h_alb = tokio::task::spawn(async move {
            if !need_albums {
                return Vec::new();
            }
            let by_artist = fetch_itunes_artist_albums(&c_alb, &q_alb)
                .await
                .ok()
                .unwrap_or_default();
            if !by_artist.is_empty() {
                return by_artist;
            }
            fetch_itunes_albums(&c_alb, &q_alb)
                .await
                .ok()
                .unwrap_or_default()
        });

        let (image, bio, _complete) = self
            .fetch_artist_image_and_bio(&client, q, prefer_tr, need_image, need_bio)
            .await;
        let raw_albums = h_alb.await.ok().unwrap_or_default();

        let q_key = fold_artist_key(q);
        let mut seen_titles = std::collections::HashSet::new();
        let filtered: Vec<OnlineAlbum> = raw_albums
            .into_iter()
            .filter(|a| {
                let ak = fold_artist_key(&a.artist);
                !ak.is_empty()
                    && !q_key.is_empty()
                    && (ak == q_key || ak.contains(&q_key) || q_key.contains(&ak))
            })
            .filter(|a| seen_titles.insert(fold_artist_key(&a.title)))
            .collect();
        let mut results = SearchResults {
            artists: Vec::new(),
            albums: filtered,
            tracks: Vec::new(),
        };
        self.cache_search_covers(&mut results).await;

        ArtistOnlineInfo {
            image,
            bio,
            albums: results.albums,
        }
    }

    /// Returns `(image, bio, complete)`. `complete` is false when a lookup
    /// hit a transport error, a rate limit or a server error, so the absence
    /// of a result says nothing about the artist.
    async fn fetch_artist_image_and_bio(
        &self,
        client: &reqwest::Client,
        q: &str,
        prefer_tr: bool,
        need_image: bool,
        need_bio: bool,
    ) -> (Option<String>, Option<String>, bool) {
        let c1 = client.clone();
        let c2 = client.clone();
        let q1 = q.to_owned();
        let q2 = q.to_owned();

        let h_img = tokio::task::spawn(async move {
            if !need_image {
                return Ok(None);
            }
            fetch_deezer_artist_image(&c1, &q1).await
        });
        let h_bio = tokio::task::spawn(async move {
            if !need_bio {
                return (None, true);
            }
            fetch_wikipedia_bio(&c2, &q2, prefer_tr).await
        });

        let img_lookup = h_img.await.unwrap_or(Err(()));
        let (bio, bio_complete) = h_bio.await.unwrap_or((None, false));
        let mut complete = bio_complete && img_lookup.is_ok();
        let image = match img_lookup {
            Ok(Some(url)) => {
                let cached = ensure_cached_cover(client, &self.artist_images_dir, &url).await;
                complete &= cached.is_some();
                cached
            }
            _ => None,
        };
        (image, bio, complete)
    }

    pub fn artist_scan_status(&self) -> ArtistScanProgress {
        self.artist_scan_status
            .lock()
            .map(|s| s.clone())
            .unwrap_or_default()
    }

    pub fn cancel_artist_scan(&self) {
        self.artist_scan_cancel.store(true, Ordering::SeqCst);
    }

    /// Walks library artists in the background, caching photos and bios.
    /// When `force` is false, artists already checked in the last 30 days are
    /// skipped unless their cached cover file is missing from disk.
    pub fn start_artist_scan(
        self: &Arc<Self>,
        lib: Arc<Library>,
        force: bool,
        prefer_tr: bool,
        on_library_changed: Arc<dyn Fn(u64) + Send + Sync>,
        on_artist_scan: Arc<dyn Fn(ArtistScanProgress) + Send + Sync>,
    ) -> Result<ArtistScanProgress, String> {
        self.net
            .require(Feature::ArtistInfo)
            .map_err(str::to_owned)?;
        // Check and claim under one lock acquisition so two quick calls
        // cannot both start a scan.
        {
            let mut status = self
                .artist_scan_status
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if status.scanning {
                return Ok(status.clone());
            }
            *status = ArtistScanProgress {
                scanning: true,
                ..ArtistScanProgress::default()
            };
            self.artist_scan_cancel.store(false, Ordering::SeqCst);
        }
        // Resets `scanning` (and publishes the final state) however this
        // function or the spawned task ends, including a panic.
        let guard = ScanGuard {
            status: Arc::clone(&self.artist_scan_status),
            on_artist_scan: Arc::clone(&on_artist_scan),
        };

        let names = lib.all_artist_names().map_err(|e| e.to_string())?;
        let now = unix_now();
        let mut targets: Vec<ScanTarget> = Vec::new();
        for name in names {
            let trimmed = name.trim();
            if trimmed.is_empty() {
                continue;
            }
            let existing = lib.artist_meta(trimmed).ok().flatten();
            let fresh = existing
                .as_ref()
                .is_some_and(|m| now.saturating_sub(m.fetched_at) < 30 * 86_400);
            let raw_image = existing.as_ref().and_then(|m| m.image.clone());
            let image_missing = raw_image.as_deref().is_some_and(|p| !Path::new(p).exists());
            let cached_image = raw_image.filter(|p| Path::new(p).exists());
            let cached_bio = existing.as_ref().and_then(|m| m.bio.clone());
            let need_image = force || image_missing || (cached_image.is_none() && !fresh);
            let need_bio = force || (cached_bio.is_none() && !fresh);
            if need_image || need_bio {
                targets.push(ScanTarget {
                    name: trimmed.to_owned(),
                    cached_image,
                    cached_bio,
                    need_image,
                    need_bio,
                });
            }
        }

        if targets.is_empty() {
            let done = ArtistScanProgress::default();
            self.publish_artist_scan(&on_artist_scan, done.clone());
            return Ok(done);
        }

        let initial = ArtistScanProgress {
            scanning: true,
            done: 0,
            total: targets.len() as u32,
            updated: 0,
            current_artist: Some(targets[0].name.clone()),
            cancelled: false,
            error: None,
        };
        self.publish_artist_scan(&on_artist_scan, initial.clone());

        let service = Arc::clone(self);
        tokio::spawn(async move {
            let _guard = guard;
            service
                .run_artist_scan(lib, targets, prefer_tr, on_library_changed, on_artist_scan)
                .await;
        });

        Ok(initial)
    }

    async fn run_artist_scan(
        &self,
        lib: Arc<Library>,
        targets: Vec<ScanTarget>,
        prefer_tr: bool,
        on_library_changed: Arc<dyn Fn(u64) + Send + Sync>,
        on_artist_scan: Arc<dyn Fn(ArtistScanProgress) + Send + Sync>,
    ) {
        let total = targets.len() as u32;
        let mut done: u32 = 0;
        let mut updated: u32 = 0;
        let mut cancelled = false;
        let mut error: Option<String> = None;

        for (idx, target) in targets.into_iter().enumerate() {
            let ScanTarget {
                name,
                cached_image,
                cached_bio,
                need_image: need_img,
                need_bio,
            } = target;
            if self.artist_scan_cancel.load(Ordering::SeqCst) {
                cancelled = true;
                break;
            }
            let Ok(client) = self.http(Feature::ArtistInfo).cloned() else {
                error = Some(OnlineError::Disabled.to_string());
                break;
            };
            self.publish_artist_scan(
                &on_artist_scan,
                ArtistScanProgress {
                    scanning: true,
                    done,
                    total,
                    updated,
                    current_artist: Some(name.clone()),
                    cancelled: false,
                    error: None,
                },
            );

            let (img, bio, complete) = self
                .fetch_artist_image_and_bio(&client, &name, prefer_tr, need_img, need_bio)
                .await;
            let got_new = img.is_some() || bio.is_some();
            let final_image = img.or(cached_image);
            let final_bio = bio.or(cached_bio);
            // Saving stamps `fetched_at`; only do that when the lookups
            // really completed, so failures are retried by the next scan.
            if complete {
                let _ = lib.save_artist_meta(&name, final_image.as_deref(), final_bio.as_deref());
            }

            done += 1;
            if got_new {
                updated += 1;
            }
            self.publish_artist_scan(
                &on_artist_scan,
                ArtistScanProgress {
                    scanning: true,
                    done,
                    total,
                    updated,
                    current_artist: Some(name),
                    cancelled: false,
                    error: None,
                },
            );

            if idx + 1 < total as usize && !self.artist_scan_cancel.load(Ordering::SeqCst) {
                tokio::time::sleep(Duration::from_millis(200)).await;
            }
        }

        let finished = ArtistScanProgress {
            scanning: false,
            done,
            total,
            updated,
            current_artist: None,
            cancelled,
            error,
        };
        self.publish_artist_scan(&on_artist_scan, finished);
        if updated > 0 {
            let version = lib.bump();
            on_library_changed(version);
        }
    }

    fn publish_artist_scan(
        &self,
        on_artist_scan: &Arc<dyn Fn(ArtistScanProgress) + Send + Sync>,
        progress: ArtistScanProgress,
    ) {
        if let Ok(mut guard) = self.artist_scan_status.lock() {
            *guard = progress.clone();
        }
        on_artist_scan(progress);
    }
}

/// One artist queued for the background scan.
struct ScanTarget {
    name: String,
    cached_image: Option<String>,
    cached_bio: Option<String>,
    need_image: bool,
    need_bio: bool,
}

/// Ends a scan: if the status still says `scanning` when this drops (early
/// return or panic), it is reset and a final `artist://scan` event goes out.
struct ScanGuard {
    status: Arc<Mutex<ArtistScanProgress>>,
    on_artist_scan: Arc<dyn Fn(ArtistScanProgress) + Send + Sync>,
}

impl Drop for ScanGuard {
    fn drop(&mut self) {
        let final_state = {
            let mut status = self.status.lock().unwrap_or_else(|e| e.into_inner());
            if !status.scanning {
                return;
            }
            status.scanning = false;
            status.current_artist = None;
            status.clone()
        };
        (self.on_artist_scan)(final_state);
    }
}

fn unix_now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

pub(crate) fn parse_deezer_artist_image(json: &str, wanted: &str) -> Option<String> {
    let val: serde_json::Value = serde_json::from_str(json).ok()?;
    let data = val.get("data")?.as_array()?;
    let wanted_low = wanted.trim().to_lowercase();
    let picked = data
        .iter()
        .find(|item| {
            item.get("name")
                .and_then(|v| v.as_str())
                .is_some_and(|n| n.trim().to_lowercase() == wanted_low)
        })
        .or_else(|| data.first())?;
    for key in ["picture_xl", "picture_big", "picture_medium"] {
        if let Some(url) = picked.get(key).and_then(|v| v.as_str())
            && !url.is_empty()
            && !url.contains("artist//")
        {
            return Some(url.to_owned());
        }
    }
    None
}

pub(crate) fn parse_wikipedia_bio(json: &str) -> Option<String> {
    let val: serde_json::Value = serde_json::from_str(json).ok()?;
    if val.get("type").and_then(|v| v.as_str()) == Some("disambiguation") {
        return None;
    }
    let desc = val
        .get("description")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_lowercase();
    let extract = val.get("extract").and_then(|v| v.as_str())?.trim();
    if extract.is_empty() {
        return None;
    }
    let hay = format!("{desc} {}", extract.to_lowercase());
    let music_words = [
        "singer",
        "band",
        "musician",
        "rapper",
        "songwriter",
        "composer",
        "rock",
        "pop",
        "hip hop",
        "jazz",
        "album",
        "discography",
        "şarkıcı",
        "müzisyen",
        "müzik",
        "grubu",
        "albüm",
        "sanatçı",
        "besteci",
        "solist",
    ];
    if !music_words.iter().any(|w| hay.contains(w)) {
        return None;
    }
    Some(trim_bio(extract, 380))
}

fn trim_bio(text: &str, max_chars: usize) -> String {
    let single = text.split_whitespace().collect::<Vec<_>>().join(" ");
    if single.chars().count() <= max_chars {
        return single;
    }
    let prefix: String = single.chars().take(max_chars).collect();
    if let Some(dot) = prefix.rfind(". ")
        && dot > max_chars / 2
    {
        return prefix[..=dot].to_owned();
    }
    format!("{}…", prefix.trim_end())
}

/// `Err(())` means the lookup did not complete (transport or HTTP failure);
/// `Ok(None)` is a genuine "nothing found" answer.
async fn fetch_deezer_artist_image(
    client: &reqwest::Client,
    artist: &str,
) -> Result<Option<String>, ()> {
    let resp = client
        .get("https://api.deezer.com/search/artist")
        .query(&[("q", artist), ("limit", "5")])
        .send()
        .await
        .map_err(|_| ())?;
    if !resp.status().is_success() {
        return Err(());
    }
    let text = crate::net::read_text_limited(resp, MAX_SMALL_JSON_BYTES)
        .await
        .map_err(|_| ())?;
    Ok(parse_deezer_artist_image(&text, artist))
}

/// Returns the bio and whether every lookup that mattered completed.
async fn fetch_wikipedia_bio(
    client: &reqwest::Client,
    artist: &str,
    prefer_tr: bool,
) -> (Option<String>, bool) {
    let langs: &[(&str, &str)] = if prefer_tr {
        &[("tr", "müzik"), ("en", "musician band singer")]
    } else {
        &[("en", "musician band singer")]
    };
    let mut complete = true;
    for (lang, hint) in langs {
        let (bio, ok) = fetch_wiki_for_lang(client, lang, artist, hint).await;
        if bio.is_some() {
            return (bio, true);
        }
        complete &= ok;
    }
    (None, complete)
}

async fn fetch_wiki_for_lang(
    client: &reqwest::Client,
    lang: &str,
    artist: &str,
    hint: &str,
) -> (Option<String>, bool) {
    let mut complete = true;
    // First try direct summary; if ambiguous/non-musician, fall back to Wiki search + hint.
    let mut candidates = vec![artist.to_owned()];
    let search_q = format!("{artist} {hint}");
    let search = client
        .get(format!("https://{lang}.wikipedia.org/w/api.php"))
        .query(&[
            ("action", "query"),
            ("list", "search"),
            ("srsearch", search_q.as_str()),
            ("srlimit", "3"),
            ("format", "json"),
        ])
        .send()
        .await;
    match search {
        Ok(resp) if resp.status().is_success() => {
            if let Ok(text) = crate::net::read_text_limited(resp, MAX_SMALL_JSON_BYTES).await
                && let Ok(val) = serde_json::from_str::<serde_json::Value>(&text)
                && let Some(items) = val.pointer("/query/search").and_then(|v| v.as_array())
            {
                for item in items {
                    if let Some(title) = item.get("title").and_then(|v| v.as_str())
                        && !candidates.iter().any(|c| c.eq_ignore_ascii_case(title))
                    {
                        candidates.push(title.to_owned());
                    }
                }
            } else {
                complete = false;
            }
        }
        _ => complete = false,
    }

    for title in candidates.into_iter().take(4) {
        let slug = url_encode_segment(&title.replace(' ', "_"));
        let url = format!("https://{lang}.wikipedia.org/api/rest_v1/page/summary/{slug}");
        let Ok(resp) = client.get(&url).send().await else {
            complete = false;
            continue;
        };
        if !resp.status().is_success() {
            // 404 is a genuine "no such page"; anything else (429, 5xx) is not.
            if resp.status() != reqwest::StatusCode::NOT_FOUND {
                complete = false;
            }
            continue;
        }
        let Ok(body) = crate::net::read_text_limited(resp, MAX_SMALL_JSON_BYTES).await else {
            complete = false;
            continue;
        };
        if let Some(bio) = parse_wikipedia_bio(&body) {
            return (Some(bio), true);
        }
    }
    (None, complete)
}

fn url_encode_segment(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char);
            }
            _ => {
                let hex = |n: u8| {
                    char::from_digit(u32::from(n), 16)
                        .unwrap_or('0')
                        .to_ascii_uppercase()
                };
                out.push('%');
                out.push(hex(b >> 4));
                out.push(hex(b & 0xF));
            }
        }
    }
    out
}

fn trim_finished_jobs(jobs: &mut Vec<DownloadJob>) {
    while jobs.len() > MAX_KEPT_JOBS {
        if let Some(pos) = jobs.iter().rposition(|j| {
            matches!(
                j.state,
                DownloadState::Done | DownloadState::Failed | DownloadState::Cancelled
            )
        }) {
            jobs.remove(pos);
        } else {
            break;
        }
    }
}

fn update_job(
    jobs: &Mutex<Vec<DownloadJob>>,
    on_jobs: &JobsObserver,
    job_id: u64,
    f: impl FnOnce(&mut DownloadJob),
) {
    let snapshot = {
        let mut list = jobs.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(job) = list.iter_mut().find(|j| j.id == job_id) {
            f(job);
        }
        list.clone()
    };
    on_jobs(&snapshot);
}

#[allow(clippy::too_many_arguments)]
fn download_worker(
    rx: mpsc::Receiver<DownloadWork>,
    jobs: Arc<Mutex<Vec<DownloadJob>>>,
    cancelled: Arc<Mutex<HashSet<u64>>>,
    on_jobs: JobsObserver,
    on_downloaded: Arc<Mutex<Option<DownloadedObserver>>>,
    covers_dir: PathBuf,
    client: reqwest::Client,
    net: Arc<NetPolicy>,
) {
    let Ok(rt) = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    else {
        log::error!("failed to build HTTP runtime for online downloads");
        return;
    };

    while let Ok(work) = rx.recv() {
        let is_cancelled = || {
            cancelled
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .contains(&work.job_id)
        };
        if is_cancelled() {
            // Cancelled while queued; the job is already marked.
            continue;
        }
        // Queued before the user went offline or switched online features
        // off: never start a download for it.
        if !net.allowed(Feature::Online) {
            cancelled
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .remove(&work.job_id);
            update_job(&jobs, &on_jobs, work.job_id, |j| {
                j.state = DownloadState::Failed;
                j.error = Some(OnlineError::Disabled.to_string());
            });
            continue;
        }
        #[cfg(not(target_os = "android"))]
        let ffmpeg_ok = command_first_line(&work.ffmpeg_bin, &["-version"]).is_some();
        // A managed ffmpeg is not on PATH, so yt-dlp must be told where it is.
        #[cfg(not(target_os = "android"))]
        let ffmpeg_location =
            (ffmpeg_ok && work.ffmpeg_bin != "ffmpeg").then_some(work.ffmpeg_bin.as_str());
        update_job(&jobs, &on_jobs, work.job_id, |j| {
            j.state = DownloadState::Downloading;
            j.current_track = work.tracks.first().map(|t| t.title.clone());
        });

        let mut succeeded = 0usize;
        let mut downloaded_paths: Vec<PathBuf> = Vec::new();
        let mut last_error: Option<String> = None;
        let mut cached_covers: HashMap<String, Option<Vec<u8>>> = HashMap::new();

        let mut was_cancelled = false;
        for track in &work.tracks {
            if is_cancelled() {
                was_cancelled = true;
                break;
            }
            // Switched off while this job was running: stop before the
            // next request or yt-dlp process.
            if !net.allowed(Feature::Online) {
                last_error = Some(OnlineError::Disabled.to_string());
                break;
            }
            update_job(&jobs, &on_jobs, work.job_id, |j| {
                j.current_track = Some(track.title.clone());
            });
            let cover_bytes =
                resolve_cover_bytes(track, &covers_dir, &client, &rt, &mut cached_covers);
            #[cfg(not(target_os = "android"))]
            let result = download_one_track(
                track,
                &work.download_dir,
                &work.ytdlp_bin,
                ffmpeg_ok,
                ffmpeg_location,
                cover_bytes.as_deref(),
                &is_cancelled,
            );
            #[cfg(target_os = "android")]
            let result = download_one_track_innertube(
                track,
                &work.download_dir,
                &client,
                &rt,
                &net,
                cover_bytes.as_deref(),
                &is_cancelled,
            );
            match result {
                Ok(path) => {
                    succeeded += 1;
                    downloaded_paths.push(path);
                    update_job(&jobs, &on_jobs, work.job_id, |j| {
                        j.done_tracks = succeeded;
                    });
                }
                Err(OnlineError::Cancelled) => {
                    was_cancelled = true;
                    break;
                }
                Err(e) => {
                    log::warn!("failed to download '{}': {e}", track.title);
                    last_error = Some(e.to_string());
                }
            }
        }

        if succeeded > 0 {
            register_and_scan_dir(&work.lib, &work.download_dir);
            if let Some(cb) = on_downloaded
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clone()
            {
                cb(downloaded_paths);
            }
        }

        cancelled
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&work.job_id);
        update_job(&jobs, &on_jobs, work.job_id, |j| {
            j.current_track = None;
            j.done_tracks = succeeded;
            if was_cancelled {
                j.state = DownloadState::Cancelled;
                j.error = None;
            } else if succeeded == 0 {
                j.state = DownloadState::Failed;
                j.error = last_error.or_else(|| Some("download failed".into()));
            } else if succeeded < j.total_tracks {
                j.state = DownloadState::Done;
                j.error = last_error;
            } else {
                j.state = DownloadState::Done;
                j.error = None;
            }
        });
    }
}

fn resolve_cover_bytes(
    track: &OnlineTrack,
    covers_dir: &Path,
    client: &reqwest::Client,
    rt: &tokio::runtime::Runtime,
    cache: &mut HashMap<String, Option<Vec<u8>>>,
) -> Option<Vec<u8>> {
    if let Some(path) = &track.cover
        && let Ok(canon_dir) = std::fs::canonicalize(covers_dir)
        && let Ok(canon_path) = std::fs::canonicalize(path)
        && canon_path.starts_with(&canon_dir)
        && let Ok(bytes) = std::fs::read(&canon_path)
    {
        return Some(bytes);
    }
    let url = track.cover_url.as_ref()?;
    if let Some(entry) = cache.get(url) {
        return entry.clone();
    }
    let downloaded = rt.block_on(async {
        let cached = ensure_cached_cover(client, covers_dir, url).await?;
        std::fs::read(cached).ok()
    });
    cache.insert(url.clone(), downloaded.clone());
    downloaded
}

fn register_and_scan_dir(lib: &Arc<Library>, dir: &Path) {
    if let Err(e) = std::fs::create_dir_all(dir) {
        log::warn!("could not create download dir {}: {e}", dir.display());
        return;
    }
    let canonical = std::fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf());
    let key = display_path(&canonical);
    let folder_id = match lib.add_folder(&key) {
        Ok(id) => id,
        Err(e) => {
            log::warn!("could not add download dir {key} to library: {e}");
            return;
        }
    };
    if let Ok(folders) = lib.folders() {
        let matched: Vec<_> = folders.into_iter().filter(|f| f.id == folder_id).collect();
        if !matched.is_empty() {
            lib.start_scan(matched);
        }
    }
}

#[cfg(target_os = "android")]
fn download_one_track_innertube(
    track: &OnlineTrack,
    download_dir: &Path,
    client: &reqwest::Client,
    rt: &tokio::runtime::Runtime,
    net: &NetPolicy,
    cover_bytes: Option<&[u8]>,
    cancelled: &dyn Fn() -> bool,
) -> Result<PathBuf, OnlineError> {
    use std::io::Write;

    let (subdirs, stem) = target_track_stem(track);
    let mut target_dir = download_dir.to_path_buf();
    for seg in subdirs {
        target_dir.push(seg);
    }
    std::fs::create_dir_all(&target_dir)?;

    // Skip network download if a non-empty audio file for this track already
    // exists in the target folder (any audio extension, case-insensitive).
    if let Some(existing) = find_downloaded_file(&target_dir, &stem) {
        return Ok(existing);
    }

    let (stream_url, content_len, _dur) = rt.block_on(resolve_innertube_m4a(client, track))?;
    let tmp_path = target_dir.join(format!(".{stem}.m4a.neomodern-dl.tmp"));
    let final_path = target_dir.join(format!("{stem}.m4a"));

    let dl_res = (|| -> Result<(), OnlineError> {
        let mut file = std::fs::File::create(&tmp_path)?;
        if let Some(total) = content_len.filter(|&n| n > 0) {
            if total > MAX_AUDIO_DOWNLOAD_BYTES {
                return Err(OnlineError::Message(format!(
                    "audio file exceeds {} MB limit",
                    MAX_AUDIO_DOWNLOAD_BYTES / (1024 * 1024)
                )));
            }
            let mut start = 0u64;
            while start < total {
                if cancelled() {
                    return Err(OnlineError::Cancelled);
                }
                if !net.allowed(Feature::Online) {
                    return Err(OnlineError::Disabled);
                }
                let end = (start + DOWNLOAD_CHUNK_BYTES - 1).min(total - 1);
                let sep = if stream_url.contains('?') { '&' } else { '?' };
                let chunk_url = format!("{stream_url}{sep}range={start}-{end}");
                rt.block_on(async {
                    let mut resp = client
                        .get(&chunk_url)
                        .header(reqwest::header::USER_AGENT, VISIONOS_UA)
                        .send()
                        .await?;
                    if !resp.status().is_success() {
                        return Err(OnlineError::Message(format!(
                            "audio download returned status {}",
                            resp.status()
                        )));
                    }
                    while let Some(chunk) = resp.chunk().await? {
                        if cancelled() {
                            return Err(OnlineError::Cancelled);
                        }
                        file.write_all(&chunk)?;
                    }
                    Ok::<(), OnlineError>(())
                })?;
                start = end + 1;
            }
        } else {
            rt.block_on(async {
                let mut resp = client
                    .get(&stream_url)
                    .header(reqwest::header::USER_AGENT, VISIONOS_UA)
                    .send()
                    .await?;
                if !resp.status().is_success() {
                    return Err(OnlineError::Message(format!(
                        "audio download returned status {}",
                        resp.status()
                    )));
                }
                let mut written = 0u64;
                while let Some(chunk) = resp.chunk().await? {
                    if cancelled() {
                        return Err(OnlineError::Cancelled);
                    }
                    if !net.allowed(Feature::Online) {
                        return Err(OnlineError::Disabled);
                    }
                    written = written.saturating_add(chunk.len() as u64);
                    if written > MAX_AUDIO_DOWNLOAD_BYTES {
                        return Err(OnlineError::Message(format!(
                            "audio file exceeds {} MB limit",
                            MAX_AUDIO_DOWNLOAD_BYTES / (1024 * 1024)
                        )));
                    }
                    file.write_all(&chunk)?;
                }
                Ok::<(), OnlineError>(())
            })?;
        }
        file.flush()?;
        Ok(())
    })();

    if let Err(e) = dl_res {
        let _ = std::fs::remove_file(&tmp_path);
        return Err(e);
    }

    std::fs::rename(&tmp_path, &final_path)?;
    if let Err(e) = write_downloaded_tags(&final_path, track, cover_bytes) {
        log::warn!("failed to write tags on {}: {e}", final_path.display());
    }
    Ok(final_path)
}

#[cfg(not(target_os = "android"))]
fn download_one_track(
    track: &OnlineTrack,
    download_dir: &Path,
    ytdlp_bin: &str,
    ffmpeg_available: bool,
    ffmpeg_location: Option<&str>,
    cover_bytes: Option<&[u8]>,
    cancelled: &dyn Fn() -> bool,
) -> Result<PathBuf, OnlineError> {
    let (subdirs, stem) = target_track_stem(track);
    let mut target_dir = download_dir.to_path_buf();
    for seg in subdirs {
        target_dir.push(seg);
    }
    std::fs::create_dir_all(&target_dir)?;

    // Skip yt-dlp download if a non-empty audio file for this track already
    // exists in the target folder (any audio extension, case-insensitive).
    if let Some(existing) = find_downloaded_file(&target_dir, &stem) {
        return Ok(existing);
    }

    let escaped_prefix = display_path(&target_dir.join(&stem)).replace('%', "%%");
    let out_tpl_str = format!("{escaped_prefix}.%(ext)s");
    let query = pick_source(ytdlp_bin, track);

    let mut args: Vec<&str> = vec![
        "--no-playlist",
        "--no-warnings",
        "--no-progress",
        "--force-overwrites",
        "--print",
        "after_move:filepath",
    ];
    if let Some(location) = ffmpeg_location {
        args.extend(["--ffmpeg-location", location]);
    }
    args.extend(audio_download_args(ffmpeg_available, false));
    args.extend(["-o", &out_tpl_str, "--", &query]);

    let lines = run_ytdlp_lines(ytdlp_bin, &args, YTDLP_DOWNLOAD_TIMEOUT, cancelled)?;
    let printed = lines
        .into_iter()
        .rev()
        .map(|l| l.trim().to_owned())
        .find(|l| !l.is_empty());
    // Prefer the path yt-dlp printed; if it did not survive the console
    // encoding, look the file up by the name we asked for.
    let path = printed
        .as_ref()
        .map(PathBuf::from)
        .filter(|p| p.is_file())
        .or_else(|| find_downloaded_file(&target_dir, &stem))
        .ok_or_else(|| {
            OnlineError::Message(format!(
                "downloaded file missing: {}",
                printed.unwrap_or_else(|| display_path(&out_tpl))
            ))
        })?;
    if let Err(e) = write_downloaded_tags(&path, track, cover_bytes) {
        log::warn!("failed to write tags on {}: {e}", path.display());
    }
    Ok(path)
}

/// yt-dlp arguments for lossless audio extraction.
///
/// With ffmpeg available the Opus stream is preferred and remuxed to
/// `.opus` (`--audio-format opus` with an Opus source is a stream copy, not
/// a re-encode). Without ffmpeg an m4a stream is fetched directly. The
/// `prefer_m4a` variant keeps a direct m4a stream and only remuxes it, so
/// neither mode asks yt-dlp to transcode Opus to AAC.
pub fn audio_download_args(ffmpeg_available: bool, prefer_m4a: bool) -> Vec<&'static str> {
    if prefer_m4a {
        if ffmpeg_available {
            vec![
                "-f",
                "bestaudio[ext=m4a]/bestaudio",
                "-x",
                "--audio-format",
                "m4a",
                "--audio-quality",
                "0",
            ]
        } else {
            vec!["-f", "bestaudio[ext=m4a]/bestaudio"]
        }
    } else if ffmpeg_available {
        vec![
            "-f",
            "bestaudio[acodec=opus]/bestaudio",
            "-x",
            "--audio-format",
            "opus",
            "--audio-quality",
            "0",
        ]
    } else {
        vec!["-f", "bestaudio[ext=m4a]/bestaudio"]
    }
}

#[cfg(not(target_os = "android"))]
fn no_window_cmd(bin: &str) -> Command {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        let mut cmd = Command::new(bin);
        cmd.creation_flags(CREATE_NO_WINDOW);
        cmd
    }
    #[cfg(not(windows))]
    {
        let mut cmd = Command::new(bin);
        #[cfg(target_os = "linux")]
        match std::env::var_os("APPIMAGE_ORIG_LD_LIBRARY_PATH") {
            Some(orig) if !orig.is_empty() => {
                cmd.env("LD_LIBRARY_PATH", orig);
            }
            _ => {
                cmd.env_remove("LD_LIBRARY_PATH");
            }
        }
        cmd
    }
}

#[cfg(not(target_os = "android"))]
fn command_first_line(bin: &str, args: &[&str]) -> Option<String> {
    // Version probes get a time limit like every other external program.
    tools::probe_first_line(bin, args, tools::PROBE_TIMEOUT)
}

/// Kills `child` with everything it started (yt-dlp runs ffmpeg, and the
/// Windows yt-dlp.exe is a launcher with a Python child).
#[cfg(not(target_os = "android"))]
fn kill_tree(child: &mut std::process::Child) {
    let pid = child.id().to_string();
    #[cfg(windows)]
    let _ = no_window_cmd("taskkill")
        .args(["/T", "/F", "/PID", &pid])
        .output();
    #[cfg(unix)]
    let _ = Command::new("kill")
        .args(["-KILL", "--", &format!("-{pid}")])
        .output();
    let _ = child.kill();
    let _ = child.wait();
}

/// The newest non-empty audio file in `dir` named `stem.<ext>` (case-insensitive).
fn find_downloaded_file(dir: &Path, stem: &str) -> Option<PathBuf> {
    std::fs::read_dir(dir)
        .ok()?
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            p.is_file()
                && crate::library::scan::is_audio_file(p)
                && std::fs::metadata(p).is_ok_and(|m| m.len() > 0)
                && p.file_stem()
                    .is_some_and(|s| s.to_string_lossy().eq_ignore_ascii_case(stem))
        })
        .max_by_key(|p| std::fs::metadata(p).and_then(|m| m.modified()).ok())
}

/// Runs yt-dlp with UTF-8 output, killing it after `timeout` or as soon as
/// `cancelled` returns true. stdout and stderr are drained on their own
/// threads so a large JSON dump cannot fill the pipe and stall the process.
#[cfg(not(target_os = "android"))]
fn run_ytdlp_bytes(
    bin: &str,
    args: &[&str],
    timeout: Duration,
    cancelled: &dyn Fn() -> bool,
) -> Result<Vec<u8>, OnlineError> {
    use std::io::Read;
    use std::process::Stdio;

    let mut cmd = no_window_cmd(bin);
    #[cfg(unix)]
    {
        // Own process group, so a kill also reaches ffmpeg & co.
        use std::os::unix::process::CommandExt;
        cmd.process_group(0);
    }
    let mut child = cmd
        .args(["--encoding", "utf-8"])
        .args(args)
        .env("PYTHONUTF8", "1")
        .env("PYTHONIOENCODING", "utf-8")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| {
            if e.kind() == std::io::ErrorKind::NotFound {
                OnlineError::Message(
                    "yt-dlp was not found. Install yt-dlp or set its path in Settings.".into(),
                )
            } else {
                OnlineError::Io(e)
            }
        })?;
    let drain = |pipe: Option<Box<dyn Read + Send>>| {
        std::thread::spawn(move || {
            const MAX_YTDLP_PIPE_BYTES: u64 = 16 * 1024 * 1024;
            let mut buf = Vec::new();
            if let Some(pipe) = pipe {
                let _ = pipe.take(MAX_YTDLP_PIPE_BYTES).read_to_end(&mut buf);
            }
            buf
        })
    };
    let stdout = drain(
        child
            .stdout
            .take()
            .map(|p| Box::new(p) as Box<dyn Read + Send>),
    );
    let stderr = drain(
        child
            .stderr
            .take()
            .map(|p| Box::new(p) as Box<dyn Read + Send>),
    );

    let started = std::time::Instant::now();
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break Ok(status);
        }
        if cancelled() {
            break Err(OnlineError::Cancelled);
        }
        if started.elapsed() >= timeout {
            break Err(OnlineError::Message(format!(
                "yt-dlp timed out after {} s",
                timeout.as_secs()
            )));
        }
        std::thread::sleep(Duration::from_millis(100));
    };
    if let Err(e) = status {
        kill_tree(&mut child);
        // Children that outlive the kill may still hold the pipes; the
        // drain threads finish on their own, nothing waits for them.
        return Err(e);
    }
    let out = stdout.join().unwrap_or_default();
    let err = stderr.join().unwrap_or_default();
    let status = status?;
    if !status.success() {
        let stderr = String::from_utf8_lossy(&err).trim().to_owned();
        let msg = if stderr.is_empty() {
            format!("yt-dlp exited with {status}")
        } else {
            stderr
        };
        return Err(OnlineError::Message(msg));
    }
    Ok(out)
}

#[cfg(not(target_os = "android"))]
fn run_ytdlp_json(bin: &str, args: &[&str]) -> Result<String, OnlineError> {
    let mut full = Vec::with_capacity(args.len() + 1);
    full.push("--no-warnings");
    full.extend_from_slice(args);
    let bytes = run_ytdlp_bytes(bin, &full, YTDLP_QUERY_TIMEOUT, &|| false)?;
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

#[cfg(not(target_os = "android"))]
fn run_ytdlp_lines(
    bin: &str,
    args: &[&str],
    timeout: Duration,
    cancelled: &dyn Fn() -> bool,
) -> Result<Vec<String>, OnlineError> {
    let bytes = run_ytdlp_bytes(bin, args, timeout, cancelled)?;
    Ok(String::from_utf8_lossy(&bytes)
        .lines()
        .map(str::to_owned)
        .collect())
}

async fn ensure_cached_cover(
    client: &reqwest::Client,
    covers_dir: &Path,
    url: &str,
) -> Option<String> {
    let file = covers_dir.join(format!("{:016x}.jpg", fnv1a(url.as_bytes())));
    if file.is_file() {
        return Some(display_path(&file));
    }
    let mut resp = client.get(url).send().await.ok()?;
    if !resp.status().is_success() {
        return None;
    }
    if resp
        .content_length()
        .is_some_and(|len| len > MAX_COVER_DOWNLOAD_BYTES as u64)
    {
        return None;
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = resp.chunk().await.ok()? {
        if bytes.len().saturating_add(chunk.len()) > MAX_COVER_DOWNLOAD_BYTES {
            return None;
        }
        bytes.extend_from_slice(&chunk);
    }
    if std::fs::create_dir_all(covers_dir).is_err() {
        return None;
    }
    let normalized = normalize_cover_jpeg(&bytes)?;
    let tmp = file.with_extension("tmp");
    std::fs::write(&tmp, &normalized).ok()?;
    std::fs::rename(&tmp, &file).ok()?;
    Some(display_path(&file))
}

fn normalize_cover_jpeg(bytes: &[u8]) -> Option<Vec<u8>> {
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) || bytes.starts_with(&[0x89, b'P', b'N', b'G']) {
        return Some(bytes.to_vec());
    }
    let img = image::load_from_memory(bytes).ok()?;
    let mut buf = Vec::new();
    img.write_to(&mut Cursor::new(&mut buf), ImageFormat::Jpeg)
        .ok()?;
    Some(buf)
}

/// Deserializes cached `OnlineAlbum` rows from `artists_meta.online_albums_json`,
/// clearing stale local cover paths so the UI cleanly falls back to `cover_url`.
pub fn parse_cached_online_albums(json: Option<&str>) -> Vec<OnlineAlbum> {
    let Some(raw) = json.map(str::trim).filter(|s| !s.is_empty()) else {
        return Vec::new();
    };
    let mut albums: Vec<OnlineAlbum> = serde_json::from_str(raw).unwrap_or_default();
    for a in &mut albums {
        if let Some(ref p) = a.cover
            && !Path::new(p).exists()
        {
            a.cover = None;
        }
    }
    albums
}

/// Diacritic- and punctuation-insensitive normalization for artist/album matching
/// (handles Turkish characters like `ş/ğ/ü/ö/ç/ı/İ` cleanly).
fn fold_artist_key(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        let mapped = match ch {
            'İ' | 'I' | 'ı' | 'í' | 'ì' | 'î' | 'ï' => 'i',
            'Ş' | 'ş' => 's',
            'Ğ' | 'ğ' => 'g',
            'Ü' | 'ü' | 'ú' | 'ù' | 'û' => 'u',
            'Ö' | 'ö' | 'ó' | 'ò' | 'ô' => 'o',
            'Ç' | 'ç' => 'c',
            'á' | 'à' | 'â' | 'ä' | 'ã' | 'Á' | 'À' | 'Â' | 'Ä' => 'a',
            'é' | 'è' | 'ê' | 'ë' | 'É' | 'È' | 'Ê' | 'Ë' => 'e',
            'ñ' | 'Ñ' => 'n',
            c if c.is_alphanumeric() => {
                for lc in c.to_lowercase() {
                    out.push(lc);
                }
                continue;
            }
            _ => continue,
        };
        out.push(mapped);
    }
    out
}

async fn fetch_itunes_artist_albums(
    client: &reqwest::Client,
    artist: &str,
) -> Result<Vec<OnlineAlbum>, OnlineError> {
    let resp = client
        .get("https://itunes.apple.com/search")
        .query(&[
            ("term", artist),
            ("entity", "album"),
            ("attribute", "artistTerm"),
            ("media", "music"),
            ("limit", "25"),
        ])
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(OnlineError::Message(format!(
            "artist album search returned status {}",
            resp.status()
        )));
    }
    let text = crate::net::read_text_limited(resp, MAX_SEARCH_JSON_BYTES).await?;
    parse_itunes_albums(&text)
}

#[derive(Deserialize)]
struct DeezerArtistSearchResp {
    #[serde(default)]
    data: Vec<DeezerArtistSearchItem>,
}

#[derive(Deserialize)]
struct DeezerArtistSearchItem {
    id: u64,
    #[serde(default)]
    name: String,
    #[serde(default)]
    picture_medium: Option<String>,
    #[serde(default)]
    picture_big: Option<String>,
    #[serde(default)]
    picture_xl: Option<String>,
    #[serde(default)]
    nb_album: u32,
}

async fn fetch_deezer_artists(
    client: &reqwest::Client,
    query: &str,
) -> Result<Vec<OnlineArtist>, OnlineError> {
    let resp = client
        .get("https://api.deezer.com/search/artist")
        .query(&[("q", query), ("limit", "8")])
        .send()
        .await?;
    if !resp.status().is_success() {
        return Ok(Vec::new());
    }
    let text = crate::net::read_text_limited(resp, MAX_SEARCH_JSON_BYTES).await?;
    let parsed: DeezerArtistSearchResp = match serde_json::from_str(&text) {
        Ok(p) => p,
        Err(_) => return Ok(Vec::new()),
    };
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for item in parsed.data {
        let name = item.name.trim();
        if name.is_empty() {
            continue;
        }
        if !seen.insert(fold_artist_key(name)) {
            continue;
        }
        let image_url = item
            .picture_xl
            .filter(|s| !s.trim().is_empty())
            .or_else(|| item.picture_big.filter(|s| !s.trim().is_empty()))
            .or_else(|| item.picture_medium.filter(|s| !s.trim().is_empty()));
        out.push(OnlineArtist {
            id: format!("deezer:{}", item.id),
            name: name.to_owned(),
            image: None,
            image_url,
            nb_albums: item.nb_album,
        });
    }
    Ok(out)
}

/// Scores, cleans titles, demotes noisy uploads (slowed/reverb/1-hour/karaoke/
/// reaction/cover/live unless requested in `query`), boosts Topic/VEVO/Official
/// Audio tracks, and deduplicates by normalized `(artist, title)`.
pub(crate) fn rank_and_clean_online_tracks(
    query: &str,
    tracks: Vec<OnlineTrack>,
) -> Vec<OnlineTrack> {
    if tracks.is_empty() {
        return tracks;
    }
    let q_low = query.to_lowercase();
    let q_key = fold_artist_key(query);

    const HEAVY_NOISE: &[&str] = &[
        "slowed",
        "reverb",
        "sped up",
        "nightcore",
        "8d audio",
        "1 hour",
        "10 hours",
        "loop",
        "reaction",
        "karaoke",
        "instrumental",
        "tutorial",
        "piano cover",
        "guitar cover",
        "#shorts",
    ];
    const SOFT_NOISE: &[&str] = &["live", "concert", "remix", "cover", "acoustic"];

    let mut scored: Vec<(i32, usize, OnlineTrack)> = tracks
        .into_iter()
        .enumerate()
        .map(|(idx, mut tr)| {
            let raw_title_low = tr.title.to_lowercase();
            let raw_artist_low = tr.artist.to_lowercase();
            let mut score: i32 = 0;

            // Official / Topic / VEVO boost.
            if raw_artist_low.ends_with(" - topic") || raw_artist_low.ends_with(" topic") {
                score += 26;
            }
            if raw_artist_low.contains("vevo") || raw_title_low.contains("official audio") {
                score += 18;
            } else if raw_title_low.contains("official video")
                || raw_title_low.contains("official music video")
            {
                score += 10;
            }

            // Heavy noise penalty unless explicitly requested.
            for marker in HEAVY_NOISE {
                if raw_title_low.contains(marker) && !q_low.contains(marker) {
                    score -= 45;
                }
            }
            // Soft noise penalty unless explicitly requested.
            for marker in SOFT_NOISE {
                if raw_title_low.contains(marker) && !q_low.contains(marker) {
                    score -= 18;
                }
            }

            // Clean artist "- Topic" suffix and clean display title.
            if let Some(stripped) = tr
                .artist
                .strip_suffix(" - Topic")
                .or_else(|| tr.artist.strip_suffix(" - topic"))
            {
                tr.artist = stripped.trim().to_owned();
            }
            let cleaned = crate::library::tags::clean_online_title(&tr.title);
            if !cleaned.is_empty() {
                tr.title = cleaned;
            }

            let t_key = fold_artist_key(&tr.title);
            let a_key = fold_artist_key(&tr.artist);
            if !q_key.is_empty() && (t_key == q_key || q_key.contains(&t_key)) {
                score += 20;
            }
            if !a_key.is_empty() && !q_key.is_empty() && q_key.contains(&a_key) {
                score += 10;
            }
            // Prefer reasonable song durations (60s..600s) over 15s shorts or 2h mixes.
            if let Some(secs) = tr.duration_seconds {
                if (60.0..=600.0).contains(&secs) {
                    score += 8;
                } else if secs < 35.0 || secs > 1200.0 {
                    score -= 25;
                }
            }

            (score, idx, tr)
        })
        .collect();

    scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));

    let mut seen = HashSet::new();
    let mut out = Vec::with_capacity(scored.len());
    for (_, _, tr) in scored {
        let key = (fold_artist_key(&tr.artist), fold_artist_key(&tr.title));
        if !key.1.is_empty() && !seen.insert(key) {
            continue;
        }
        out.push(tr);
    }
    out
}

async fn fetch_itunes_albums(
    client: &reqwest::Client,
    query: &str,
) -> Result<Vec<OnlineAlbum>, OnlineError> {
    let resp = client
        .get("https://itunes.apple.com/search")
        .query(&[
            ("term", query),
            ("entity", "album"),
            ("media", "music"),
            ("limit", "20"),
        ])
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(OnlineError::Message(format!(
            "album search returned status {}",
            resp.status()
        )));
    }
    let text = crate::net::read_text_limited(resp, MAX_SEARCH_JSON_BYTES).await?;
    parse_itunes_albums(&text)
}

#[derive(Deserialize)]
struct DeezerNamedRef {
    #[serde(default)]
    name: String,
}

#[derive(Deserialize)]
struct DeezerAlbumSearchResp {
    #[serde(default)]
    data: Vec<DeezerAlbumSearchItem>,
}

#[derive(Deserialize)]
struct DeezerAlbumSearchItem {
    id: u64,
    #[serde(default)]
    title: String,
    #[serde(default)]
    link: Option<String>,
    #[serde(default)]
    cover_medium: Option<String>,
    #[serde(default)]
    cover_big: Option<String>,
    #[serde(default)]
    cover_xl: Option<String>,
    #[serde(default)]
    nb_tracks: u32,
    #[serde(default)]
    artist: Option<DeezerNamedRef>,
}

#[derive(Deserialize)]
struct DeezerPlaylistSearchResp {
    #[serde(default)]
    data: Vec<DeezerPlaylistSearchItem>,
}

#[derive(Deserialize)]
struct DeezerPlaylistSearchItem {
    id: u64,
    #[serde(default)]
    title: String,
    #[serde(default)]
    link: Option<String>,
    #[serde(default)]
    picture_medium: Option<String>,
    #[serde(default)]
    picture_big: Option<String>,
    #[serde(default)]
    picture_xl: Option<String>,
    #[serde(default)]
    nb_tracks: u32,
    #[serde(default)]
    user: Option<DeezerNamedRef>,
}

#[derive(Deserialize)]
struct DeezerTrackList {
    #[serde(default)]
    data: Vec<DeezerTrackItem>,
}

#[derive(Deserialize)]
struct DeezerTrackAlbumRef {
    #[serde(default)]
    title: String,
    #[serde(default)]
    cover_xl: Option<String>,
    #[serde(default)]
    cover_big: Option<String>,
    #[serde(default)]
    cover_medium: Option<String>,
}

#[derive(Deserialize)]
struct DeezerTrackItem {
    id: u64,
    #[serde(default)]
    title: String,
    #[serde(default)]
    duration: Option<u32>,
    #[serde(default)]
    track_position: Option<u32>,
    #[serde(default)]
    disk_number: Option<u32>,
    #[serde(default)]
    artist: Option<DeezerNamedRef>,
    #[serde(default)]
    album: Option<DeezerTrackAlbumRef>,
}

#[derive(Deserialize)]
struct DeezerAlbumDetailResp {
    #[serde(default)]
    title: String,
    #[serde(default)]
    link: Option<String>,
    #[serde(default)]
    cover_medium: Option<String>,
    #[serde(default)]
    cover_big: Option<String>,
    #[serde(default)]
    cover_xl: Option<String>,
    #[serde(default)]
    nb_tracks: Option<u32>,
    #[serde(default)]
    release_date: Option<String>,
    #[serde(default)]
    artist: Option<DeezerNamedRef>,
    #[serde(default)]
    tracks: Option<DeezerTrackList>,
}

#[derive(Deserialize)]
struct DeezerPlaylistDetailResp {
    #[serde(default)]
    title: String,
    #[serde(default)]
    link: Option<String>,
    #[serde(default)]
    picture_medium: Option<String>,
    #[serde(default)]
    picture_big: Option<String>,
    #[serde(default)]
    picture_xl: Option<String>,
    #[serde(default)]
    nb_tracks: Option<u32>,
    #[serde(default)]
    creator: Option<DeezerNamedRef>,
    #[serde(default)]
    tracks: Option<DeezerTrackList>,
}

fn first_non_empty(options: &[Option<String>]) -> Option<String> {
    options
        .iter()
        .filter_map(|o| o.as_deref())
        .map(str::trim)
        .find(|s| !s.is_empty())
        .map(str::to_owned)
}

pub(crate) fn parse_deezer_albums(json: &str) -> Result<Vec<OnlineAlbum>, OnlineError> {
    let parsed: DeezerAlbumSearchResp = serde_json::from_str(json)?;
    let mut out = Vec::new();
    for item in parsed.data {
        let title = item.title.trim();
        if title.is_empty() {
            continue;
        }
        let artist = item
            .artist
            .map(|a| a.name.trim().to_owned())
            .unwrap_or_default();
        let cover_url = first_non_empty(&[item.cover_xl, item.cover_big, item.cover_medium]);
        out.push(OnlineAlbum {
            id: format!("deezer-album:{}", item.id),
            title: title.to_owned(),
            artist,
            year: None,
            track_count: item.nb_tracks,
            cover: None,
            cover_url,
            source_url: item.link.filter(|s| !s.trim().is_empty()),
        });
    }
    Ok(out)
}

pub(crate) fn parse_deezer_playlists(json: &str) -> Result<Vec<OnlineAlbum>, OnlineError> {
    let parsed: DeezerPlaylistSearchResp = serde_json::from_str(json)?;
    let mut out = Vec::new();
    for item in parsed.data {
        let title = item.title.trim();
        if title.is_empty() || item.nb_tracks == 0 {
            continue;
        }
        let creator = item
            .user
            .map(|u| u.name.trim().to_owned())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "Deezer".into());
        let cover_url = first_non_empty(&[item.picture_xl, item.picture_big, item.picture_medium]);
        out.push(OnlineAlbum {
            id: format!("deezer-playlist:{}", item.id),
            title: title.to_owned(),
            artist: creator,
            year: None,
            track_count: item.nb_tracks,
            cover: None,
            cover_url,
            source_url: item.link.filter(|s| !s.trim().is_empty()),
        });
    }
    Ok(out)
}

pub(crate) fn parse_deezer_album_detail(
    json: &str,
    fallback: &OnlineAlbum,
) -> Result<OnlineAlbumDetail, OnlineError> {
    let raw: DeezerAlbumDetailResp = serde_json::from_str(json)?;
    let mut album = fallback.clone();
    if !raw.title.trim().is_empty() {
        album.title = raw.title.trim().to_owned();
    }
    if let Some(ar) = raw
        .artist
        .map(|a| a.name.trim().to_owned())
        .filter(|s| !s.is_empty())
    {
        album.artist = ar;
    }
    if album.year.is_none() {
        album.year = parse_year(raw.release_date.as_deref());
    }
    if let Some(tc) = raw.nb_tracks {
        album.track_count = tc;
    }
    if let Some(c) = first_non_empty(&[raw.cover_xl, raw.cover_big, raw.cover_medium]) {
        album.cover_url = Some(c);
    }
    if album.source_url.is_none() {
        album.source_url = raw.link.filter(|s| !s.trim().is_empty());
    }

    let mut tracks = Vec::new();
    for (idx, item) in raw
        .tracks
        .map(|tl| tl.data)
        .unwrap_or_default()
        .into_iter()
        .enumerate()
    {
        let title = item.title.trim();
        if title.is_empty() {
            continue;
        }
        let artist = item
            .artist
            .map(|a| a.name.trim().to_owned())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| album.artist.clone());
        tracks.push(OnlineTrack {
            id: format!("deezer:{}", item.id),
            title: title.to_owned(),
            artist,
            album: album.title.clone(),
            album_artist: album.artist.clone(),
            track_no: item.track_position.or(Some((idx + 1) as u32)),
            disc_no: item.disk_number,
            year: album.year,
            duration_seconds: item.duration.map(|d| d as f64),
            source_url: None,
            cover: album.cover.clone(),
            cover_url: album.cover_url.clone(),
            genre: None,
        });
    }
    tracks.sort_by_key(|t| (t.disc_no.unwrap_or(1), t.track_no.unwrap_or(u32::MAX)));
    if album.track_count == 0 {
        album.track_count = tracks.len() as u32;
    }
    Ok(OnlineAlbumDetail { album, tracks })
}

pub(crate) fn parse_deezer_playlist_detail(
    json: &str,
    fallback: &OnlineAlbum,
) -> Result<OnlineAlbumDetail, OnlineError> {
    let raw: DeezerPlaylistDetailResp = serde_json::from_str(json)?;
    let mut album = fallback.clone();
    if !raw.title.trim().is_empty() {
        album.title = raw.title.trim().to_owned();
    }
    if let Some(cr) = raw
        .creator
        .map(|c| c.name.trim().to_owned())
        .filter(|s| !s.is_empty())
    {
        album.artist = cr;
    }
    if let Some(tc) = raw.nb_tracks {
        album.track_count = tc;
    }
    if let Some(c) = first_non_empty(&[raw.picture_xl, raw.picture_big, raw.picture_medium]) {
        album.cover_url = Some(c);
    }
    if album.source_url.is_none() {
        album.source_url = raw.link.filter(|s| !s.trim().is_empty());
    }

    let mut tracks = Vec::new();
    for (idx, item) in raw
        .tracks
        .map(|tl| tl.data)
        .unwrap_or_default()
        .into_iter()
        .enumerate()
    {
        let title = item.title.trim();
        if title.is_empty() {
            continue;
        }
        let artist = item
            .artist
            .map(|a| a.name.trim().to_owned())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| album.artist.clone());
        let (track_album, track_cover_url) = match item.album {
            Some(a) => (
                a.title.trim().to_owned(),
                first_non_empty(&[a.cover_xl, a.cover_big, a.cover_medium])
                    .or_else(|| album.cover_url.clone()),
            ),
            None => (String::new(), album.cover_url.clone()),
        };
        tracks.push(OnlineTrack {
            id: format!("deezer:{}", item.id),
            title: title.to_owned(),
            artist: artist.clone(),
            album: track_album,
            album_artist: artist,
            track_no: Some((idx + 1) as u32),
            disc_no: None,
            year: None,
            duration_seconds: item.duration.map(|d| d as f64),
            source_url: None,
            cover: None,
            cover_url: track_cover_url,
            genre: None,
        });
    }
    if album.track_count == 0 {
        album.track_count = tracks.len() as u32;
    }
    Ok(OnlineAlbumDetail { album, tracks })
}

async fn fetch_deezer_albums(
    client: &reqwest::Client,
    query: &str,
) -> Result<Vec<OnlineAlbum>, OnlineError> {
    let resp = client
        .get("https://api.deezer.com/search/album")
        .query(&[("q", query), ("limit", "15")])
        .send()
        .await?;
    if !resp.status().is_success() {
        return Ok(Vec::new());
    }
    let text = crate::net::read_text_limited(resp, MAX_SEARCH_JSON_BYTES).await?;
    Ok(parse_deezer_albums(&text).unwrap_or_default())
}

async fn fetch_deezer_playlists(
    client: &reqwest::Client,
    query: &str,
) -> Result<Vec<OnlineAlbum>, OnlineError> {
    let resp = client
        .get("https://api.deezer.com/search/playlist")
        .query(&[("q", query), ("limit", "12")])
        .send()
        .await?;
    if !resp.status().is_success() {
        return Ok(Vec::new());
    }
    let text = crate::net::read_text_limited(resp, MAX_SEARCH_JSON_BYTES).await?;
    Ok(parse_deezer_playlists(&text).unwrap_or_default())
}

async fn fetch_deezer_album_detail(
    client: &reqwest::Client,
    album_id: &str,
    fallback: &OnlineAlbum,
) -> Result<OnlineAlbumDetail, OnlineError> {
    let resp = client
        .get(format!("https://api.deezer.com/album/{album_id}"))
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(OnlineError::Message(format!(
            "Deezer album lookup returned status {}",
            resp.status()
        )));
    }
    let text = crate::net::read_text_limited(resp, MAX_SEARCH_JSON_BYTES).await?;
    parse_deezer_album_detail(&text, fallback)
}

async fn fetch_deezer_playlist_detail(
    client: &reqwest::Client,
    playlist_id: &str,
    fallback: &OnlineAlbum,
) -> Result<OnlineAlbumDetail, OnlineError> {
    let resp = client
        .get(format!("https://api.deezer.com/playlist/{playlist_id}"))
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(OnlineError::Message(format!(
            "Deezer playlist lookup returned status {}",
            resp.status()
        )));
    }
    let text = crate::net::read_text_limited(resp, MAX_SEARCH_JSON_BYTES).await?;
    parse_deezer_playlist_detail(&text, fallback)
}

/// Extracts `(kind, numeric_id)` from a `deezer.com/.../album/{id}` or
/// `deezer.com/.../playlist/{id}` URL.
pub(crate) fn extract_deezer_url_target(url: &str) -> Option<(&'static str, String)> {
    let lower = url.to_ascii_lowercase();
    if !lower.contains("deezer.com/") {
        return None;
    }
    let path_only = url.split(['?', '#']).next().unwrap_or(url);
    let segments: Vec<&str> = path_only.split('/').filter(|s| !s.is_empty()).collect();
    for pair in segments.windows(2) {
        let kind = match pair[0].to_ascii_lowercase().as_str() {
            "album" => "album",
            "playlist" => "playlist",
            _ => continue,
        };
        if !pair[1].is_empty() && pair[1].chars().all(|c| c.is_ascii_digit()) {
            return Some((kind, pair[1].to_owned()));
        }
    }
    None
}

async fn resolve_deezer_url(
    client: &reqwest::Client,
    url: &str,
) -> Result<Option<SearchResults>, OnlineError> {
    let Some((kind, id)) = extract_deezer_url_target(url) else {
        return Ok(None);
    };
    let stub = OnlineAlbum {
        id: format!("deezer-{kind}:{id}"),
        title: String::new(),
        artist: String::new(),
        year: None,
        track_count: 0,
        cover: None,
        cover_url: None,
        source_url: Some(url.to_owned()),
    };
    let detail = if kind == "playlist" {
        fetch_deezer_playlist_detail(client, &id, &stub).await?
    } else {
        fetch_deezer_album_detail(client, &id, &stub).await?
    };
    Ok(Some(SearchResults {
        artists: Vec::new(),
        albums: vec![detail.album],
        tracks: detail.tracks,
    }))
}

/// Extracts the playlist id from a public Spotify playlist URL
/// (e.g. `https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=...`).
pub(crate) fn extract_spotify_playlist_id(url: &str) -> Option<String> {
    let lower = url.to_ascii_lowercase();
    if !lower.contains("spotify.com/") {
        return None;
    }
    let path_only = url.split(['?', '#']).next().unwrap_or(url);
    let segments: Vec<&str> = path_only.split('/').filter(|s| !s.is_empty()).collect();
    for pair in segments.windows(2) {
        if pair[0].eq_ignore_ascii_case("playlist")
            && pair[1].len() >= 10
            && pair[1].chars().all(|c| c.is_ascii_alphanumeric())
        {
            return Some(pair[1].to_owned());
        }
    }
    None
}

/// Parses a public Spotify playlist from the `__NEXT_DATA__` JSON embedded in
/// `https://open.spotify.com/embed/playlist/{id}` (no OAuth or API key needed).
pub(crate) fn parse_spotify_embed_playlist(
    html: &str,
    playlist_id: &str,
    source_url: &str,
) -> Result<OnlineAlbumDetail, OnlineError> {
    let marker = "id=\"__NEXT_DATA__\"";
    let start_tag = html.find(marker).ok_or_else(|| {
        OnlineError::Message("Spotify playlist data not found in embed page".into())
    })?;
    let after_tag = &html[start_tag + marker.len()..];
    let gt = after_tag
        .find('>')
        .ok_or_else(|| OnlineError::Message("Malformed Spotify embed script tag".into()))?;
    let body = &after_tag[gt + 1..];
    let end = body
        .find("</script>")
        .ok_or_else(|| OnlineError::Message("Unterminated Spotify embed JSON".into()))?;
    let json_str = body[..end].trim();

    let root: serde_json::Value = serde_json::from_str(json_str)?;
    let entity = root
        .pointer("/props/pageProps/state/data/entity")
        .ok_or_else(|| OnlineError::Message("Spotify playlist is private or unavailable".into()))?;

    let title = entity
        .get("name")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("Spotify Playlist")
        .to_owned();
    let creator = entity
        .get("subtitle")
        .and_then(|v| v.as_str())
        .or_else(|| {
            entity
                .pointer("/ownerV2/data/name")
                .and_then(|v| v.as_str())
        })
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("Spotify")
        .to_owned();
    let cover_url = entity
        .pointer("/coverArt/sources/0/url")
        .or_else(|| entity.pointer("/visualIdentity/image/0/url"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);

    let mut tracks = Vec::new();
    if let Some(list) = entity.get("trackList").and_then(|v| v.as_array()) {
        for (idx, item) in list.iter().enumerate() {
            let Some(track_title) = item
                .get("title")
                .and_then(|v| v.as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty())
            else {
                continue;
            };
            let artist = item
                .get("subtitle")
                .and_then(|v| v.as_str())
                .map(|s| s.replace('\u{00a0}', " ").trim().to_owned())
                .unwrap_or_default();
            let duration_seconds = item
                .get("duration")
                .and_then(|v| v.as_u64())
                .map(|ms| ms as f64 / 1000.0);
            let tid = item
                .get("uid")
                .or_else(|| item.get("uri"))
                .and_then(|v| v.as_str())
                .map(|s| format!("spotify:{s}"))
                .unwrap_or_else(|| format!("spotify:{playlist_id}:{}", idx + 1));
            tracks.push(OnlineTrack {
                id: tid,
                title: track_title.to_owned(),
                artist: artist.clone(),
                album: title.clone(),
                album_artist: artist,
                track_no: Some((idx + 1) as u32),
                disc_no: None,
                year: None,
                duration_seconds,
                source_url: None,
                cover: None,
                cover_url: cover_url.clone(),
                genre: None,
            });
        }
    }

    let album = OnlineAlbum {
        id: format!("spotify-playlist:{playlist_id}"),
        title,
        artist: creator,
        year: None,
        track_count: tracks.len() as u32,
        cover: None,
        cover_url,
        source_url: Some(source_url.to_owned()),
    };
    Ok(OnlineAlbumDetail { album, tracks })
}

async fn fetch_spotify_playlist(
    client: &reqwest::Client,
    playlist_id: &str,
    source_url: &str,
) -> Result<OnlineAlbumDetail, OnlineError> {
    let resp = client
        .get(format!(
            "https://open.spotify.com/embed/playlist/{playlist_id}"
        ))
        .header(reqwest::header::USER_AGENT, STREAM_USER_AGENT)
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(OnlineError::Message(format!(
            "Spotify embed returned status {}",
            resp.status()
        )));
    }
    let html = crate::net::read_text_limited(resp, MAX_SEARCH_JSON_BYTES).await?;
    parse_spotify_embed_playlist(&html, playlist_id, source_url)
}

async fn resolve_spotify_playlist_url(
    client: &reqwest::Client,
    url: &str,
) -> Result<Option<SearchResults>, OnlineError> {
    let Some(id) = extract_spotify_playlist_id(url) else {
        return Ok(None);
    };
    let detail = fetch_spotify_playlist(client, &id, url).await?;
    Ok(Some(SearchResults {
        artists: Vec::new(),
        albums: vec![detail.album],
        tracks: detail.tracks,
    }))
}

/// Extracts the `list=` playlist id from a YouTube or YouTube Music URL.
pub(crate) fn extract_youtube_playlist_id(url: &str) -> Option<String> {
    let lower = url.to_ascii_lowercase();
    if !lower.contains("youtube.com/") && !lower.contains("youtu.be/") {
        return None;
    }
    let query = url.split('?').nth(1)?.split('#').next()?;
    for pair in query.split('&') {
        if let Some(val) = pair.strip_prefix("list=") {
            let trimmed = val.trim();
            if trimmed.len() >= 10
                && trimmed
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
            {
                return Some(trimmed.to_owned());
            }
        }
    }
    None
}

fn collect_innertube_playlist_videos(
    val: &serde_json::Value,
    out: &mut Vec<OnlineTrack>,
    seen: &mut HashSet<String>,
    playlist_title: &str,
) {
    match val {
        serde_json::Value::Object(map) => {
            if let Some(vr) = map.get("playlistVideoRenderer")
                && let Some(vid) = vr.get("videoId").and_then(|v| v.as_str())
                && seen.insert(vid.to_owned())
            {
                let title = vr
                    .get("title")
                    .and_then(|t| {
                        t.get("simpleText")
                            .and_then(|s| s.as_str())
                            .map(str::to_owned)
                            .or_else(|| {
                                t.get("runs").and_then(|r| r.as_array()).map(|runs| {
                                    runs.iter()
                                        .filter_map(|x| x.get("text").and_then(|s| s.as_str()))
                                        .collect::<String>()
                                })
                            })
                    })
                    .unwrap_or_default();
                let artist = vr
                    .get("shortBylineText")
                    .and_then(|t| t.get("runs"))
                    .and_then(|r| r.as_array())
                    .and_then(|runs| runs.first())
                    .and_then(|x| x.get("text"))
                    .and_then(|s| s.as_str())
                    .unwrap_or("")
                    .trim()
                    .to_owned();
                let duration_seconds = vr
                    .get("lengthSeconds")
                    .and_then(|v| v.as_str())
                    .and_then(|s| s.parse::<f64>().ok());
                let cover_url = vr
                    .pointer("/thumbnail/thumbnails")
                    .and_then(|v| v.as_array())
                    .and_then(|arr| arr.last())
                    .and_then(|t| t.get("url"))
                    .and_then(|s| s.as_str())
                    .map(str::to_owned);
                let clean_title = title.trim();
                if !clean_title.is_empty() {
                    let clean_artist = artist
                        .strip_suffix(" - Topic")
                        .unwrap_or(&artist)
                        .trim()
                        .to_owned();
                    out.push(OnlineTrack {
                        id: format!("yt:{vid}"),
                        title: clean_title.to_owned(),
                        artist: clean_artist.clone(),
                        album: playlist_title.to_owned(),
                        album_artist: clean_artist,
                        track_no: Some((out.len() + 1) as u32),
                        disc_no: None,
                        year: None,
                        duration_seconds,
                        source_url: Some(format!("https://www.youtube.com/watch?v={vid}")),
                        cover: None,
                        cover_url,
                        genre: None,
                    });
                }
            }
            for child in map.values() {
                collect_innertube_playlist_videos(child, out, seen, playlist_title);
            }
        }
        serde_json::Value::Array(arr) => {
            for child in arr {
                collect_innertube_playlist_videos(child, out, seen, playlist_title);
            }
        }
        _ => {}
    }
}

pub(crate) fn parse_innertube_playlist(
    json: &str,
    source_url: &str,
) -> Result<OnlineAlbumDetail, OnlineError> {
    let root: serde_json::Value = serde_json::from_str(json)?;
    let title = root
        .pointer("/metadata/playlistMetadataRenderer/title")
        .or_else(|| root.pointer("/header/playlistHeaderRenderer/title/simpleText"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("YouTube Playlist")
        .to_owned();
    let mut tracks = Vec::new();
    let mut seen = HashSet::new();
    collect_innertube_playlist_videos(&root, &mut tracks, &mut seen, &title);
    let cover_url = tracks.first().and_then(|t| t.cover_url.clone());
    let album = OnlineAlbum {
        id: format!("ytpl:{source_url}"),
        title,
        artist: "YouTube".into(),
        year: None,
        track_count: tracks.len() as u32,
        cover: None,
        cover_url,
        source_url: Some(source_url.to_owned()),
    };
    Ok(OnlineAlbumDetail { album, tracks })
}

async fn resolve_innertube_playlist_url(
    client: &reqwest::Client,
    url: &str,
) -> Result<Option<SearchResults>, OnlineError> {
    let Some(list_id) = extract_youtube_playlist_id(url) else {
        return Ok(None);
    };
    let browse_id = if list_id.starts_with("VL") {
        list_id
    } else {
        format!("VL{list_id}")
    };
    let body = serde_json::json!({
        "context": {
            "client": {
                "clientName": "WEB",
                "clientVersion": "2.20241201.00.00",
                "hl": "en",
                "gl": "US"
            }
        },
        "browseId": browse_id
    });
    let resp = client
        .post("https://www.youtube.com/youtubei/v1/browse?prettyPrint=false")
        .json(&body)
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(OnlineError::Message(format!(
            "YouTube playlist lookup returned status {}",
            resp.status()
        )));
    }
    let text = crate::net::read_text_limited(resp, MAX_SEARCH_JSON_BYTES).await?;
    let detail = parse_innertube_playlist(&text, url)?;
    Ok(Some(SearchResults {
        artists: Vec::new(),
        albums: vec![detail.album],
        tracks: detail.tracks,
    }))
}

/// Strips trailing edition/single markers (`- Single`, `(Deluxe Edition)`,
/// `[Remastered]`, etc.) so duplicate releases collapse cleanly.
fn normalize_album_dedup_title(title: &str) -> String {
    let mut s = title.trim().to_owned();
    for suffix in [" - Single", " - single", " - EP", " - ep"] {
        if let Some(stripped) = s.strip_suffix(suffix) {
            s = stripped.trim().to_owned();
        }
    }
    // Strip trailing parenthetical/bracketed edition tags.
    loop {
        let trimmed = s.trim_end();
        let next = if let Some(open) = trimmed.rfind('(')
            && trimmed.ends_with(')')
            && open > 0
        {
            let inner = trimmed[open + 1..trimmed.len() - 1].to_lowercase();
            if inner.contains("deluxe")
                || inner.contains("remaster")
                || inner.contains("edition")
                || inner.contains("explicit")
                || inner.contains("clean")
                || inner.contains("bonus")
                || inner.contains("single")
                || inner.contains("version")
            {
                Some(trimmed[..open].trim_end().to_owned())
            } else {
                None
            }
        } else if let Some(open) = trimmed.rfind('[')
            && trimmed.ends_with(']')
            && open > 0
        {
            Some(trimmed[..open].trim_end().to_owned())
        } else {
            None
        };
        match next {
            Some(v) if !v.is_empty() => s = v,
            _ => break,
        }
    }
    fold_artist_key(&s)
}

/// Merges iTunes and Deezer album results, demotes singles/compilations/noise
/// (unless explicitly queried), boosts title/artist relevance and full studio
/// albums, and deduplicates across providers.
pub(crate) fn rank_and_clean_online_albums(
    query: &str,
    itunes_albums: Vec<OnlineAlbum>,
    deezer_albums: Vec<OnlineAlbum>,
) -> Vec<OnlineAlbum> {
    let q_low = query.to_lowercase();
    let q_key = fold_artist_key(query);
    let q_tokens: Vec<String> = query
        .split_whitespace()
        .map(fold_artist_key)
        .filter(|t| t.len() >= 2)
        .collect();
    let wants_single = q_low.contains("single");

    const ALBUM_NOISE: &[&str] = &[
        "karaoke",
        "tribute",
        "lullaby",
        "8d audio",
        "slowed",
        "sped up",
        "nightcore",
        "instrumental",
        "ringtone",
        "piano cover",
    ];

    let mut combined = Vec::with_capacity(itunes_albums.len() + deezer_albums.len());
    combined.extend(itunes_albums);
    combined.extend(deezer_albums);
    if combined.is_empty() {
        return combined;
    }

    let mut scored: Vec<(i32, usize, OnlineAlbum)> = combined
        .into_iter()
        .enumerate()
        .map(|(idx, alb)| {
            let t_low = alb.title.to_lowercase();
            let a_low = alb.artist.to_lowercase();
            let t_key = normalize_album_dedup_title(&alb.title);
            let a_key = fold_artist_key(&alb.artist);
            let mut score: i32 = 0;

            if !q_key.is_empty() {
                if t_key == q_key {
                    score += 48;
                } else if t_key.starts_with(&q_key) {
                    score += 32;
                } else if t_key.contains(&q_key) {
                    score += 22;
                }
                if a_key == q_key {
                    score += 30;
                } else if !a_key.is_empty() && (a_key.contains(&q_key) || q_key.contains(&a_key)) {
                    score += 18;
                }
            }

            if q_tokens.len() > 1 {
                let mut matched = 0i32;
                for tok in &q_tokens {
                    if t_key.contains(tok) || a_key.contains(tok) {
                        matched += 1;
                    }
                }
                score += matched * 10;
                if matched == q_tokens.len() as i32 {
                    score += 14;
                }
            }

            let is_single_title = t_low.ends_with(" - single") || t_low.ends_with("(single)");
            if !wants_single && (is_single_title || (alb.track_count > 0 && alb.track_count <= 2)) {
                score -= 28;
            } else if alb.track_count >= 6 {
                score += 16;
            } else if alb.track_count >= 4 {
                score += 8;
            }

            if a_low.contains("various artists") && !q_low.contains("various") {
                score -= 30;
            }
            if (t_low.contains("compilation") || t_low.contains("greatest hits"))
                && !q_low.contains("greatest")
                && !q_low.contains("compilation")
            {
                score -= 10;
            }
            for marker in ALBUM_NOISE {
                if (t_low.contains(marker) || a_low.contains(marker)) && !q_low.contains(marker) {
                    score -= 45;
                }
            }

            if alb.cover_url.is_some() {
                score += 4;
            }
            if alb.year.is_some() {
                score += 3;
            }
            // Prefer clean canonical album titles over "(Deluxe Edition)" / "(Remastered)" variants.
            if fold_artist_key(&alb.title) == t_key {
                score += 6;
            }

            (score, idx, alb)
        })
        .collect();

    scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));

    let mut seen: HashMap<(String, String), usize> = HashMap::new();
    let mut out: Vec<OnlineAlbum> = Vec::new();
    for (_, _, alb) in scored {
        let key = (
            fold_artist_key(&alb.artist),
            normalize_album_dedup_title(&alb.title),
        );
        if key.1.is_empty() {
            continue;
        }
        if let Some(&existing_idx) = seen.get(&key) {
            // Merge missing metadata (e.g. year from iTunes or cover from Deezer).
            if out[existing_idx].year.is_none() && alb.year.is_some() {
                out[existing_idx].year = alb.year;
            }
            if out[existing_idx].cover_url.is_none() && alb.cover_url.is_some() {
                out[existing_idx].cover_url = alb.cover_url;
            }
            if out[existing_idx].track_count == 0 && alb.track_count > 0 {
                out[existing_idx].track_count = alb.track_count;
            }
            continue;
        }
        seen.insert(key, out.len());
        out.push(alb);
        if out.len() >= 16 {
            break;
        }
    }
    out
}

/// Scores and deduplicates online playlists by title match and track count.
pub(crate) fn rank_online_playlists(query: &str, playlists: Vec<OnlineAlbum>) -> Vec<OnlineAlbum> {
    if playlists.is_empty() {
        return playlists;
    }
    let q_key = fold_artist_key(query);
    let q_tokens: Vec<String> = query
        .split_whitespace()
        .map(fold_artist_key)
        .filter(|t| t.len() >= 2)
        .collect();

    let mut scored: Vec<(i32, usize, OnlineAlbum)> = playlists
        .into_iter()
        .filter(|p| p.track_count > 0)
        .enumerate()
        .map(|(idx, pl)| {
            let t_key = fold_artist_key(&pl.title);
            let mut score: i32 = 0;
            if !q_key.is_empty() {
                if t_key == q_key {
                    score += 45;
                } else if t_key.starts_with(&q_key) {
                    score += 28;
                } else if t_key.contains(&q_key) {
                    score += 18;
                }
            }
            for tok in &q_tokens {
                if t_key.contains(tok) {
                    score += 10;
                }
            }
            if pl.track_count >= 10 {
                score += 12;
            } else if pl.track_count >= 5 {
                score += 6;
            }
            if pl.cover_url.is_some() {
                score += 4;
            }
            (score, idx, pl)
        })
        .collect();

    scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));

    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for (_, _, pl) in scored {
        let key = fold_artist_key(&pl.title);
        if key.is_empty() || !seen.insert(key) {
            continue;
        }
        out.push(pl);
        if out.len() >= 10 {
            break;
        }
    }
    out
}

async fn fetch_itunes_album_detail(
    client: &reqwest::Client,
    collection_id: &str,
    fallback: &OnlineAlbum,
) -> Result<OnlineAlbumDetail, OnlineError> {
    let resp = client
        .get("https://itunes.apple.com/lookup")
        .query(&[("id", collection_id), ("entity", "song"), ("limit", "200")])
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(OnlineError::Message(format!(
            "album lookup returned status {}",
            resp.status()
        )));
    }
    let text = crate::net::read_text_limited(resp, MAX_SEARCH_JSON_BYTES).await?;
    parse_itunes_album_detail(&text, fallback)
}

pub fn is_http_url(s: &str) -> bool {
    let t = s.trim();
    t.starts_with("http://") || t.starts_with("https://")
}

/// Words that mark a different recording than the album track, unless the
/// track's own title has them too.
const VARIANT_WORDS: &[&str] = &[
    "live",
    "canlı",
    "cover",
    "remix",
    "karaoke",
    "instrumental",
    "8d",
    "slowed",
    "sped up",
    "nightcore",
    "reverb",
    "lyrics video",
    "concert",
    "konser",
];

/// One YouTube search hit, as needed to choose the right recording.
#[derive(Debug, Clone, PartialEq)]
pub struct YtCandidate {
    pub url: String,
    pub title: String,
    pub channel: String,
    pub duration_seconds: Option<f64>,
}

pub fn parse_yt_candidates(json: &str) -> Result<Vec<YtCandidate>, OnlineError> {
    let root: YtNode = serde_json::from_str(json)?;
    Ok(root
        .entries
        .unwrap_or_default()
        .into_iter()
        .filter_map(|n| {
            Some(YtCandidate {
                url: resolve_yt_url(&n)?,
                title: n.title.clone().unwrap_or_default(),
                channel: n.channel.clone().or(n.uploader.clone()).unwrap_or_default(),
                duration_seconds: n.duration,
            })
        })
        .collect())
}

/// Whole-word match on text whose punctuation counts as spaces, so "live"
/// hits "(Live)" but not "Oliver"; `word` may hold spaces ("sped up").
fn has_word(text: &str, word: &str) -> bool {
    let words: String = text
        .chars()
        .map(|c| if c.is_alphanumeric() { c } else { ' ' })
        .collect();
    let padded = format!(
        " {} ",
        words.split_whitespace().collect::<Vec<_>>().join(" ")
    );
    padded.contains(&format!(" {word} "))
}

/// Picks the search hit most likely to be the album recording of `track`,
/// or `None` when no hit is plausible. A hit whose length is far from the
/// track's is rejected; YouTube's official "Artist - Topic" audio uploads,
/// matching titles and higher ranks score up; live, cover, remix and similar
/// variants score down unless the track title has the same word.
pub fn choose_candidate(track: &OnlineTrack, candidates: &[YtCandidate]) -> Option<String> {
    let artist = track.artist.trim().to_lowercase();
    let title = track.title.trim().to_lowercase();
    let mut best: Option<(i64, &YtCandidate)> = None;
    for (rank, c) in candidates.iter().enumerate() {
        let mut score = 10 - 2 * rank as i64;
        if let (Some(want), Some(got)) = (track.duration_seconds, c.duration_seconds) {
            let diff = (want - got).abs();
            if diff > (want * 0.15).max(10.0) {
                continue;
            }
            score += if diff <= 3.0 {
                30
            } else if diff <= 8.0 {
                15
            } else {
                0
            };
        }
        let channel = c.channel.trim().to_lowercase();
        if let Some(name) = channel.strip_suffix(" - topic") {
            score += if !artist.is_empty() && (name == artist || artist.contains(name)) {
                40
            } else {
                5
            };
        } else if !artist.is_empty() && channel.contains(&artist) {
            score += 10;
        }
        let hit = c.title.to_lowercase();
        if !title.is_empty() && hit.contains(&title) {
            score += 10;
        }
        for word in VARIANT_WORDS {
            if has_word(&hit, word) && !has_word(&title, word) {
                score -= 50;
            }
        }
        if best.is_none_or(|(s, _)| score > s) {
            best = Some((score, c));
        }
    }
    best.filter(|(score, _)| *score > -20)
        .map(|(_, c)| c.url.clone())
}

/// What to hand yt-dlp for `track`: its own page when known, else the best of
/// the top search hits ([`choose_candidate`]), else the first hit.
#[cfg(not(target_os = "android"))]
fn pick_source(ytdlp_bin: &str, track: &OnlineTrack) -> String {
    let fallback = yt_search_query(track);
    if !fallback.starts_with("ytsearch1:") {
        return fallback;
    }
    let target = fallback.replacen("ytsearch1:", "ytsearch5:", 1);
    let picked = run_ytdlp_json(
        ytdlp_bin,
        &["--flat-playlist", "--dump-single-json", &target],
    )
    .and_then(|raw| parse_yt_candidates(&raw))
    .map(|hits| choose_candidate(track, &hits));
    match picked {
        Ok(Some(url)) => url,
        Ok(None) => fallback,
        Err(e) => {
            log::warn!("could not rank search hits for '{}': {e}", track.title);
            fallback
        }
    }
}

/// Arguments passed to `yt-dlp` when resolving a direct playback URL.
#[cfg(not(target_os = "android"))]
pub(crate) fn resolve_stream_args(target: &str) -> [&str; 9] {
    [
        "-4",
        "--no-playlist",
        "--user-agent",
        STREAM_USER_AGENT,
        "-f",
        "bestaudio/best",
        "-g",
        "--",
        target,
    ]
}

pub fn yt_search_query(track: &OnlineTrack) -> String {
    if let Some(url) = track
        .source_url
        .as_deref()
        .map(str::trim)
        .filter(|s| is_http_url(s))
    {
        return url.to_owned();
    }
    if track.artist.trim().is_empty() {
        format!("ytsearch1:{}", track.title.trim())
    } else {
        format!("ytsearch1:{} - {}", track.artist.trim(), track.title.trim())
    }
}

pub fn safe_segment(raw: &str) -> String {
    let replaced: String = raw
        .chars()
        .map(|c| {
            if matches!(c, '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*') || c.is_control() {
                '_'
            } else {
                c
            }
        })
        .collect();
    let collapsed = replaced.split_whitespace().collect::<Vec<_>>().join(" ");
    let trimmed = collapsed.trim_matches([' ', '.']);
    if trimmed.is_empty() {
        return "Unknown".into();
    }
    trimmed
        .chars()
        .take(80)
        .collect::<String>()
        .trim_end_matches([' ', '.'])
        .to_owned()
}

/// Destination folders below a library folder for these tags: `[Artist,
/// "Album (Year)"]`, or `[Artist]` when the album is empty. Shared by the
/// downloader and post-download organisation so both use one layout.
pub fn album_folder_segments(
    artist: &str,
    album_artist: &str,
    album: &str,
    year: Option<i32>,
) -> Vec<String> {
    if album.trim().is_empty() {
        let artist = if artist.trim().is_empty() {
            "Singles".into()
        } else {
            safe_segment(artist)
        };
        return vec![artist];
    }

    let artist = if !album_artist.trim().is_empty() {
        safe_segment(album_artist)
    } else if !artist.trim().is_empty() {
        safe_segment(artist)
    } else {
        "Unknown".into()
    };
    let album_name = safe_segment(album);
    let album_dir = match year {
        Some(y) if (1..=9999).contains(&y) => format!("{album_name} ({y})"),
        _ => album_name,
    };
    vec![artist, album_dir]
}

pub fn target_track_stem(track: &OnlineTrack) -> (Vec<String>, String) {
    let title = safe_segment(&track.title);
    let dirs = album_folder_segments(&track.artist, &track.album_artist, &track.album, track.year);
    if track.album.trim().is_empty() {
        return (dirs, title);
    }
    let stem = match (track.disc_no, track.track_no) {
        (Some(d), Some(n)) if d > 1 => format!("{d}-{n:02} - {title}"),
        (_, Some(n)) => format!("{n:02} - {title}"),
        _ => title,
    };
    (dirs, stem)
}

pub use crate::library::tags::clean_online_title;

pub fn write_downloaded_tags(
    path: &Path,
    track: &OnlineTrack,
    cover_bytes: Option<&[u8]>,
) -> Result<(), OnlineError> {
    let mut tagged = lofty::read_from_path(path)
        .map_err(|e| OnlineError::Message(format!("cannot open audio file for tagging: {e}")))?;
    let primary = tagged.primary_tag_type();
    if tagged.tag(primary).is_none() {
        let seeded = match tagged.first_tag() {
            Some(other) => {
                let mut clone = other.clone();
                clone.re_map(primary);
                clone
            }
            None => Tag::new(primary),
        };
        tagged.insert_tag(seeded);
    }
    let Some(tag) = tagged.tag_mut(primary) else {
        return Err(OnlineError::Message(
            "audio format does not support tags".into(),
        ));
    };
    let clean_title = clean_online_title(&track.title);
    if !clean_title.is_empty() {
        tag.set_title(clean_title);
    }
    if !track.artist.trim().is_empty() {
        tag.set_artist(track.artist.trim().to_owned());
    }
    if !track.album.trim().is_empty() {
        tag.set_album(track.album.trim().to_owned());
    }
    let aa = if track.album_artist.trim().is_empty() {
        track.artist.trim()
    } else {
        track.album_artist.trim()
    };
    if !aa.is_empty() && !track.album.trim().is_empty() {
        tag.insert_text(ItemKey::AlbumArtist, aa.to_owned());
    }
    if let Some(n) = track.track_no {
        tag.set_track(n);
    }
    if let Some(d) = track.disc_no {
        tag.set_disk(d);
    }
    if let Some(y) = track
        .year
        .and_then(|y| u16::try_from(y).ok())
        .filter(|&y| y > 0)
    {
        tag.set_date(Timestamp {
            year: y,
            ..Timestamp::default()
        });
    }
    if let Some(genre) = track
        .genre
        .as_deref()
        .and_then(crate::metadata::catalog::normalize_genre)
    {
        tag.set_genre(genre);
    }
    if let Some(bytes) = cover_bytes
        && let Some((mime, data)) = prepare_picture_bytes(bytes)
    {
        tag.remove_picture_type(PictureType::CoverFront);
        tag.push_picture(
            Picture::unchecked(data)
                .pic_type(PictureType::CoverFront)
                .mime_type(mime)
                .build(),
        );
    }

    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let tmp = path.with_file_name(format!(".{name}.neomodern-dl.tmp"));
    let res = (|| -> Result<(), OnlineError> {
        std::fs::copy(path, &tmp)?;
        tagged
            .save_to_path(&tmp, WriteOptions::default())
            .map_err(|e| OnlineError::Message(format!("cannot save tags: {e}")))?;
        std::fs::rename(&tmp, path)?;
        Ok(())
    })();
    if res.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    res
}

fn prepare_picture_bytes(bytes: &[u8]) -> Option<(MimeType, Vec<u8>)> {
    if bytes.starts_with(&[0x89, b'P', b'N', b'G']) {
        return Some((MimeType::Png, bytes.to_vec()));
    }
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return Some((MimeType::Jpeg, bytes.to_vec()));
    }
    let img = image::load_from_memory(bytes).ok()?;
    let mut buf = Vec::new();
    img.write_to(&mut Cursor::new(&mut buf), ImageFormat::Jpeg)
        .ok()?;
    Some((MimeType::Jpeg, buf))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ItunesEnvelope {
    #[serde(default)]
    results: Vec<ItunesItem>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ItunesItem {
    #[serde(default)]
    wrapper_type: String,
    collection_id: Option<u64>,
    track_id: Option<u64>,
    collection_name: Option<String>,
    artist_name: Option<String>,
    track_name: Option<String>,
    track_number: Option<u32>,
    disc_number: Option<u32>,
    track_count: Option<u32>,
    track_time_millis: Option<u64>,
    release_date: Option<String>,
    artwork_url100: Option<String>,
}

fn parse_year(iso: Option<&str>) -> Option<i32> {
    iso.and_then(|s| s.get(..4))
        .and_then(|y| y.parse::<i32>().ok())
        .filter(|&y| (1..=9999).contains(&y))
}

fn highres_itunes_cover(url: Option<&str>) -> Option<String> {
    url.map(|u| u.replace("100x100bb", "1000x1000bb"))
}

pub fn parse_itunes_albums(json: &str) -> Result<Vec<OnlineAlbum>, OnlineError> {
    let env: ItunesEnvelope = serde_json::from_str(json)?;
    let mut out = Vec::new();
    for item in env.results {
        let Some(id) = item.collection_id else {
            continue;
        };
        let Some(title) = item.collection_name.filter(|s| !s.trim().is_empty()) else {
            continue;
        };
        let artist = item.artist_name.unwrap_or_default();
        out.push(OnlineAlbum {
            id: format!("itunes:{id}"),
            title,
            artist,
            year: parse_year(item.release_date.as_deref()),
            track_count: item.track_count.unwrap_or(0),
            cover: None,
            cover_url: highres_itunes_cover(item.artwork_url100.as_deref()),
            source_url: None,
        });
    }
    Ok(out)
}

pub fn parse_itunes_album_detail(
    json: &str,
    fallback: &OnlineAlbum,
) -> Result<OnlineAlbumDetail, OnlineError> {
    let env: ItunesEnvelope = serde_json::from_str(json)?;
    let mut album = fallback.clone();
    if let Some(col) = env.results.iter().find(|i| i.wrapper_type == "collection") {
        if let Some(title) = col
            .collection_name
            .as_ref()
            .filter(|s| !s.trim().is_empty())
        {
            album.title = title.clone();
        }
        if let Some(artist) = col.artist_name.as_ref().filter(|s| !s.trim().is_empty()) {
            album.artist = artist.clone();
        }
        if album.year.is_none() {
            album.year = parse_year(col.release_date.as_deref());
        }
        if album.cover_url.is_none() {
            album.cover_url = highres_itunes_cover(col.artwork_url100.as_deref());
        }
        if let Some(tc) = col.track_count {
            album.track_count = tc;
        }
    }

    let mut tracks = Vec::new();
    for item in env.results {
        if item.wrapper_type != "track" {
            continue;
        }
        let Some(title) = item.track_name.filter(|s| !s.trim().is_empty()) else {
            continue;
        };
        let artist = item
            .artist_name
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| album.artist.clone());
        let id = item
            .track_id
            .map(|n| format!("itunes:{n}"))
            .unwrap_or_else(|| format!("{}:{}", album.id, tracks.len() + 1));
        tracks.push(OnlineTrack {
            id,
            title,
            artist,
            album: album.title.clone(),
            album_artist: album.artist.clone(),
            track_no: item.track_number,
            disc_no: item.disc_number,
            year: album
                .year
                .or_else(|| parse_year(item.release_date.as_deref())),
            duration_seconds: item.track_time_millis.map(|ms| ms as f64 / 1000.0),
            source_url: None,
            cover: album.cover.clone(),
            cover_url: album.cover_url.clone(),
            genre: None,
        });
    }
    tracks.sort_by_key(|t| (t.disc_no.unwrap_or(1), t.track_no.unwrap_or(u32::MAX)));
    if album.track_count == 0 {
        album.track_count = tracks.len() as u32;
    }
    Ok(OnlineAlbumDetail { album, tracks })
}

#[derive(Deserialize, Default)]
#[serde(default)]
struct YtThumb {
    url: Option<String>,
}

#[derive(Deserialize, Default)]
#[serde(default)]
struct YtNode {
    #[serde(rename = "_type")]
    kind: Option<String>,
    id: Option<String>,
    title: Option<String>,
    url: Option<String>,
    webpage_url: Option<String>,
    uploader: Option<String>,
    channel: Option<String>,
    artist: Option<String>,
    track: Option<String>,
    album: Option<String>,
    release_year: Option<i32>,
    duration: Option<f64>,
    thumbnail: Option<String>,
    thumbnails: Vec<YtThumb>,
    entries: Option<Vec<YtNode>>,
}

fn clean_yt_artist(raw: Option<String>) -> String {
    raw.map(|s| {
        s.trim()
            .strip_suffix(" - Topic")
            .unwrap_or(s.trim())
            .to_owned()
    })
    .unwrap_or_default()
}

fn pick_yt_thumb(node: &YtNode) -> Option<String> {
    node.thumbnail
        .clone()
        .filter(|s| !s.is_empty())
        .or_else(|| {
            node.thumbnails
                .iter()
                .rev()
                .filter_map(|t| t.url.clone())
                .find(|s| !s.is_empty())
        })
}

fn resolve_yt_url(node: &YtNode) -> Option<String> {
    if let Some(u) = node.webpage_url.as_deref().filter(|s| is_http_url(s)) {
        return Some(u.to_owned());
    }
    if let Some(u) = node.url.as_deref().filter(|s| is_http_url(s)) {
        return Some(u.to_owned());
    }
    node.id
        .as_deref()
        .filter(|s| !s.trim().is_empty())
        .map(|id| format!("https://www.youtube.com/watch?v={id}"))
}

pub fn parse_ytdlp_flat_json(
    json: &str,
    pasted_url: Option<&str>,
) -> Result<SearchResults, OnlineError> {
    let root: YtNode = serde_json::from_str(json)?;
    if let Some(entries) = root.entries {
        let is_playlist =
            pasted_url.is_some() && (root.kind.as_deref() == Some("playlist") || entries.len() > 1);
        let playlist_title = root
            .title
            .clone()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| "Playlist".into());
        let playlist_artist = clean_yt_artist(root.artist.or(root.channel).or(root.uploader));
        let playlist_thumb = root
            .thumbnail
            .clone()
            .or_else(|| root.thumbnails.last().and_then(|t| t.url.clone()));

        let mut tracks = Vec::new();
        for (i, e) in entries.into_iter().enumerate() {
            let Some(source_url) = resolve_yt_url(&e) else {
                continue;
            };
            let title = e
                .track
                .clone()
                .filter(|s| !s.trim().is_empty())
                .or_else(|| e.title.clone())
                .unwrap_or_else(|| "Untitled".into());
            let artist = clean_yt_artist(
                e.artist
                    .clone()
                    .or_else(|| e.channel.clone())
                    .or_else(|| e.uploader.clone()),
            );
            let thumb = pick_yt_thumb(&e).or_else(|| playlist_thumb.clone());
            tracks.push(OnlineTrack {
                id: e.id.unwrap_or_else(|| source_url.clone()),
                title,
                artist: if artist.is_empty() {
                    playlist_artist.clone()
                } else {
                    artist
                },
                album: if is_playlist {
                    e.album.unwrap_or_else(|| playlist_title.clone())
                } else {
                    e.album.unwrap_or_default()
                },
                album_artist: if is_playlist {
                    playlist_artist.clone()
                } else {
                    String::new()
                },
                track_no: is_playlist.then_some((i + 1) as u32),
                disc_no: None,
                year: e.release_year,
                duration_seconds: e.duration,
                source_url: Some(source_url),
                cover: None,
                cover_url: thumb,
                genre: None,
            });
        }

        let albums = match pasted_url {
            Some(url) if is_playlist => vec![OnlineAlbum {
                id: format!("ytpl:{url}"),
                title: playlist_title,
                artist: playlist_artist,
                year: root.release_year,
                track_count: tracks.len() as u32,
                cover: None,
                cover_url: playlist_thumb
                    .or_else(|| tracks.first().and_then(|t| t.cover_url.clone())),
                source_url: Some(url.to_owned()),
            }],
            _ => Vec::new(),
        };

        return Ok(SearchResults {
            artists: Vec::new(),
            albums,
            tracks,
        });
    }

    let source_url = resolve_yt_url(&root)
        .or_else(|| pasted_url.map(str::to_owned))
        .ok_or_else(|| OnlineError::Message("no playable track found".into()))?;
    let title = root
        .track
        .clone()
        .filter(|s| !s.trim().is_empty())
        .or_else(|| root.title.clone())
        .unwrap_or_else(|| "Untitled".into());
    let artist = clean_yt_artist(
        root.artist
            .clone()
            .or_else(|| root.channel.clone())
            .or_else(|| root.uploader.clone()),
    );
    let thumb = pick_yt_thumb(&root);
    Ok(SearchResults {
        artists: Vec::new(),
        albums: Vec::new(),
        tracks: vec![OnlineTrack {
            id: root.id.unwrap_or_else(|| source_url.clone()),
            title,
            artist,
            album: root.album.unwrap_or_default(),
            album_artist: String::new(),
            track_no: None,
            disc_no: None,
            year: root.release_year,
            duration_seconds: root.duration,
            source_url: Some(source_url),
            cover: None,
            cover_url: thumb,
            genre: None,
        }],
    })
}

fn is_valid_yt_video_id(s: &str) -> bool {
    s.len() == 11
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

pub(crate) fn extract_youtube_video_id(url_or_id: &str) -> Option<String> {
    let t = url_or_id.trim();
    if is_valid_yt_video_id(t) {
        return Some(t.to_owned());
    }
    let after_scheme = t
        .strip_prefix("https://")
        .or_else(|| t.strip_prefix("http://"))?;
    let (authority, rest) = match after_scheme.find(['/', '?']) {
        Some(idx) => (&after_scheme[..idx], &after_scheme[idx..]),
        None => (after_scheme, ""),
    };
    let host = authority
        .split('@')
        .next_back()
        .unwrap_or(authority)
        .split(':')
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    if host == "youtu.be" {
        let id = rest
            .trim_start_matches('/')
            .split(['?', '#', '/'])
            .next()
            .unwrap_or("");
        return is_valid_yt_video_id(id).then(|| id.to_owned());
    }
    let is_yt = host == "youtube.com"
        || host.ends_with(".youtube.com")
        || host == "youtube-nocookie.com"
        || host.ends_with(".youtube-nocookie.com");
    if !is_yt {
        return None;
    }
    if let Some((_, query_part)) = rest.split_once('?') {
        let query = query_part.split('#').next().unwrap_or("");
        for pair in query.split('&') {
            if let Some(val) = pair.strip_prefix("v=")
                && is_valid_yt_video_id(val)
            {
                return Some(val.to_owned());
            }
        }
    }
    let path = rest.split(['?', '#']).next().unwrap_or("");
    for prefix in ["/shorts/", "/embed/", "/live/", "/v/"] {
        if let Some(after) = path.strip_prefix(prefix) {
            let id = after.split('/').next().unwrap_or("");
            if is_valid_yt_video_id(id) {
                return Some(id.to_owned());
            }
        }
    }
    None
}

fn extract_yt_text(val: &serde_json::Value) -> String {
    if let Some(runs) = val.get("runs").and_then(|v| v.as_array()) {
        let mut out = String::new();
        for run in runs {
            if let Some(t) = run.get("text").and_then(|v| v.as_str()) {
                out.push_str(t);
            }
        }
        return out;
    }
    val.get("simpleText")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_owned()
}

fn parse_yt_duration_text(text: &str) -> Option<f64> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return None;
    }
    let parts: Vec<u64> = trimmed
        .split(':')
        .map(|p| p.trim().parse::<u64>().ok())
        .collect::<Option<Vec<_>>>()?;
    match parts.as_slice() {
        [m, s] => Some((m * 60 + s) as f64),
        [h, m, s] => Some((h * 3600 + m * 60 + s) as f64),
        _ => None,
    }
}

fn walk_innertube_video_renderers(
    val: &serde_json::Value,
    max_results: usize,
    seen: &mut HashSet<String>,
    out: &mut Vec<(YtCandidate, Option<String>)>,
) {
    if out.len() >= max_results {
        return;
    }
    match val {
        serde_json::Value::Array(arr) => {
            for item in arr {
                if out.len() >= max_results {
                    break;
                }
                walk_innertube_video_renderers(item, max_results, seen, out);
            }
        }
        serde_json::Value::Object(map) => {
            if let Some(vr) = map.get("videoRenderer").and_then(|v| v.as_object())
                && let Some(video_id) = vr.get("videoId").and_then(|v| v.as_str())
                && is_valid_yt_video_id(video_id)
                && !seen.contains(video_id)
            {
                let duration_seconds = vr
                    .get("lengthText")
                    .map(extract_yt_text)
                    .as_deref()
                    .and_then(parse_yt_duration_text);
                if let Some(dur) = duration_seconds {
                    let title = vr
                        .get("title")
                        .map(extract_yt_text)
                        .unwrap_or_default()
                        .trim()
                        .to_owned();
                    if !title.is_empty() {
                        let channel = ["ownerText", "longBylineText", "shortBylineText"]
                            .into_iter()
                            .filter_map(|k| vr.get(k).map(extract_yt_text))
                            .map(|s| s.trim().to_owned())
                            .find(|s| !s.is_empty())
                            .unwrap_or_default();
                        let thumb = vr
                            .get("thumbnail")
                            .and_then(|t| t.get("thumbnails"))
                            .and_then(|a| a.as_array())
                            .and_then(|arr| {
                                arr.iter()
                                    .rev()
                                    .filter_map(|t| t.get("url").and_then(|u| u.as_str()))
                                    .find(|u| is_http_url(u))
                                    .map(str::to_owned)
                            });
                        seen.insert(video_id.to_owned());
                        out.push((
                            YtCandidate {
                                url: format!("https://www.youtube.com/watch?v={video_id}"),
                                title,
                                channel,
                                duration_seconds: Some(dur),
                            },
                            thumb,
                        ));
                    }
                }
            }
            for child in map.values() {
                if out.len() >= max_results {
                    break;
                }
                walk_innertube_video_renderers(child, max_results, seen, out);
            }
        }
        _ => {}
    }
}

pub(crate) fn parse_innertube_search_candidates(
    json: &str,
    max_results: usize,
) -> Vec<(YtCandidate, Option<String>)> {
    let Ok(val) = serde_json::from_str::<serde_json::Value>(json) else {
        return Vec::new();
    };
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    walk_innertube_video_renderers(&val, max_results, &mut seen, &mut out);
    out
}

pub(crate) fn parse_innertube_player_m4a(
    json: &str,
) -> Result<(String, Option<u64>, Option<f64>), OnlineError> {
    let root: serde_json::Value = serde_json::from_str(json)?;
    let adaptive = root
        .pointer("/streamingData/adaptiveFormats")
        .and_then(|v| v.as_array())
        .into_iter()
        .flatten();
    let legacy = root
        .pointer("/streamingData/formats")
        .and_then(|v| v.as_array())
        .into_iter()
        .flatten();
    let formats: Vec<&serde_json::Value> = adaptive.chain(legacy).collect();

    let extract = |f: &&serde_json::Value| -> Option<(String, Option<u64>, Option<f64>)> {
        let url = f
            .get("url")
            .and_then(|v| v.as_str())
            .filter(|u| u.starts_with("https://"))?;
        let content_len = f.get("contentLength").and_then(|v| {
            v.as_str()
                .and_then(|s| s.parse::<u64>().ok())
                .or_else(|| v.as_u64())
        });
        let dur = f
            .get("approxDurationMs")
            .and_then(|v| {
                v.as_str()
                    .and_then(|s| s.parse::<f64>().ok())
                    .or_else(|| v.as_f64())
            })
            .map(|ms| ms / 1000.0);
        Some((url.to_owned(), content_len, dur))
    };

    if let Some(found) = formats
        .iter()
        .filter(|f| f.get("itag").and_then(|v| v.as_u64()) == Some(140))
        .find_map(extract)
    {
        return Ok(found);
    }
    if let Some(found) = formats
        .iter()
        .filter(|f| {
            f.get("mimeType")
                .and_then(|v| v.as_str())
                .is_some_and(|m| m.starts_with("audio/mp4"))
        })
        .find_map(extract)
    {
        return Ok(found);
    }
    if let Some(found) = formats
        .iter()
        .filter(|f| {
            f.get("mimeType")
                .and_then(|v| v.as_str())
                .is_some_and(|m| m.starts_with("audio/"))
        })
        .find_map(extract)
    {
        return Ok(found);
    }

    let reason = root
        .pointer("/playabilityStatus/reason")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("no playable audio stream found");
    Err(OnlineError::Message(reason.to_owned()))
}

#[cfg_attr(not(target_os = "android"), allow(dead_code))]
fn parse_visitor_data_token(text: &str) -> String {
    for (idx, _) in text.match_indices("\"Cgt") {
        let rest = &text[idx + 1..];
        if let Some(end) = rest.find('"') {
            let candidate = &rest[..end];
            if !candidate.is_empty()
                && candidate
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'%'))
            {
                return candidate.to_owned();
            }
        }
    }
    String::new()
}

#[cfg_attr(not(target_os = "android"), allow(dead_code))]
async fn fetch_innertube_visitor_data(client: &reqwest::Client) -> String {
    let Ok(resp) = client
        .get("https://www.youtube.com/sw.js_data")
        .header(reqwest::header::USER_AGENT, VISIONOS_UA)
        .send()
        .await
    else {
        return String::new();
    };
    if !resp.status().is_success() {
        return String::new();
    }
    let Ok(text) = crate::net::read_text_limited(resp, MAX_INNERTUBE_BYTES).await else {
        return String::new();
    };
    parse_visitor_data_token(&text)
}

#[cfg_attr(not(target_os = "android"), allow(dead_code))]
async fn fetch_innertube_search_raw(
    client: &reqwest::Client,
    query: &str,
    max_results: usize,
) -> Result<Vec<(YtCandidate, Option<String>)>, OnlineError> {
    let body = serde_json::json!({
        "context": {
            "client": {
                "clientName": "WEB",
                "clientVersion": "2.20250312.04.00",
                "hl": "en",
                "gl": "US"
            }
        },
        "query": query
    });
    let resp = client
        .post("https://www.youtube.com/youtubei/v1/search?prettyPrint=false")
        .header(reqwest::header::USER_AGENT, VISIONOS_UA)
        .header(reqwest::header::ORIGIN, "https://www.youtube.com")
        .json(&body)
        .send()
        .await?;
    if !resp.status().is_success() {
        return Err(OnlineError::Message(format!(
            "YouTube search returned status {}",
            resp.status()
        )));
    }
    let text = crate::net::read_text_limited(resp, MAX_INNERTUBE_BYTES).await?;
    Ok(parse_innertube_search_candidates(&text, max_results))
}

#[cfg_attr(not(target_os = "android"), allow(dead_code))]
async fn hydrate_track_covers(
    client: &reqwest::Client,
    covers_dir: &Path,
    tracks: &mut [OnlineTrack],
) {
    let mut handles = Vec::new();
    for t in tracks.iter().take(12) {
        if t.cover.is_none()
            && let Some(url) = t.cover_url.clone()
        {
            let client = client.clone();
            let dir = covers_dir.to_path_buf();
            handles.push(tokio::task::spawn(async move {
                let cached = ensure_cached_cover(&client, &dir, &url).await;
                (url, cached)
            }));
        }
    }
    let mut resolved = HashMap::new();
    for h in handles {
        if let Ok((url, Some(path))) = h.await {
            resolved.insert(url, path);
        }
    }
    for t in tracks.iter_mut() {
        if t.cover.is_none()
            && let Some(url) = &t.cover_url
            && let Some(path) = resolved.get(url)
        {
            t.cover = Some(path.clone());
        }
    }
}

#[cfg_attr(not(target_os = "android"), allow(dead_code))]
async fn fetch_innertube_tracks(
    client: &reqwest::Client,
    covers_dir: &Path,
    query: &str,
) -> Result<Vec<OnlineTrack>, OnlineError> {
    let raw = fetch_innertube_search_raw(client, query, 12).await?;
    let mut tracks: Vec<OnlineTrack> = raw
        .into_iter()
        .map(|(c, thumb)| {
            let channel_artist = clean_yt_artist(Some(c.channel));
            let (artist, title) = if let Some((a, t)) = c.title.split_once(" - ")
                && !a.trim().is_empty()
                && !t.trim().is_empty()
            {
                (a.trim().to_owned(), t.trim().to_owned())
            } else {
                let title = c.title.trim();
                (
                    channel_artist,
                    if title.is_empty() {
                        "Untitled".to_owned()
                    } else {
                        title.to_owned()
                    },
                )
            };
            let id = extract_youtube_video_id(&c.url).unwrap_or_else(|| c.url.clone());
            OnlineTrack {
                id,
                title,
                artist,
                album: String::new(),
                album_artist: String::new(),
                track_no: None,
                disc_no: None,
                year: None,
                duration_seconds: c.duration_seconds,
                source_url: Some(c.url),
                cover: None,
                cover_url: thumb,
                genre: None,
            }
        })
        .collect();
    hydrate_track_covers(client, covers_dir, &mut tracks).await;
    Ok(tracks)
}

#[cfg_attr(not(target_os = "android"), allow(dead_code))]
async fn resolve_innertube_m4a(
    client: &reqwest::Client,
    track: &OnlineTrack,
) -> Result<(String, Option<u64>, Option<f64>), OnlineError> {
    let video_id = match track
        .source_url
        .as_deref()
        .and_then(extract_youtube_video_id)
    {
        Some(id) => id,
        None => {
            let q = if track.artist.trim().is_empty() {
                track.title.trim().to_owned()
            } else {
                format!("{} - {}", track.artist.trim(), track.title.trim())
            };
            let raw = fetch_innertube_search_raw(client, &q, 5).await?;
            let candidates: Vec<YtCandidate> = raw.into_iter().map(|(c, _)| c).collect();
            let chosen_url = choose_candidate(track, &candidates)
                .or_else(|| candidates.first().map(|c| c.url.clone()))
                .ok_or_else(|| OnlineError::Message("no matching YouTube track found".into()))?;
            extract_youtube_video_id(&chosen_url)
                .ok_or_else(|| OnlineError::Message("invalid YouTube video ID".into()))?
        }
    };

    let visitor_data = fetch_innertube_visitor_data(client).await;
    let body = serde_json::json!({
        "context": {
            "client": {
                "clientName": "VISIONOS",
                "clientVersion": "1.02",
                "deviceMake": "Apple",
                "deviceModel": "RealityDevice17,1",
                "userAgent": VISIONOS_UA,
                "osName": "visionOS",
                "osVersion": "26.5.23O471",
                "hl": "en",
                "timeZone": "UTC",
                "utcOffsetMinutes": 0,
                "visitorData": visitor_data
            }
        },
        "videoId": video_id,
        "contentCheckOk": true,
        "racyCheckOk": true
    });
    let mut req = client
        .post("https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
        .header(reqwest::header::USER_AGENT, VISIONOS_UA)
        .header("X-Youtube-Client-Name", "101")
        .header("X-Youtube-Client-Version", "1.02")
        .header(reqwest::header::ORIGIN, "https://www.youtube.com");
    if !visitor_data.is_empty() {
        req = req.header("X-Goog-Visitor-Id", &visitor_data);
    }
    let resp = req.json(&body).send().await?;
    if !resp.status().is_success() {
        return Err(OnlineError::Message(format!(
            "YouTube player returned status {}",
            resp.status()
        )));
    }
    let text = crate::net::read_text_limited(resp, MAX_INNERTUBE_BYTES).await?;
    parse_innertube_player_m4a(&text)
}

#[cfg(test)]
mod tests;
