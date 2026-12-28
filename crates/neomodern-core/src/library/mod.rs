//! Music library: folder scanning (`walkdir`), tags and embedded covers
//! (`lofty`), SQLite storage (`rusqlite`). Covers are written to a cache
//! folder and shown through the asset protocol, never sent over IPC as
//! base64 (architecture rule 4). Song lists are paged over IPC (rule 4).
//!
//! * [`db`] – schema (versioned with `PRAGMA user_version`) and queries.
//! * [`scan`] – incremental folder scan: walk, read tags, extract covers.
//! * [`Library`] – thread-safe facade: one SQLite connection behind a
//!   mutex, a change `version` counter and a `scanning` flag.
//!
//! Scans run on a background thread, one at a time. Folders requested while
//! a scan is running are queued and processed by the same worker thread.
//! The database lock is only held while a batch (~500 files) is written, so
//! queries stay responsive during a scan.

pub mod alpha;
pub mod autoplay;
pub mod cover_color;
pub mod db;
pub mod m3u;
pub mod pcm_verify;
pub mod playlist_import;
pub mod podcast;
pub mod profiles;
pub mod quality;
pub mod relocate;
pub mod scan;
pub mod tags;

use crate::queue::Track;
use rusqlite::Connection;
use serde::Serialize;
use std::collections::{HashMap, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

pub use db::{FolderBrowseEntry, FolderBrowsePage, SortDir, SortOrder, SortSpec, TrashedTrackRow};
pub use db::{PendingTrackInput, PendingTrackRow};
pub use playlist_import::{ImportMatchRow, PlaylistImportPreview};
pub use podcast::{
    PodcastDownloadInfo, PodcastEpisodeRow, PodcastEpisodeState, PodcastFeedRow, PodcastPlayback,
    PodcastUpsertOutcome,
};
pub use profiles::{
    DEFAULT_FIRST_PROFILE_NAME, MAX_PROFILES, PROFILE_COLORS, Profile, ProfileId, ProfileSummary,
};
pub use quality::{AudioQualityInfo, DuplicateGroup, DuplicateTrack, QualitySummary};
pub use scan::ScanStats;

#[derive(Debug, thiserror::Error)]
pub enum LibraryError {
    #[error("database error: {0}")]
    Db(#[from] rusqlite::Error),
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
    #[error("{0} not found")]
    NotFound(String),
    #[error("{0}")]
    Other(String),
}

pub type Result<T> = std::result::Result<T, LibraryError>;

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FolderInfo {
    pub id: i64,
    pub path: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryStats {
    pub tracks: u64,
    pub albums: u64,
    pub version: u64,
    pub scanning: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackMeta {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TrackRow {
    pub id: i64,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_id: Option<i64>,
    pub track_no: Option<u32>,
    pub disc_no: Option<u32>,
    pub year: Option<i32>,
    pub duration_ms: Option<u64>,
    pub path: String,
    /// Absolute path of the album's cached cover, if any.
    pub cover: Option<String>,
    /// How many times it was played (0 where a list does not count).
    pub plays: u32,
    /// When it was added to the playlist (unix seconds); only in playlist
    /// listings.
    pub added_to_playlist: Option<i64>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct AlbumRow {
    pub id: i64,
    pub title: String,
    pub album_artist: String,
    pub year: Option<i32>,
    pub track_count: u32,
    /// Absolute path of the cover file in the cache folder, if any.
    pub cover: Option<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PlaylistInfo {
    pub id: i64,
    pub name: String,
    pub track_count: u32,
    pub cover: Option<String>,
    pub album_covers: Vec<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FavoriteRef {
    pub track_id: i64,
    pub path: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NewListenEvent {
    pub path: String,
    pub title: String,
    pub artist: String,
    pub duration_ms: Option<u64>,
    pub started_at: i64,
    pub ended_at: i64,
    pub listened_ms: u64,
    pub completed: bool,
    pub skipped: bool,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct StatsSummary {
    pub total_listened_ms: u64,
    pub play_count: u64,
    pub raw_event_count: u64,
    pub skip_count: u64,
    pub completed_count: u64,
    pub unique_tracks: u64,
    pub unique_artists: u64,
    pub unique_albums: u64,
    pub active_days: u64,
    pub longest_streak_days: u64,
    pub current_streak_days: u64,
    pub top_hour: Option<u32>,
    pub top_weekday: Option<u32>,
    pub first_listen_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TopTrackStat {
    pub track_id: Option<i64>,
    pub path: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub cover: Option<String>,
    pub play_count: u64,
    pub listened_ms: u64,
    pub skip_count: u64,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TopArtistStat {
    pub artist: String,
    pub cover: Option<String>,
    pub play_count: u64,
    pub listened_ms: u64,
    pub unique_tracks: u64,
    pub skip_count: u64,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TopAlbumStat {
    pub album: String,
    pub artist: String,
    pub album_id: Option<i64>,
    pub cover: Option<String>,
    pub play_count: u64,
    pub listened_ms: u64,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TopGenreStat {
    pub genre: String,
    pub play_count: u64,
    pub listened_ms: u64,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct BucketStat {
    pub label: String,
    pub listened_ms: u64,
    pub play_count: u64,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct RecentListen {
    pub id: i64,
    pub track_id: Option<i64>,
    pub path: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub cover: Option<String>,
    pub started_at: i64,
    pub listened_ms: u64,
    pub completed: bool,
    pub skipped: bool,
    pub source: String,
}

/// How many answers of [`Library::listening_stats`] are kept.
const STATS_CACHE_SIZE: usize = 6;

#[derive(Debug, Clone, PartialEq, Eq)]
struct StatsKey {
    profile: i64,
    from: Option<i64>,
    to: Option<i64>,
    version: u64,
    listens: i64,
    newest: i64,
    hour: u64,
}

struct StatsCacheEntry {
    key: StatsKey,
    value: ListeningStats,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ListeningStats {
    pub summary: StatsSummary,
    pub top_tracks_by_plays: Vec<TopTrackStat>,
    pub top_tracks_by_time: Vec<TopTrackStat>,
    pub top_artists_by_time: Vec<TopArtistStat>,
    pub top_albums_by_time: Vec<TopAlbumStat>,
    pub top_genres: Vec<TopGenreStat>,
    pub by_hour: Vec<BucketStat>,
    pub by_weekday: Vec<BucketStat>,
    pub by_month: Vec<BucketStat>,
    pub recent: Vec<RecentListen>,
    pub available_years: Vec<i32>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct DynamicMix {
    pub id: String,
    pub kind: String,
    pub title_key: String,
    pub subject: Option<String>,
    /// What `subject` is, for the cover: `artist` or `genre`.
    pub subject_kind: Option<String>,
    pub subtitle_key: String,
    pub track_count: u32,
    pub album_covers: Vec<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct RecentTrack {
    pub track: TrackRow,
    pub started_at: i64,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct HomeFeed {
    pub recently_played_albums: Vec<AlbumRow>,
    pub recently_played_tracks: Vec<RecentTrack>,
    pub recently_added_albums: Vec<AlbumRow>,
    pub favorite_tracks: Vec<TrackRow>,
    pub favorite_count: u64,
    pub mixes: Vec<DynamicMix>,
    pub has_history: bool,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct HomeMixDetail {
    pub mix: DynamicMix,
    pub tracks: Vec<TrackRow>,
}

/// Result of importing an M3U playlist.
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ImportedPlaylist {
    pub playlist: PlaylistInfo,
    pub matched: usize,
    /// Entries with no matching song in this library.
    pub missing: usize,
}

/// Result of saving the queue as a playlist.
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SavedPlaylist {
    pub playlist: PlaylistInfo,
    /// Queue entries that are not in the library and were left out.
    pub skipped: usize,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AlbumDetail {
    pub album: AlbumRow,
    pub tracks: Vec<TrackRow>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ArtistRow {
    pub name: String,
    pub track_count: u32,
    pub album_count: u32,
    pub cover: Option<String>,
    pub play_count: u64,
    pub listened_ms: u64,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ArtistMeta {
    pub name: String,
    pub image: Option<String>,
    pub bio: Option<String>,
    pub fetched_at: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub online_albums_json: Option<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ArtistTopTrack {
    pub track: TrackRow,
    pub play_count: u64,
    pub listened_ms: u64,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ArtistProfile {
    pub name: String,
    pub track_count: u32,
    pub album_count: u32,
    pub total_duration_ms: u64,
    pub genres: Vec<String>,
    pub play_count: u64,
    pub listened_ms: u64,
    pub image: Option<String>,
    pub bio: Option<String>,
    pub fetched_at: Option<i64>,
    pub fallback_cover: Option<String>,
    pub popular_tracks: Vec<ArtistTopTrack>,
    pub albums: Vec<AlbumRow>,
    pub tracks: Vec<TrackRow>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub online_albums_json: Option<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct GenreRow {
    pub name: String,
    pub track_count: u32,
    pub cover: Option<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct GenreDetail {
    pub name: String,
    pub albums: Vec<AlbumRow>,
    /// Tracks are fetched in pages with `genre_tracks_page`.
    pub track_count: u32,
    pub duration_ms: u64,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct Page<T> {
    pub total: u64,
    pub items: Vec<T>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ScanProgress {
    pub folder: String,
    pub scanned: u64,
    pub done: bool,
}

/// Callbacks into the host application (Tauri events in the app, no-ops in
/// tests).
pub struct Hooks {
    pub on_progress: Box<dyn Fn(ScanProgress) + Send + Sync>,
    /// Called with the new version after every change.
    pub on_changed: Box<dyn Fn(u64) + Send + Sync>,
}

impl Hooks {
    pub fn none() -> Self {
        Self {
            on_progress: Box::new(|_| {}),
            on_changed: Box::new(|_| {}),
        }
    }
}

pub struct Library {
    conn: Mutex<Connection>,
    /// Cache: album covers and other files that can be made again.
    covers_dir: PathBuf,
    /// User data: images the user chose (playlist covers). Never in the
    /// cache, so clearing the cache does not lose them.
    user_images_dir: PathBuf,
    /// User data: recoverable Trash folder for deleted tracks.
    trash_dir: PathBuf,
    /// Podcast episode files downloaded inside the app (never music tracks).
    podcasts_dir: PathBuf,
    version: AtomicU64,
    scanning: AtomicBool,
    queue: Mutex<VecDeque<(i64, PathBuf)>>,
    cover_colors: Mutex<HashMap<String, Option<[u8; 3]>>>,
    hooks: Hooks,
    /// The profile whose data the profile-less methods use (K24).
    active: AtomicI64,
    /// Wrong PIN guesses per profile: (count, last try) (K25).
    pin_tries: Mutex<HashMap<i64, (u32, std::time::Instant)>>,
    /// Recent answers of `listening_stats` (see there).
    stats_cache: Mutex<Vec<StatsCacheEntry>>,
    /// Folders whose next scan must not remove tracks it does not find
    /// (the first scan after a backup import, docs/BACKUP.md).
    keep_missing: Mutex<std::collections::HashSet<i64>>,
}

/// Name of the pre-profiles database copy, next to the database.
pub const BEFORE_PROFILES_BACKUP: &str = "library-before-profiles.sqlite3";

impl Library {
    /// Opens the library; a database without profiles gets one named after
    /// the OS user (see [`Library::open_with_first_profile_name`]).
    pub fn open(db_path: &Path, covers_dir: &Path, hooks: Hooks) -> Result<Self> {
        Self::open_with_first_profile_name(
            db_path,
            covers_dir,
            hooks,
            &profiles::default_first_profile_name(),
        )
    }

    /// Like [`Library::open`]; `first_profile_name` names profile 1 when the
    /// schema v14 migration creates it. Before that migration rewrites
    /// tables, the database is copied to `library-before-profiles.sqlite3`
    /// next to it (kept if it already exists).
    pub fn open_with_first_profile_name(
        db_path: &Path,
        covers_dir: &Path,
        hooks: Hooks,
        first_profile_name: &str,
    ) -> Result<Self> {
        if let Some(dir) = db_path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        std::fs::create_dir_all(covers_dir)?;
        let conn = Connection::open(db_path)?;
        // Before anything reads the file: its indexes may use the collation.
        db::register_collation(&conn)?;
        backup_before_profiles(&conn, db_path)?;
        db::init_with_first_profile(&conn, first_profile_name)?;
        let mut lib = Self::with_connection(conn, covers_dir, hooks);
        if let Some(dir) = db_path.parent() {
            lib.trash_dir = dir.join("trash");
        }
        Ok(lib)
    }

    fn with_connection(conn: Connection, covers_dir: &Path, hooks: Hooks) -> Self {
        Self {
            conn: Mutex::new(conn),
            covers_dir: covers_dir.to_path_buf(),
            user_images_dir: covers_dir.to_path_buf(),
            trash_dir: covers_dir.join("trash"),
            podcasts_dir: covers_dir.join("podcasts"),
            version: AtomicU64::new(1),
            scanning: AtomicBool::new(false),
            queue: Mutex::new(VecDeque::new()),
            cover_colors: Mutex::new(HashMap::new()),
            hooks,
            active: AtomicI64::new(ProfileId::FIRST.0),
            pin_tries: Mutex::new(HashMap::new()),
            stats_cache: Mutex::new(Vec::new()),
            keep_missing: Mutex::new(std::collections::HashSet::new()),
        }
    }

    pub(crate) fn conn(&self) -> MutexGuard<'_, Connection> {
        self.conn.lock().unwrap_or_else(|p| p.into_inner())
    }

    pub fn covers_dir(&self) -> &Path {
        &self.covers_dir
    }

    /// Directory for podcast downloads (`<data_dir>/podcasts` in the app).
    pub fn with_podcasts_dir(mut self, dir: PathBuf) -> Self {
        self.podcasts_dir = dir;
        self
    }

    pub fn podcasts_dir(&self) -> &Path {
        &self.podcasts_dir
    }

    /// Podcast artwork cache under the cover cache directory.
    pub fn podcast_artwork_dir(&self) -> PathBuf {
        self.covers_dir.join("podcasts")
    }

    /// Keeps user-chosen images (playlist covers) in `dir`, a data folder,
    /// and moves the ones an older version saved in the cache folder.
    pub fn with_user_images_dir(mut self, dir: PathBuf) -> Self {
        self.user_images_dir = dir;
        if let Err(e) = self.move_playlist_covers_out_of_cache() {
            log::warn!("could not move playlist covers out of the cache: {e}");
        }
        if let Err(e) = self.move_downloaded_images_out_of_cache() {
            log::warn!("could not move downloaded covers out of the cache: {e}");
        }
        self
    }

    /// Album covers downloaded with "Find info". User data, not cache: they
    /// were fetched once on purpose and cannot be made again from the files.
    pub fn downloaded_album_covers_dir(&self) -> PathBuf {
        self.user_images_dir.join("albums")
    }

    /// Artist pictures from the artist profiles; kept so they are not
    /// downloaded again after a cache clean-up.
    pub fn artist_images_dir(&self) -> PathBuf {
        self.user_images_dir.join("artists")
    }

    /// Moves downloaded album covers (known from their undo record) and
    /// artist pictures that an older version kept in the cache folder.
    fn move_downloaded_images_out_of_cache(&self) -> Result<()> {
        if self.user_images_dir == self.covers_dir {
            return Ok(());
        }
        let conn = self.conn();
        let added: Vec<(i64, String)> = {
            let mut st = conn.prepare(
                "SELECT id, path FROM tag_history WHERE track_id IS NULL AND old_json = ?1",
            )?;
            st.query_map([ADDED_COVER_MARK], |r| Ok((r.get(0)?, r.get(1)?)))?
                .collect::<std::result::Result<_, _>>()?
        };
        let albums_dir = self.downloaded_album_covers_dir();
        for (row_id, old) in added {
            if let Some(new) = move_into(&self.covers_dir, &albums_dir, &old)? {
                conn.execute(
                    "UPDATE albums SET cover = ?1 WHERE cover = ?2",
                    [&new, &old],
                )?;
                conn.execute(
                    "UPDATE tag_history SET path = ?1 WHERE id = ?2",
                    rusqlite::params![new, row_id],
                )?;
            }
        }
        let artists: Vec<(String, String)> = {
            let mut st =
                conn.prepare("SELECT name_key, image FROM artists_meta WHERE image IS NOT NULL")?;
            st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
                .collect::<std::result::Result<_, _>>()?
        };
        let artists_dir = self.artist_images_dir();
        for (key, old) in artists {
            if let Some(new) = move_into(&self.covers_dir, &artists_dir, &old)? {
                conn.execute(
                    "UPDATE artists_meta SET image = ?1 WHERE name_key = ?2",
                    [&new, &key],
                )?;
            }
        }
        Ok(())
    }

    /// Root of the images the user keeps (playlist covers, downloaded album
    /// covers, artist pictures).
    pub fn user_images_dir(&self) -> &Path {
        &self.user_images_dir
    }

    fn playlist_covers_dir(&self) -> PathBuf {
        self.user_images_dir.join("playlists")
    }

    fn legacy_playlist_covers_dir(&self) -> PathBuf {
        self.covers_dir.join("playlists")
    }

    fn move_playlist_covers_out_of_cache(&self) -> Result<()> {
        let legacy = self.legacy_playlist_covers_dir();
        let target = self.playlist_covers_dir();
        if legacy == target {
            return Ok(());
        }
        let covers = db::playlist_cover_paths(&self.conn())?;
        for (profile, id, cover) in covers {
            let old = PathBuf::from(&cover);
            if !old.starts_with(&legacy) {
                continue;
            }
            let new_path = match old.file_name() {
                Some(name) if old.is_file() => {
                    std::fs::create_dir_all(&target)?;
                    let new_path = target.join(name);
                    if std::fs::rename(&old, &new_path).is_err() {
                        std::fs::copy(&old, &new_path)?;
                        let _ = std::fs::remove_file(&old);
                    }
                    Some(scan::display_path(&new_path))
                }
                // The cache was already cleared: fall back to the collage.
                _ => None,
            };
            db::set_playlist_cover(&self.conn(), profile, id, new_path.as_deref())?;
        }
        Ok(())
    }

    /// Albums whose cover file is gone (cache cleared, data folder moved to
    /// another computer): their cover is cleared and their tracks are marked
    /// changed, so the next scan writes the cover again. Returns the folders
    /// to scan.
    pub fn repair_missing_covers(&self) -> Result<Vec<FolderInfo>> {
        let conn = self.conn();
        let missing: Vec<i64> = {
            let mut st = conn.prepare("SELECT id, cover FROM albums WHERE cover IS NOT NULL")?;
            st.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))?
                .filter_map(std::result::Result::ok)
                .filter(|(_, cover)| !Path::new(cover).is_file())
                .map(|(id, _)| id)
                .collect()
        };
        if missing.is_empty() {
            return Ok(Vec::new());
        }
        let mut folder_ids = std::collections::BTreeSet::new();
        {
            let tx = conn.unchecked_transaction()?;
            for id in &missing {
                tx.execute("UPDATE albums SET cover = NULL WHERE id = ?1", [id])?;
                // mtime -1 never matches a file, so the scan parses these again.
                tx.execute("UPDATE tracks SET mtime = -1 WHERE album_id = ?1", [id])?;
                let mut st =
                    tx.prepare("SELECT DISTINCT folder_id FROM tracks WHERE album_id = ?1")?;
                for f in st.query_map([id], |r| r.get::<_, i64>(0))? {
                    folder_ids.insert(f?);
                }
            }
            tx.commit()?;
        }
        log::info!(
            "{} album covers are missing; rescanning to restore them",
            missing.len()
        );
        drop(conn);
        Ok(self
            .folders()?
            .into_iter()
            .filter(|f| folder_ids.contains(&f.id))
            .collect())
    }

    /// The next scan of each of `folder_ids` keeps tracks whose files are
    /// not found instead of removing them.
    pub fn keep_missing_on_next_scan(&self, folder_ids: impl IntoIterator<Item = i64>) {
        self.keep_missing
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .extend(folder_ids);
    }

    pub(crate) fn take_keep_missing(&self, folder_id: i64) -> bool {
        self.keep_missing
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .remove(&folder_id)
    }

    pub fn version(&self) -> u64 {
        self.version.load(Ordering::SeqCst)
    }

    pub fn is_scanning(&self) -> bool {
        self.scanning.load(Ordering::SeqCst)
    }

    /// Bumps the version and notifies the host.
    pub fn bump(&self) -> u64 {
        let v = self.version.fetch_add(1, Ordering::SeqCst) + 1;
        (self.hooks.on_changed)(v);
        v
    }

    pub(crate) fn progress(&self, p: ScanProgress) {
        (self.hooks.on_progress)(p);
    }

    pub fn folders(&self) -> Result<Vec<FolderInfo>> {
        db::folders(&self.conn())
    }

    /// Registers a folder (idempotent) and returns its id. Does not scan.
    pub fn add_folder(&self, path: &str) -> Result<i64> {
        let p = Path::new(path);
        if !p.is_dir() {
            return Err(LibraryError::Other(format!("not a folder: {path}")));
        }
        let canonical = std::fs::canonicalize(p)?;
        let canonical = scan::display_path(&canonical);
        let id = db::add_folder(&self.conn(), &canonical)?;
        self.bump();
        Ok(id)
    }

    pub fn remove_folder(&self, id: i64) -> Result<()> {
        self.queue
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .retain(|(fid, _)| *fid != id);
        let covers = {
            let mut conn = self.conn();
            db::remove_folder(&mut conn, id)?
        };
        scan::remove_cover_files(&covers);
        self.bump();
        Ok(())
    }

    pub fn stats(&self) -> Result<LibraryStats> {
        let (tracks, albums) = db::counts(&self.conn())?;
        Ok(LibraryStats {
            tracks,
            albums,
            version: self.version(),
            scanning: self.is_scanning(),
        })
    }

    pub fn tracks_page(
        &self,
        offset: u64,
        limit: u64,
        sort: impl Into<SortSpec>,
    ) -> Result<Vec<TrackRow>> {
        db::tracks_page(
            &self.conn(),
            self.active_profile(),
            offset,
            limit.min(1000),
            sort,
        )
    }

    pub fn search_tracks_page(
        &self,
        offset: u64,
        limit: u64,
        sort: impl Into<SortSpec>,
        query: &str,
    ) -> Result<Page<TrackRow>> {
        db::search_tracks_page(
            &self.conn(),
            self.active_profile(),
            offset,
            limit.min(1000),
            sort,
            query,
        )
    }

    pub fn track_meta(&self, path: &str) -> Result<Option<TrackMeta>> {
        let key = scan::display_path(Path::new(path));
        db::track_meta_by_path(&self.conn(), &key)
    }

    /// Absolute cover path of the album containing the track at `path`.
    pub fn track_cover(&self, path: &str) -> Result<Option<String>> {
        let key = scan::display_path(Path::new(path));
        db::track_cover_by_path(&self.conn(), &key)
    }

    pub fn albums_page(&self, offset: u64, limit: u64) -> Result<Vec<AlbumRow>> {
        db::albums_page(&self.conn(), offset, limit.min(1000))
    }

    pub fn search_albums_page(
        &self,
        offset: u64,
        limit: u64,
        query: &str,
    ) -> Result<Page<AlbumRow>> {
        db::search_albums_page(&self.conn(), offset, limit.min(1000), query)
    }

    pub fn search_suggestions(&self, query: &str, limit: usize) -> Result<Vec<String>> {
        db::search_suggestions(&self.conn(), query, limit.min(20))
    }

    pub fn album_info(&self, album_id: i64) -> Result<Option<AlbumRow>> {
        db::album_info(&self.conn(), album_id)
    }

    pub fn cached_cover_color(&self, cover: &str) -> Result<Option<[u8; 3]>> {
        {
            let cache = self.cover_colors.lock().unwrap_or_else(|p| p.into_inner());
            if let Some(&color) = cache.get(cover) {
                return Ok(color);
            }
        }
        let path = Path::new(cover);
        let inside = std::fs::canonicalize(path).is_ok_and(|p| {
            [
                self.covers_dir(),
                self.user_images_dir(),
                &self.playlist_covers_dir(),
            ]
            .iter()
            .any(|dir| std::fs::canonicalize(dir).is_ok_and(|d| p.starts_with(d)))
        });
        if !inside {
            return Ok(None);
        }
        let color = cover_color::cover_color(path).ok();
        let mut cache = self.cover_colors.lock().unwrap_or_else(|p| p.into_inner());
        if cache.len() >= 512 {
            cache.clear();
        }
        cache.insert(cover.to_string(), color);
        Ok(color)
    }

    pub fn album(&self, album_id: i64) -> Result<AlbumDetail> {
        db::album_detail(&self.conn(), self.active_profile(), album_id)
    }

    /// Tracks of an album in play order, ready for the queue.
    pub fn album_tracks(&self, album_id: i64) -> Result<Vec<Track>> {
        db::album_tracks(&self.conn(), album_id)
    }

    /// The whole library in `sort` order, ready for the queue.
    pub fn all_tracks(&self, sort: impl Into<SortSpec>) -> Result<Vec<Track>> {
        db::all_tracks(&self.conn(), sort)
    }

    pub fn all_tracks_lyrics_meta(&self) -> Result<Vec<db::TrackLyricsMeta>> {
        db::all_tracks_lyrics_meta(&self.conn())
    }

    /// Tracks matching `query` in `sort` order, ready for the queue.
    pub fn matching_tracks(&self, sort: impl Into<SortSpec>, query: &str) -> Result<Vec<Track>> {
        db::matching_tracks(&self.conn(), sort, query)
    }

    pub fn playlists(&self) -> Result<Vec<PlaylistInfo>> {
        db::playlists(&self.conn(), self.active_profile())
    }

    pub fn create_playlist(&self, name: &str, track_ids: &[i64]) -> Result<PlaylistInfo> {
        db::create_playlist(
            &mut self.conn(),
            self.active_profile(),
            name,
            track_ids,
            unix_now(),
        )
    }

    pub fn rename_playlist(&self, id: i64, name: &str) -> Result<()> {
        db::rename_playlist(&self.conn(), self.active_profile(), id, name)
    }

    pub fn delete_playlist(&self, id: i64) -> Result<()> {
        let old = db::delete_playlist(&self.conn(), self.active_profile(), id)?;
        self.remove_playlist_cover_if_cached(old);
        Ok(())
    }

    pub fn set_playlist_cover_file(&self, id: i64, image_path: &Path) -> Result<()> {
        let buf = encode_cover_jpeg(image_path)?;

        let dir = self.playlist_covers_dir();
        std::fs::create_dir_all(&dir)?;
        let hash = scan::fnv1a(&buf);
        let dest = dir.join(format!("{id}_{hash:016x}.jpg"));
        scan::write_atomic(&dest, &buf)?;
        let dest_str = scan::display_path(&dest);

        match db::set_playlist_cover(&self.conn(), self.active_profile(), id, Some(&dest_str)) {
            Ok(old) => {
                if old.as_deref() != Some(dest_str.as_str()) {
                    self.remove_playlist_cover_if_cached(old);
                }
                Ok(())
            }
            Err(e) => {
                let _ = std::fs::remove_file(&dest);
                Err(e)
            }
        }
    }

    pub fn set_playlist_cover_preset(&self, id: i64, preset: &str) -> Result<()> {
        if !preset.starts_with("preset:") || preset.len() > 64 {
            return Err(LibraryError::Other("invalid cover preset".into()));
        }
        let old = db::set_playlist_cover(&self.conn(), self.active_profile(), id, Some(preset))?;
        self.remove_playlist_cover_if_cached(old);
        Ok(())
    }

    pub fn clear_playlist_cover(&self, id: i64) -> Result<()> {
        let old = db::set_playlist_cover(&self.conn(), self.active_profile(), id, None)?;
        self.remove_playlist_cover_if_cached(old);
        Ok(())
    }

    pub(crate) fn remove_playlist_cover_if_cached(&self, old: Option<String>) {
        let Some(old) = old else { return };
        if old.starts_with("preset:") {
            return;
        }
        let path = Path::new(&old);
        if path.starts_with(self.playlist_covers_dir())
            || path.starts_with(self.legacy_playlist_covers_dir())
        {
            let _ = std::fs::remove_file(path);
        }
    }

    pub fn playlist_tracks(&self, id: i64, offset: u64, limit: u64) -> Result<Vec<TrackRow>> {
        db::playlist_tracks(
            &self.conn(),
            self.active_profile(),
            id,
            offset,
            limit.min(1000),
        )
    }

    /// Playlist contents in order, ready for the queue.
    pub fn playlist_queue_tracks(&self, id: i64) -> Result<Vec<Track>> {
        db::playlist_queue_tracks(&self.conn(), self.active_profile(), id)
    }

    /// Appends tracks; ids that are not in the library are skipped.
    /// Returns the number of entries added.
    pub fn playlist_add_tracks(&self, id: i64, track_ids: &[i64]) -> Result<usize> {
        db::playlist_add_tracks(&mut self.conn(), self.active_profile(), id, track_ids)
    }

    pub fn playlist_add_album(&self, id: i64, album_id: i64) -> Result<usize> {
        db::playlist_add_album(&mut self.conn(), self.active_profile(), id, album_id)
    }

    /// Removes the entries at the given indexes.
    pub fn playlist_remove(&self, id: i64, indexes: &[usize]) -> Result<()> {
        db::playlist_remove(&mut self.conn(), self.active_profile(), id, indexes)
    }

    pub fn playlists_with_track(&self, track_id: i64) -> Result<Vec<i64>> {
        db::playlists_with_track(&self.conn(), self.active_profile(), track_id)
    }

    pub fn playlist_remove_track(&self, id: i64, track_id: i64) -> Result<()> {
        db::playlist_remove_track(&mut self.conn(), self.active_profile(), id, track_id)
    }

    pub fn playlist_move(&self, id: i64, from: usize, to: usize) -> Result<()> {
        db::playlist_move(&mut self.conn(), self.active_profile(), id, from, to)
    }

    pub fn favorites(&self) -> Result<Vec<FavoriteRef>> {
        db::favorites(&self.conn(), self.active_profile())
    }

    pub fn set_favorites(&self, track_ids: &[i64], on: bool) -> Result<usize> {
        db::set_favorites(
            &mut self.conn(),
            self.active_profile(),
            track_ids,
            on,
            unix_now(),
        )
    }

    pub fn toggle_favorite(&self, track_id: i64) -> Result<bool> {
        db::toggle_favorite(&self.conn(), self.active_profile(), track_id, unix_now())
    }

    pub fn toggle_favorite_by_path(&self, path: &str) -> Result<bool> {
        let p = Path::new(path);
        let canonical = std::fs::canonicalize(p).unwrap_or_else(|_| p.to_path_buf());
        let key = scan::display_path(&canonical);
        let conn = self.conn();
        let keys = if key == path {
            vec![key]
        } else {
            vec![key, path.to_owned()]
        };
        let found = db::track_ids_by_paths(&conn, &keys)?;
        let Some(track_id) = found.into_iter().flatten().next() else {
            return Err(LibraryError::Other("track is not in the library".into()));
        };
        db::toggle_favorite(&conn, self.active_profile(), track_id, unix_now())
    }

    pub fn favorites_page(&self, offset: u64, limit: u64) -> Result<Page<TrackRow>> {
        db::favorites_page(&self.conn(), self.active_profile(), offset, limit.min(500))
    }

    pub fn favorites_queue_tracks(&self) -> Result<Vec<Track>> {
        db::favorites_queue_tracks(&self.conn(), self.active_profile())
    }

    /// Creates a playlist from file paths (e.g. the queue). Files that are
    /// not in the library are skipped and counted.
    pub fn playlist_from_paths(&self, name: &str, paths: &[String]) -> Result<SavedPlaylist> {
        // Library paths are canonical (folders are canonicalized when added),
        // so canonicalize here too: on Windows a path can differ only by
        // 8.3 short names (e.g. `RUNNER~1`) or case and would not match.
        let keys: Vec<String> = paths
            .iter()
            .map(|p| {
                let p = Path::new(p);
                let canonical = std::fs::canonicalize(p).unwrap_or_else(|_| p.to_path_buf());
                scan::display_path(&canonical)
            })
            .collect();
        let mut conn = self.conn();
        let found = db::track_ids_by_paths(&conn, &keys)?;
        let ids: Vec<i64> = found.iter().flatten().copied().collect();
        let playlist =
            db::create_playlist(&mut conn, self.active_profile(), name, &ids, unix_now())?;
        Ok(SavedPlaylist {
            playlist,
            skipped: found.len() - ids.len(),
        })
    }

    /// The playlist as extended M3U text.
    pub fn export_m3u(&self, id: i64) -> Result<String> {
        let rows =
            db::playlist_tracks(&self.conn(), self.active_profile(), id, 0, u32::MAX as u64)?;
        Ok(m3u::render(&rows))
    }

    /// All favorite tracks of the active profile as extended M3U text.
    pub fn export_favorites_m3u(&self) -> Result<String> {
        let rows =
            db::favorites_page(&self.conn(), self.active_profile(), 0, u32::MAX as u64)?.items;
        Ok(m3u::render(&rows))
    }

    /// Exports every playlist of the active profile (plus `Favorites.m3u` if
    /// non-empty) into `dest_dir` as standard `.m3u` files. Returns the number
    /// of written `.m3u` files.
    pub fn export_all_playlists_m3u(&self, dest_dir: &Path) -> Result<u32> {
        std::fs::create_dir_all(dest_dir)?;
        let mut written = 0u32;
        let fav_rows =
            db::favorites_page(&self.conn(), self.active_profile(), 0, u32::MAX as u64)?.items;
        if !fav_rows.is_empty() {
            let content = m3u::render(&fav_rows);
            std::fs::write(dest_dir.join("Favorites.m3u"), content)?;
            written += 1;
        }
        let playlists = self.playlists()?;
        let mut used_names = std::collections::HashSet::new();
        used_names.insert("favorites".to_owned());
        for pl in playlists {
            let rows = db::playlist_tracks(
                &self.conn(),
                self.active_profile(),
                pl.id,
                0,
                u32::MAX as u64,
            )?;
            if rows.is_empty() {
                continue;
            }
            let base: String = pl
                .name
                .trim()
                .chars()
                .map(|c| match c {
                    '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' => '_',
                    c if c.is_control() => '_',
                    c => c,
                })
                .collect();
            let base = if base.trim_matches(['.', ' ']).is_empty() {
                format!("playlist_{}", pl.id)
            } else {
                base.trim_matches(['.', ' ']).chars().take(100).collect()
            };
            let mut candidate = base.clone();
            let mut n = 2u32;
            while !used_names.insert(candidate.to_lowercase()) {
                candidate = format!("{base} ({n})");
                n += 1;
            }
            let content = m3u::render(&rows);
            std::fs::write(dest_dir.join(format!("{candidate}.m3u")), content)?;
            written += 1;
        }
        Ok(written)
    }

    /// Creates a playlist from M3U text, matching entries to this library
    /// (see [`m3u`]). Relative paths are resolved against `base`.
    pub fn import_m3u(
        &self,
        name: &str,
        text: &str,
        base: Option<&Path>,
    ) -> Result<ImportedPlaylist> {
        let mut entries = m3u::parse(text);
        if let Some(base) = base {
            for e in &mut entries {
                let p = Path::new(&e.path);
                if p.is_relative() && !e.path.contains(['\\', ':']) {
                    e.path = scan::display_path(&base.join(p));
                }
            }
        }
        let mut conn = self.conn();
        let library = db::match_candidates(&conn)?;
        let found = m3u::resolve(&entries, &library);
        let ids: Vec<i64> = found.iter().flatten().copied().collect();
        let playlist =
            db::create_playlist(&mut conn, self.active_profile(), name, &ids, unix_now())?;
        Ok(ImportedPlaylist {
            playlist,
            matched: ids.len(),
            missing: found.len() - ids.len(),
        })
    }

    /// Records one completed or interrupted playback session.
    pub fn record_listen_event(&self, event: NewListenEvent) -> Result<()> {
        db::record_listen_event(&self.conn(), self.active_profile(), &event)
    }

    /// Aggregated listening statistics for the `[from, to)` Unix-second range.
    ///
    /// The big ranges cost up to a second on a large history, and the page is
    /// reopened or switched between ranges far more often than the history
    /// changes, so the last few answers are kept. An answer is reused only
    /// while nothing it depends on has changed: the profile, the library
    /// version (covers and albums come from the library), the number and
    /// newest id of the profile's listens, and the hour (the streaks count
    /// up to today).
    pub fn listening_stats(&self, from: Option<i64>, to: Option<i64>) -> Result<ListeningStats> {
        let profile = self.active_profile();
        let conn = self.conn();
        let (listens, newest): (i64, i64) = conn.query_row(
            "SELECT COUNT(*), COALESCE(MAX(id), 0) FROM listen_events WHERE profile_id = ?1",
            [profile.0],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        let hour = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_secs() / 3600);
        let key = StatsKey {
            profile: profile.0,
            from,
            to,
            version: self.version.load(Ordering::SeqCst),
            listens,
            newest,
            hour,
        };
        if let Some(hit) = self
            .stats_cache
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .iter()
            .find(|e| e.key == key)
        {
            return Ok(hit.value.clone());
        }
        let value = db::listening_stats(&conn, profile, from, to, 15)?;
        drop(conn);
        let mut cache = self.stats_cache.lock().unwrap_or_else(|p| p.into_inner());
        // Answers of an older state are of no use any more.
        cache.retain(|e| {
            e.key.profile == key.profile
                && e.key.version == key.version
                && e.key.listens == key.listens
                && e.key.newest == key.newest
                && e.key.hour == key.hour
        });
        if cache.len() >= STATS_CACHE_SIZE {
            cache.remove(0);
        }
        cache.push(StatsCacheEntry {
            key,
            value: value.clone(),
        });
        Ok(value)
    }

    /// Removes all recorded listening history entries and returns rows deleted.
    pub fn clear_listen_history(&self) -> Result<u64> {
        db::clear_listen_history(&self.conn(), self.active_profile())
    }

    pub fn search_artists_page(
        &self,
        offset: u64,
        limit: u64,
        query: &str,
    ) -> Result<Page<ArtistRow>> {
        db::search_artists_page(&self.conn(), self.active_profile(), offset, limit, query)
    }

    pub fn artist_profile(&self, name: &str) -> Result<ArtistProfile> {
        db::artist_profile(&self.conn(), self.active_profile(), name)
    }

    pub fn artist_tracks(&self, name: &str) -> Result<Vec<Track>> {
        db::artist_queue_tracks(&self.conn(), name)
    }

    pub fn genres(&self) -> Result<Vec<GenreRow>> {
        db::genres(&self.conn())
    }

    pub fn genre_detail(&self, name: &str) -> Result<GenreDetail> {
        db::genre_detail(&self.conn(), name)
    }

    pub fn genre_tracks_page(&self, name: &str, offset: u64, limit: u64) -> Result<Page<TrackRow>> {
        db::genre_tracks_page(&self.conn(), self.active_profile(), name, offset, limit)
    }

    pub fn genre_tracks(&self, name: &str) -> Result<Vec<Track>> {
        db::genre_queue_tracks(&self.conn(), name)
    }

    pub fn artist_meta(&self, name: &str) -> Result<Option<ArtistMeta>> {
        db::artist_meta(&self.conn(), name)
    }

    pub fn all_artist_names(&self) -> Result<Vec<String>> {
        db::all_artist_names(&self.conn())
    }

    /// Autoplay: up to `n` library songs that fit `seeds` (paths, most
    /// recent last), none of `exclude`.
    pub fn autoplay_picks(
        &self,
        seeds: &[String],
        exclude: &std::collections::HashSet<String>,
        n: usize,
    ) -> Result<Vec<autoplay::AutoTrack>> {
        self.autoplay_picks_with_artists(seeds, &[], exclude, n)
    }

    /// Autoplay with additional `artist_hints` (most recent last) for queued
    /// external/stream tracks that do not exist in the local `tracks` table.
    pub fn autoplay_picks_with_artists(
        &self,
        seeds: &[String],
        artist_hints: &[String],
        exclude: &std::collections::HashSet<String>,
        n: usize,
    ) -> Result<Vec<autoplay::AutoTrack>> {
        let seed = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(1, |d| d.as_nanos() as u64);
        autoplay::pick_with_artists(
            &self.conn(),
            self.active_profile(),
            seeds,
            artist_hints,
            exclude,
            n,
            unix_now(),
            seed,
        )
    }

    pub fn save_artist_meta(
        &self,
        name: &str,
        image: Option<&str>,
        bio: Option<&str>,
    ) -> Result<ArtistMeta> {
        let meta = db::save_artist_meta(&self.conn(), name, image, bio, unix_now())?;
        self.bump();
        Ok(meta)
    }

    pub fn save_artist_online_albums(&self, name: &str, albums_json: &str) -> Result<()> {
        db::save_artist_online_albums(&self.conn(), name, albums_json, unix_now())?;
        self.bump();
        Ok(())
    }

    /// Library file paths (and their folder ids) for the given track ids, in
    /// the same order. Unknown ids are skipped.
    pub fn track_files(&self, ids: &[i64]) -> Result<Vec<(i64, String, i64)>> {
        db::track_files_by_ids(&self.conn(), ids)
    }

    /// Re-reads the tags of the given files into the database (after a tag
    /// edit) and notifies the host. `files` are `(path, folder id)` pairs.
    pub fn rescan_files(&self, files: &[(String, i64)]) -> Result<usize> {
        scan::rescan_files(self, files)
    }

    pub fn track_by_id(&self, track_id: i64) -> Result<Option<TrackRow>> {
        db::track_by_id(&self.conn(), self.active_profile(), track_id)
    }

    pub fn track_row_by_path(&self, path: &str) -> Result<Option<TrackRow>> {
        let key = scan::display_path(Path::new(path));
        db::track_row_by_path(&self.conn(), self.active_profile(), &key)
    }

    pub fn track_id_by_path(&self, path: &str) -> Result<Option<i64>> {
        db::track_id_by_path(&self.conn(), path)
    }

    /// The album a track currently belongs to.
    pub fn track_album(&self, track_id: i64) -> Result<Option<AlbumRow>> {
        db::track_album(&self.conn(), track_id)
    }

    /// Visible tracks missing a genre, year or track number, or in an album
    /// without a cover file on disk. Used by the optional catalog enrichment.
    pub fn tracks_missing_metadata(&self) -> Result<Vec<i64>> {
        let conn = self.conn();
        let mut st = conn.prepare(
            "SELECT t.id FROM tracks t LEFT JOIN albums a ON a.id = t.album_id
             WHERE COALESCE(t.hidden, 0) = 0
               AND (TRIM(COALESCE(t.genre, '')) = ''
                    OR t.year IS NULL OR t.year <= 0
                    OR t.track_no IS NULL OR t.track_no = 0
                    OR a.id IS NULL OR a.cover IS NULL OR a.cover = '')",
        )?;
        let mut ids: Vec<i64> = st
            .query_map([], |r| r.get(0))?
            .collect::<std::result::Result<_, _>>()?;
        // Albums whose stored cover path no longer has a file on disk.
        let missing: Vec<i64> = {
            let mut st = conn.prepare("SELECT id, cover FROM albums")?;
            let rows: Vec<(i64, Option<String>)> = st
                .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
                .collect::<std::result::Result<_, _>>()?;
            rows.into_iter()
                .filter_map(|(id, cover)| {
                    let has_file = cover
                        .as_deref()
                        .is_some_and(|c| std::path::Path::new(c).is_file());
                    (!has_file).then_some(id)
                })
                .collect()
        };
        if !missing.is_empty() {
            let mut by_album = conn
                .prepare("SELECT id FROM tracks WHERE album_id = ?1 AND COALESCE(hidden, 0) = 0")?;
            for album_id in missing {
                let extra: Vec<i64> = by_album
                    .query_map([album_id], |r| r.get(0))?
                    .collect::<std::result::Result<_, _>>()?;
                ids.extend(extra);
            }
        }
        ids.sort_unstable();
        ids.dedup();
        Ok(ids)
    }

    /// Sets an album's cover file (path inside the covers cache) and
    /// notifies the host.
    pub fn set_album_cover(&self, album_id: i64, cover: &str) -> Result<()> {
        db::set_album_cover(&self.conn(), album_id, cover)?;
        self.bump();
        Ok(())
    }

    /// Encodes a user-chosen image as a 600x600 JPEG in `downloaded_album_covers_dir`
    /// with a `custom_` prefix so scans never overwrite it.
    pub fn set_album_cover_file(&self, album_id: i64, image_path: &Path) -> Result<AlbumRow> {
        self.album_info(album_id)?
            .ok_or_else(|| LibraryError::NotFound(format!("album {album_id}")))?;
        let bytes = encode_cover_jpeg(image_path)?;
        let dir = self.downloaded_album_covers_dir();
        std::fs::create_dir_all(&dir)?;
        let hash = scan::fnv1a(&bytes);
        let dest = dir.join(format!("custom_{album_id}_{hash:016x}.jpg"));
        scan::write_atomic(&dest, &bytes)?;
        let dest_str = scan::display_path(&dest);
        let prev = match db::set_album_cover(&self.conn(), album_id, &dest_str) {
            Ok(p) => p,
            Err(e) => {
                let _ = std::fs::remove_file(&dest);
                return Err(e);
            }
        };
        if let Some(old) = prev
            && old != dest_str
            && db::is_custom_album_cover_path(&old)
            && Path::new(&old).starts_with(&dir)
        {
            let _ = std::fs::remove_file(&old);
        }
        self.bump();
        self.album_info(album_id)?
            .ok_or_else(|| LibraryError::NotFound(format!("album {album_id}")))
    }

    /// Encodes a user-chosen artist portrait as a 600x600 JPEG in
    /// `user_images/artists` with a `custom_` prefix so automatic metadata
    /// refreshes can detect and warn before replacing it.
    pub fn set_artist_image_file(&self, artist_name: &str, image_path: &Path) -> Result<String> {
        let trimmed = artist_name.trim();
        if trimmed.is_empty() {
            return Err(LibraryError::NotFound("artist name is empty".into()));
        }
        let bytes = encode_cover_jpeg(image_path)?;
        let dir = self.user_images_dir().join("artists");
        std::fs::create_dir_all(&dir)?;
        let hash = scan::fnv1a(&bytes);
        let name_hash = scan::fnv1a(trimmed.to_lowercase().as_bytes());
        let dest = dir.join(format!("custom_{name_hash:016x}_{hash:016x}.jpg"));
        scan::write_atomic(&dest, &bytes)?;
        let dest_str = scan::display_path(&dest);

        let existing = db::artist_meta(&self.conn(), trimmed)?;
        let prev_image = existing.as_ref().and_then(|m| m.image.clone());
        let bio = existing.as_ref().and_then(|m| m.bio.as_deref());
        db::save_artist_meta(&self.conn(), trimmed, Some(&dest_str), bio, unix_now())?;

        if let Some(old) = prev_image
            && old != dest_str
            && db::is_custom_album_cover_path(&old)
            && Path::new(&old).starts_with(&dir)
        {
            let _ = std::fs::remove_file(&old);
        }
        self.bump();
        Ok(dest_str)
    }

    /// Clears a user-set artist portrait (removing any `custom_` file) while
    /// keeping the saved biography intact.
    pub fn clear_artist_image(&self, artist_name: &str) -> Result<()> {
        let trimmed = artist_name.trim();
        if trimmed.is_empty() {
            return Ok(());
        }
        let dir = self.user_images_dir().join("artists");
        let existing = db::artist_meta(&self.conn(), trimmed)?;
        if let Some(meta) = existing {
            if let Some(old) = meta.image
                && db::is_custom_album_cover_path(&old)
                && Path::new(&old).starts_with(&dir)
            {
                let _ = std::fs::remove_file(&old);
            }
            db::clear_artist_image(&self.conn(), trimmed)?;
            self.bump();
        }
        Ok(())
    }

    /// Clears an album's cover, deletes any custom or cached cover file, and
    /// immediately re-extracts embedded or folder art from the album's tracks.
    pub fn clear_album_cover(&self, album_id: i64) -> Result<AlbumRow> {
        let album = self
            .album_info(album_id)?
            .ok_or_else(|| LibraryError::NotFound(format!("album {album_id}")))?;
        let prev = db::clear_album_cover(&self.conn(), album_id)?;
        if let Some(old) = prev {
            let old_path = Path::new(&old);
            if old_path.starts_with(self.downloaded_album_covers_dir())
                || old_path.starts_with(self.covers_dir())
            {
                let _ = std::fs::remove_file(old_path);
            }
        }
        for ext in ["jpg", "png", "gif", "bmp", "webp"] {
            let name = scan::cover_file_name(
                &album.album_artist,
                &album.title,
                album.year.map(i64::from),
                ext,
            );
            let _ = std::fs::remove_file(self.covers_dir().join(name));
        }
        let files: Vec<(String, i64)> = {
            let conn = self.conn();
            let mut st = conn.prepare(
                "SELECT path, folder_id FROM tracks WHERE album_id = ?1 ORDER BY disc_no, track_no, id",
            )?;
            let rows = st.query_map([album_id], |r| Ok((r.get(0)?, r.get(1)?)))?;
            rows.collect::<std::result::Result<Vec<_>, _>>()?
        };
        if !files.is_empty() {
            let _ = scan::rescan_files(self, &files);
        }
        self.bump();
        self.album_info(album_id)?
            .ok_or_else(|| LibraryError::NotFound(format!("album {album_id}")))
    }

    /// Removes `cover` from every album that uses it (undo of an added cover).
    pub fn clear_album_cover_path(&self, cover: &str) -> Result<()> {
        let n = self
            .conn()
            .execute("UPDATE albums SET cover = NULL WHERE cover = ?1", [cover])?;
        if n > 0 {
            self.bump();
        }
        Ok(())
    }

    /// Next id for a group of tag changes that can be undone together.
    pub fn next_tag_batch_id(&self) -> Result<i64> {
        db::next_tag_batch_id(&self.conn())
    }

    /// Stores the tags a track had before a metadata write (JSON).
    pub fn save_tag_history(
        &self,
        batch_id: i64,
        track_id: Option<i64>,
        path: &str,
        old_json: &str,
    ) -> Result<i64> {
        db::insert_tag_history(&self.conn(), batch_id, track_id, path, unix_now(), old_json)
    }

    pub fn delete_tag_history_row(&self, id: i64) -> Result<()> {
        db::delete_tag_history_row(&self.conn(), id)
    }

    /// Home overview feed: recent albums & tracks, favorites, recently added,
    /// and local rule-based dynamic mixes.
    pub fn home_feed(&self) -> Result<HomeFeed> {
        db::home_feed(&self.conn(), self.active_profile(), unix_now())
    }

    pub fn home_mix_detail(&self, mix_id: &str) -> Result<Option<HomeMixDetail>> {
        db::home_mix_detail(&self.conn(), self.active_profile(), mix_id, unix_now())
    }

    pub fn home_mix_queue_tracks(&self, mix_id: &str) -> Result<Vec<Track>> {
        db::home_mix_queue_tracks(&self.conn(), self.active_profile(), mix_id, unix_now())
    }

    pub fn save_mix_as_playlist(&self, mix_id: &str, name: &str) -> Result<PlaylistInfo> {
        db::save_mix_as_playlist(
            &mut self.conn(),
            self.active_profile(),
            mix_id,
            name,
            unix_now(),
        )
    }

    pub fn tag_history_batch(&self, batch_id: i64) -> Result<Vec<db::TagHistoryRow>> {
        db::tag_history_batch(&self.conn(), batch_id)
    }

    /// Queues the given folders for scanning and starts the worker thread if
    /// none is running. Folders already queued are not queued twice.
    pub fn start_scan(self: &Arc<Self>, folders: Vec<FolderInfo>) {
        {
            let mut q = self.queue.lock().unwrap_or_else(|p| p.into_inner());
            for f in folders {
                if !q.iter().any(|(id, _)| *id == f.id) {
                    q.push_back((f.id, PathBuf::from(f.path)));
                }
            }
        }
        if self
            .scanning
            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .is_err()
        {
            return; // the running worker will pick the queued folders up
        }
        let lib = Arc::clone(self);
        let spawned = std::thread::Builder::new()
            .name("library-scan".into())
            .spawn(move || lib.scan_worker());
        if let Err(e) = spawned {
            log::error!("failed to start scan thread: {e}");
            self.scanning.store(false, Ordering::SeqCst);
        }
    }

    fn scan_worker(self: Arc<Self>) {
        loop {
            let next = {
                let mut q = self.queue.lock().unwrap_or_else(|p| p.into_inner());
                let next = q.pop_front();
                if next.is_none() {
                    // Clear the flag while holding the queue lock so that a
                    // concurrent start_scan cannot be lost.
                    self.scanning.store(false, Ordering::SeqCst);
                }
                next
            };
            let Some((id, path)) = next else { break };
            match scan::scan_folder(&self, id, &path) {
                Ok(stats) => log::info!("scanned {}: {stats:?}", path.display()),
                Err(e) => {
                    log::warn!("scan of {} failed: {e}", path.display());
                    self.progress(ScanProgress {
                        folder: path.to_string_lossy().into_owned(),
                        scanned: 0,
                        done: true,
                    });
                }
            }
        }
        self.bump();
    }

    // -----------------------------------------------------------------
    // Audio quality scoring, duplicates & playlist import
    // -----------------------------------------------------------------

    /// Probes audio properties via `lofty` for tracks that do not yet have a
    /// quality score stored (e.g. scanned before schema v18). Processes up to
    /// `batch_limit` tracks per call and returns how many tracks were updated.
    pub fn analyze_quality(&self, batch_limit: u32) -> Result<u32> {
        let missing = db::tracks_missing_quality(&self.conn(), batch_limit)?;
        if missing.is_empty() {
            return Ok(0);
        }
        let probed: Vec<(i64, quality::AudioQualityInfo)> = missing
            .into_iter()
            .map(|(id, path)| (id, quality::probe_file(Path::new(&path))))
            .collect();
        let mut conn = self.conn();
        let tx = conn.transaction()?;
        for (id, info) in &probed {
            db::update_track_quality(&tx, *id, info)?;
        }
        tx.commit()?;
        self.bump();
        Ok(u32::try_from(probed.len()).unwrap_or(u32::MAX))
    }

    /// Runs pure-Rust PCM verification (Symphonia + FFT + LSB bit depth + DR +
    /// clipping) for a single track, returning cached telemetry unless `force` is
    /// true or the file's mtime changed.
    pub fn verify_track_pcm(
        &self,
        track_id: i64,
        force: bool,
    ) -> Result<pcm_verify::PcmVerification> {
        if !force && let Some(cached) = db::cached_track_pcm_verification(&self.conn(), track_id)? {
            return Ok(cached);
        }
        let Some((id, path, codec, bit_depth, mtime)) =
            db::track_for_pcm_verification(&self.conn(), track_id)?
        else {
            return Err(LibraryError::Other("track not found".into()));
        };
        let is_ll = codec
            .as_deref()
            .map(quality::is_lossless_codec)
            .unwrap_or_else(|| {
                Path::new(&path)
                    .extension()
                    .and_then(|e| e.to_str())
                    .is_some_and(quality::is_lossless_codec)
            });
        let verified = pcm_verify::verify_audio_file(Path::new(&path), is_ll, bit_depth)
            .map_err(LibraryError::Other)?;
        db::update_track_pcm_verification(&self.conn(), id, mtime, &verified)?;
        self.bump();
        Ok(verified)
    }

    /// Verifies up to `batch_limit` unverified lossless tracks via PCM analysis
    /// and persists results in SQLite. Returns how many tracks were processed.
    pub fn verify_lossless_batch(&self, batch_limit: u32) -> Result<u32> {
        let pending = db::lossless_tracks_needing_pcm_verification(&self.conn(), batch_limit)?;
        if pending.is_empty() {
            return Ok(0);
        }
        let mut results: Vec<(i64, i64, pcm_verify::PcmVerification)> =
            Vec::with_capacity(pending.len());
        for (id, path, codec, bit_depth, mtime) in pending {
            let is_ll = codec
                .as_deref()
                .map(quality::is_lossless_codec)
                .unwrap_or(true);
            match pcm_verify::verify_audio_file(Path::new(&path), is_ll, bit_depth) {
                Ok(v) => results.push((id, mtime, v)),
                Err(_) => {
                    // Mark unreadable/short tracks inconclusive so batch doesn't loop forever.
                    results.push((
                        id,
                        mtime,
                        pcm_verify::PcmVerification {
                            verdict: pcm_verify::VERDICT_INCONCLUSIVE.to_owned(),
                            cutoff_hz: 0,
                            sample_rate_hz: 0,
                            declared_bit_depth: bit_depth,
                            effective_bit_depth: None,
                            padded_bit_depth: false,
                            dynamic_range_db: 0.0,
                            clipping_pct: 0.0,
                            spectrum_bins: Vec::new(),
                        },
                    ));
                }
            }
        }
        let mut conn = self.conn();
        let tx = conn.transaction()?;
        for (id, mtime, v) in &results {
            db::update_track_pcm_verification(&tx, *id, *mtime, v)?;
        }
        tx.commit()?;
        self.bump();
        Ok(u32::try_from(results.len()).unwrap_or(u32::MAX))
    }

    pub fn quality_summary(&self) -> Result<QualitySummary> {
        db::quality_summary(&self.conn())
    }

    pub fn find_duplicates(&self) -> Result<Vec<DuplicateGroup>> {
        let candidates = db::duplicate_candidates(&self.conn())?;
        Ok(quality::group_duplicates(candidates))
    }

    pub fn set_track_hidden(&self, track_id: i64, hidden: bool) -> Result<()> {
        db::set_track_hidden(&self.conn(), track_id, hidden)?;
        self.bump();
        Ok(())
    }

    /// Safely hides all non-recommended (lower-quality) copies in duplicate
    /// groups without touching any files on disk. Returns how many tracks were
    /// newly hidden.
    pub fn hide_lower_quality_duplicates(&self) -> Result<u32> {
        let groups = self.find_duplicates()?;
        let to_hide: Vec<i64> = groups
            .into_iter()
            .flat_map(|g| g.tracks.into_iter().skip(1))
            .filter(|t| !t.hidden)
            .map(|t| t.id)
            .collect();
        if to_hide.is_empty() {
            return Ok(0);
        }
        let mut conn = self.conn();
        let tx = conn.transaction()?;
        for id in &to_hide {
            db::set_track_hidden(&tx, *id, true)?;
        }
        tx.commit()?;
        self.bump();
        Ok(u32::try_from(to_hide.len()).unwrap_or(u32::MAX))
    }

    /// Deletes a duplicate track from the database and removes its audio file
    /// from disk. Must only be called after explicit user confirmation.
    /// Moves a duplicate track into the recoverable Trash bin instead of
    /// permanently deleting it.
    pub fn delete_duplicate_track(&self, track_id: i64) -> Result<bool> {
        Ok(self.trash_track(track_id)?.is_some())
    }

    /// Moves a track's audio file into the recoverable Trash folder and removes
    /// it from the active library index.
    pub fn trash_track(&self, track_id: i64) -> Result<Option<TrashedTrackRow>> {
        let meta = {
            let conn = self.conn();
            db::track_meta_for_trash(&conn, track_id)?
        };
        let Some(meta) = meta else {
            return Ok(None);
        };

        let now_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis())
            .unwrap_or(0);
        let now_secs = (now_ms / 1000) as i64;

        let src = Path::new(&meta.path);
        let file_name = src
            .file_name()
            .and_then(|n| n.to_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("track.audio");
        std::fs::create_dir_all(&self.trash_dir)?;
        let trashed_file = self
            .trash_dir
            .join(format!("{track_id}_{now_ms}_{file_name}"));

        if src.exists() {
            move_file_safe(src, &trashed_file)?;
        }

        let trashed_path_str = trashed_file.to_string_lossy().into_owned();
        let row = {
            let conn = self.conn();
            let _ = db::delete_track_by_id(&conn, track_id)?;
            db::insert_trashed_track(
                &conn,
                meta.folder_id,
                &meta.path,
                &trashed_path_str,
                &meta.title,
                &meta.artist,
                &meta.album,
                meta.size,
                now_secs,
            )?
        };
        self.bump();
        Ok(Some(row))
    }

    pub fn list_trashed_tracks(&self) -> Result<Vec<TrashedTrackRow>> {
        db::list_trashed_tracks(&self.conn())
    }

    /// Restores a trashed track back to its original path and re-indexes it.
    pub fn restore_trashed_track(&self, trash_id: i64) -> Result<bool> {
        let entry = {
            let conn = self.conn();
            db::get_trashed_track(&conn, trash_id)?
        };
        let Some(entry) = entry else {
            return Ok(false);
        };

        let src = Path::new(&entry.trashed_path);
        let dst = Path::new(&entry.original_path);
        if dst.exists() {
            return Err(LibraryError::Io(std::io::Error::new(
                std::io::ErrorKind::AlreadyExists,
                format!("A file already exists at {}", entry.original_path),
            )));
        }
        if src.exists() {
            move_file_safe(src, dst)?;
        }

        {
            let conn = self.conn();
            db::delete_trashed_track_row(&conn, trash_id)?;
        }
        if dst.exists() {
            let _ = self.rescan_files(&[(entry.original_path, entry.folder_id)]);
        } else {
            self.bump();
        }
        Ok(true)
    }

    /// Permanently deletes a single trashed track from disk and removes its
    /// Trash record.
    pub fn delete_trashed_track_permanently(&self, trash_id: i64) -> Result<bool> {
        let entry = {
            let conn = self.conn();
            db::get_trashed_track(&conn, trash_id)?
        };
        let Some(entry) = entry else {
            return Ok(false);
        };
        let p = Path::new(&entry.trashed_path);
        if p.exists() {
            std::fs::remove_file(p)?;
        }
        {
            let conn = self.conn();
            db::delete_trashed_track_row(&conn, trash_id)?;
        }
        Ok(true)
    }

    /// Permanently deletes all trashed tracks from disk and clears the Trash.
    pub fn empty_trash(&self) -> Result<u64> {
        let entries = self.list_trashed_tracks()?;
        let mut count = 0u64;
        for entry in entries {
            let p = Path::new(&entry.trashed_path);
            if p.exists() {
                std::fs::remove_file(p)?;
            }
            {
                let conn = self.conn();
                db::delete_trashed_track_row(&conn, entry.id)?;
            }
            count += 1;
        }
        Ok(count)
    }

    /// Permanently removes trashed tracks whose `trashed_at` is older than
    /// `max_age_days` days. Returns `0` when `max_age_days == 0`.
    pub fn purge_expired_trash(&self, max_age_days: u32) -> Result<u64> {
        if max_age_days == 0 {
            return Ok(0);
        }
        let now_secs = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        let cutoff = now_secs.saturating_sub(i64::from(max_age_days) * 86_400);
        let entries = self.list_trashed_tracks()?;
        let mut removed = 0u64;
        for entry in entries {
            if entry.trashed_at <= cutoff {
                let p = Path::new(&entry.trashed_path);
                if p.exists() {
                    let _ = std::fs::remove_file(p);
                }
                let conn = self.conn();
                db::delete_trashed_track_row(&conn, entry.id)?;
                removed += 1;
            }
        }
        Ok(removed)
    }

    pub fn list_hidden_tracks(&self) -> Result<Vec<TrackRow>> {
        db::list_hidden_tracks(&self.conn())
    }

    pub fn browse_folder(&self, folder_path: Option<&str>) -> Result<FolderBrowsePage> {
        db::browse_folder(&self.conn(), folder_path)
    }

    pub fn preview_playlist_import(
        &self,
        filename: &str,
        text: &str,
        base_dir: Option<&Path>,
    ) -> Result<PlaylistImportPreview> {
        let candidates = db::import_candidates(&self.conn())?;
        Ok(playlist_import::preview_import(
            filename,
            text,
            base_dir,
            &candidates,
        ))
    }

    pub fn commit_playlist_import(&self, name: &str, track_ids: &[i64]) -> Result<PlaylistInfo> {
        let mut conn = self.conn();
        let info = db::create_playlist(
            &mut conn,
            self.active_profile(),
            name,
            track_ids,
            unix_now(),
        )?;
        drop(conn);
        self.bump();
        Ok(info)
    }

    pub fn commit_playlist_import_with_pending(
        &self,
        name: &str,
        track_ids: &[i64],
        pending: &[PendingTrackInput],
    ) -> Result<PlaylistInfo> {
        let profile = self.active_profile();
        let mut conn = self.conn();
        let info = db::create_playlist(&mut conn, profile, name, track_ids, unix_now())?;
        if !pending.is_empty() {
            db::add_pending_tracks(&conn, profile.0, Some(info.id), pending)?;
        }
        drop(conn);
        self.bump();
        Ok(info)
    }

    /// Imports matched local tracks into Favorites and stores unmatched entries
    /// as pending Favorites so they can be streamed/downloaded on tap.
    /// Returns `(matched_added, pending_added)`.
    pub fn commit_favorites_import_with_pending(
        &self,
        track_ids: &[i64],
        pending: &[PendingTrackInput],
    ) -> Result<(usize, usize)> {
        let profile = self.active_profile();
        let conn = self.conn();
        let now = unix_now();
        let mut matched_added = 0usize;
        if !track_ids.is_empty() {
            let tx = conn.unchecked_transaction()?;
            {
                let mut st = tx.prepare(
                    "INSERT OR IGNORE INTO favorites(profile_id, track_id, added_at)
                     VALUES (?1, ?2, ?3)",
                )?;
                for &tid in track_ids {
                    if st.execute(rusqlite::params![profile.0, tid, now])? > 0 {
                        matched_added += 1;
                    }
                }
            }
            tx.commit()?;
        }
        let pending_added = if pending.is_empty() {
            0
        } else {
            db::add_pending_tracks(&conn, profile.0, None, pending)?
        };
        drop(conn);
        self.bump();
        Ok((matched_added, pending_added))
    }

    pub fn list_pending_tracks(&self, playlist_id: Option<i64>) -> Result<Vec<PendingTrackRow>> {
        db::list_pending_tracks(&self.conn(), self.active_profile().0, playlist_id)
    }

    pub fn remove_pending_track(&self, pending_id: i64) -> Result<bool> {
        let removed = db::remove_pending_track(&self.conn(), self.active_profile().0, pending_id)?;
        if removed {
            self.bump();
        }
        Ok(removed)
    }

    pub fn resolve_pending_track(&self, pending_id: i64, track_id: i64) -> Result<bool> {
        let resolved =
            db::resolve_pending_track(&self.conn(), self.active_profile().0, pending_id, track_id)?;
        if resolved {
            self.bump();
        }
        Ok(resolved)
    }

    pub fn auto_resolve_pending_tracks(&self) -> Result<usize> {
        let resolved = db::auto_resolve_pending_tracks(&self.conn(), self.active_profile().0)?;
        if resolved > 0 {
            self.bump();
        }
        Ok(resolved)
    }

    /// Lightweight track index used by LAN Listen Together guests to match the
    /// host's current track against the local library before requesting audio.
    pub fn import_candidates_for_sync(&self) -> Result<Vec<playlist_import::ImportCandidate>> {
        db::import_candidates(&self.conn())
    }
}

/// Writes `library-before-profiles.sqlite3` next to the database when it is
/// about to be migrated to schema v14 (the migration rebuilds tables).
fn backup_before_profiles(conn: &Connection, db_path: &Path) -> Result<()> {
    let version: i64 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    let has_tables: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table')",
        [],
        |r| r.get(0),
    )?;
    if version >= 14 || !has_tables {
        return Ok(());
    }
    let backup = db_path.with_file_name(BEFORE_PROFILES_BACKUP);
    if backup.exists() {
        return Ok(());
    }
    // VACUUM INTO writes a consistent copy (WAL included) and refuses to
    // overwrite; build it under a temporary name so a crash never leaves a
    // half-written file that would pass the exists() check.
    let tmp = backup.with_extension("tmp");
    let _ = std::fs::remove_file(&tmp);
    conn.execute("VACUUM INTO ?1", [tmp.to_string_lossy().as_ref()])?;
    std::fs::rename(&tmp, &backup)?;
    Ok(())
}

fn encode_cover_jpeg(image_path: &Path) -> Result<Vec<u8>> {
    const MAX_COVER_FILE_BYTES: u64 = 15 * 1024 * 1024;
    if std::fs::metadata(image_path)?.len() > MAX_COVER_FILE_BYTES {
        return Err(LibraryError::Other(
            "cover image exceeds the 15 MB size limit".into(),
        ));
    }
    let img = image::ImageReader::open(image_path)?
        .with_guessed_format()?
        .decode()
        .map_err(|e| LibraryError::Other(format!("invalid image: {e}")))?;
    let side = img.width().min(img.height()).clamp(1, 1000);
    let rgb = img
        .resize_to_fill(side, side, image::imageops::FilterType::Lanczos3)
        .into_rgb8();
    let mut buf = Vec::new();
    rgb.write_to(
        &mut std::io::Cursor::new(&mut buf),
        image::ImageFormat::Jpeg,
    )
    .map_err(|e| LibraryError::Other(format!("failed to encode cover: {e}")))?;
    Ok(buf)
}

fn unix_now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

#[cfg(test)]
mod large_library;

#[cfg(test)]
mod profile_tests;

#[cfg(test)]
mod tests;

/// Marks a tag-history row that records a cover "Find info" added (its undo
/// removes the file).
pub const ADDED_COVER_MARK: &str = r#"{"addedCover":true}"#;

/// Moves `old` into `to` when it is a file inside the cache folder `cache`.
/// Returns the new path, or `None` when there was nothing to move (already
/// moved, elsewhere, or the cache was cleared).
fn move_into(cache: &Path, to: &Path, old: &str) -> Result<Option<String>> {
    let old_path = Path::new(old);
    if !old_path.starts_with(cache) || old_path.starts_with(to) || !old_path.is_file() {
        return Ok(None);
    }
    let Some(name) = old_path.file_name() else {
        return Ok(None);
    };
    std::fs::create_dir_all(to)?;
    let new_path = to.join(name);
    if std::fs::rename(old_path, &new_path).is_err() {
        std::fs::copy(old_path, &new_path)?;
        let _ = std::fs::remove_file(old_path);
    }
    Ok(Some(scan::display_path(&new_path)))
}

fn move_file_safe(src: &Path, dst: &Path) -> std::io::Result<()> {
    if let Some(parent) = dst.parent() {
        std::fs::create_dir_all(parent)?;
    }
    if std::fs::rename(src, dst).is_err() {
        std::fs::copy(src, dst)?;
        std::fs::remove_file(src)?;
    }
    Ok(())
}

#[cfg(test)]
mod trash_tests {
    use super::*;

    #[test]
    fn trash_restore_and_empty_roundtrip() {
        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("library.sqlite3");
        let covers = dir.path().join("covers");
        let music_dir = dir.path().join("music");
        std::fs::create_dir_all(&music_dir).unwrap();

        let track_file = music_dir.join("Artist - Demo Song.wav");
        let spec = hound::WavSpec {
            channels: 2,
            sample_rate: 44100,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        };
        {
            let mut writer = hound::WavWriter::create(&track_file, spec).unwrap();
            for _ in 0..441 {
                writer.write_sample(0i16).unwrap();
                writer.write_sample(0i16).unwrap();
            }
            writer.finalize().unwrap();
        }

        let lib = Library::open(&db_path, &covers, Hooks::none()).unwrap();
        let folder_id = lib.add_folder(music_dir.to_str().unwrap()).unwrap();
        let track_path_str = scan::display_path(&track_file);
        lib.rescan_files(&[(track_path_str.clone(), folder_id)])
            .unwrap();
        let track_id = lib
            .track_id_by_path(&track_path_str)
            .unwrap()
            .expect("scanned track");

        // 1. Move to Trash
        let trashed = lib.trash_track(track_id).unwrap().expect("trashed row");
        assert!(!track_file.exists());
        assert!(Path::new(&trashed.trashed_path).exists());
        assert!(lib.track_id_by_path(&track_path_str).unwrap().is_none());
        assert_eq!(lib.list_trashed_tracks().unwrap().len(), 1);

        // 2. Restore from Trash
        assert!(lib.restore_trashed_track(trashed.id).unwrap());
        assert!(track_file.exists());
        assert!(!Path::new(&trashed.trashed_path).exists());
        assert!(lib.list_trashed_tracks().unwrap().is_empty());
        let restored_id = lib
            .track_id_by_path(&track_path_str)
            .unwrap()
            .expect("re-indexed restored track");

        // 3. Trash again and empty permanently
        let trashed2 = lib.trash_track(restored_id).unwrap().expect("trashed2");
        assert!(Path::new(&trashed2.trashed_path).exists());
        assert_eq!(lib.empty_trash().unwrap(), 1);
        assert!(!Path::new(&trashed2.trashed_path).exists());
        assert!(lib.list_trashed_tracks().unwrap().is_empty());
    }

    #[test]
    fn purge_expired_trash_only_removes_old_entries() {
        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("library.sqlite3");
        let covers = dir.path().join("covers");
        let lib = Library::open(&db_path, &covers, Hooks::none()).unwrap();
        let trash_dir = dir.path().join("trash");
        std::fs::create_dir_all(&trash_dir).unwrap();

        let old_file = trash_dir.join("old.wav");
        let new_file = trash_dir.join("new.wav");
        std::fs::write(&old_file, b"old").unwrap();
        std::fs::write(&new_file, b"new").unwrap();

        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_secs() as i64;
        {
            let conn = lib.conn();
            db::insert_trashed_track(
                &conn,
                1,
                "/music/old.wav",
                old_file.to_str().unwrap(),
                "Old",
                "A",
                "B",
                3,
                now - 40 * 86_400,
            )
            .unwrap();
            db::insert_trashed_track(
                &conn,
                1,
                "/music/new.wav",
                new_file.to_str().unwrap(),
                "New",
                "A",
                "B",
                3,
                now - 2 * 86_400,
            )
            .unwrap();
        }

        // 0 = disabled
        assert_eq!(lib.purge_expired_trash(0).unwrap(), 0);
        assert_eq!(lib.list_trashed_tracks().unwrap().len(), 2);

        // 30 days removes only the 40-day-old track
        assert_eq!(lib.purge_expired_trash(30).unwrap(), 1);
        assert!(!old_file.exists());
        assert!(new_file.exists());
        let remaining = lib.list_trashed_tracks().unwrap();
        assert_eq!(remaining.len(), 1);
        assert_eq!(remaining[0].title, "New");
    }

    #[test]
    fn export_all_playlists_m3u_writes_favorites_and_playlists() {
        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("library.sqlite3");
        let covers = dir.path().join("covers");
        let lib = Library::open(&db_path, &covers, Hooks::none()).unwrap();
        let music_dir = dir.path().join("music");
        std::fs::create_dir_all(&music_dir).unwrap();
        let fid = lib.add_folder(music_dir.to_str().unwrap()).unwrap();
        let track_id = {
            let conn = lib.conn();
            conn.execute(
                "INSERT INTO tracks (folder_id, path, title, artist, mtime, size, added_at)
                 VALUES (?1, '/music/song.flac', 'Song', 'Artist', 1, 100, 1)",
                rusqlite::params![fid],
            )
            .unwrap();
            conn.last_insert_rowid()
        };
        lib.set_favorites(&[track_id], true).unwrap();
        lib.create_playlist("Road Trip", &[track_id]).unwrap();

        let export_dir = dir.path().join("m3u_export");
        let count = lib.export_all_playlists_m3u(&export_dir).unwrap();
        assert_eq!(count, 2);
        assert!(export_dir.join("Favorites.m3u").exists());
        assert!(export_dir.join("Road Trip.m3u").exists());
        let fav_text = std::fs::read_to_string(export_dir.join("Favorites.m3u")).unwrap();
        assert!(fav_text.contains("/music/song.flac"));
    }
}
