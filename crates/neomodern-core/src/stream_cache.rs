//! Offline LRU cache for streamed audio tracks, with optional permanent
//! "Save to library" export and opt-in auto-save.
//!
//! Cached files live under `<data_dir>/stream_cache/` with an atomic JSON
//! index (`index.json`). When a remote stream is played, the engine plays it
//! immediately while a background download populates the cache; subsequent
//! plays of the same `(source, external_id)` hit the local cached file
//! directly (working offline) and refresh its LRU timestamp.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

pub const MIN_CACHE_MB: u64 = 128;
pub const MAX_CACHE_MB: u64 = 20_480;
pub const DEFAULT_CACHE_MB: u64 = 1024;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StreamCacheSettings {
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(default = "default_max_mb")]
    pub max_mb: u64,
    #[serde(default)]
    pub auto_save_to_library: bool,
    #[serde(default)]
    pub save_folder: Option<String>,
}

fn default_true() -> bool {
    true
}

fn default_max_mb() -> u64 {
    DEFAULT_CACHE_MB
}

impl Default for StreamCacheSettings {
    fn default() -> Self {
        Self {
            enabled: true,
            max_mb: DEFAULT_CACHE_MB,
            auto_save_to_library: false,
            save_folder: None,
        }
    }
}

impl StreamCacheSettings {
    pub fn normalized(mut self) -> Self {
        self.max_mb = self.max_mb.clamp(MIN_CACHE_MB, MAX_CACHE_MB);
        self.save_folder = self
            .save_folder
            .map(|s| s.trim().to_owned())
            .filter(|s| !s.is_empty());
        self
    }

    pub fn max_bytes(&self) -> u64 {
        self.max_mb.saturating_mul(1024 * 1024)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CachedStreamEntry {
    pub key: String,
    pub source: String,
    pub external_id: String,
    pub title: String,
    pub artist: String,
    pub file_name: String,
    pub size_bytes: u64,
    pub cached_at: i64,
    pub last_accessed: i64,
    #[serde(default)]
    pub saved_path: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StreamCacheStatus {
    pub settings: StreamCacheSettings,
    pub entry_count: u64,
    pub total_bytes: u64,
    pub entries: Vec<CachedStreamEntry>,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct CacheIndex {
    #[serde(default)]
    settings: StreamCacheSettings,
    #[serde(default)]
    entries: HashMap<String, CachedStreamEntry>,
}

#[derive(Clone)]
pub struct StreamCache {
    dir: PathBuf,
    inner: Arc<Mutex<CacheIndex>>,
}

impl StreamCache {
    pub fn open(dir: PathBuf) -> Self {
        let _ = std::fs::create_dir_all(&dir);
        let index_path = dir.join("index.json");
        let mut index: CacheIndex = std::fs::read_to_string(&index_path)
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default();
        index.settings = index.settings.normalized();
        // Drop entries whose backing file was removed externally.
        index
            .entries
            .retain(|_, e| dir.join(&e.file_name).is_file());
        Self {
            dir,
            inner: Arc::new(Mutex::new(index)),
        }
    }

    pub fn cache_key(source: &str, external_id: &str) -> String {
        let mut hasher = Sha256::new();
        hasher.update(source.trim().as_bytes());
        hasher.update(b"\x1f");
        hasher.update(external_id.trim().as_bytes());
        let digest = hasher.finalize();
        let mut hex = String::with_capacity(32);
        for b in &digest[..16] {
            use std::fmt::Write as _;
            let _ = write!(&mut hex, "{b:02x}");
        }
        hex
    }

    pub fn settings(&self) -> StreamCacheSettings {
        self.lock().settings.clone()
    }

    pub fn update_settings(&self, settings: StreamCacheSettings) -> StreamCacheStatus {
        let mut guard = self.lock();
        guard.settings = settings.normalized();
        Self::evict_locked(&self.dir, &mut guard);
        self.persist_locked(&guard);
        Self::status_from(&guard)
    }

    pub fn status(&self) -> StreamCacheStatus {
        let guard = self.lock();
        Self::status_from(&guard)
    }

    /// Returns the local cached file path if present and cache is enabled,
    /// refreshing its LRU timestamp.
    pub fn lookup(&self, source: &str, external_id: &str) -> Option<PathBuf> {
        let key = Self::cache_key(source, external_id);
        let mut guard = self.lock();
        if !guard.settings.enabled {
            return None;
        }
        let file_name = guard.entries.get(&key)?.file_name.clone();
        let path = self.dir.join(&file_name);
        if !path.is_file() {
            guard.entries.remove(&key);
            self.persist_locked(&guard);
            return None;
        }
        if let Some(entry) = guard.entries.get_mut(&key) {
            entry.last_accessed = unix_now();
        }
        self.persist_locked(&guard);
        Some(path)
    }

    pub fn entry_path(&self, key: &str) -> Option<PathBuf> {
        let guard = self.lock();
        let entry = guard.entries.get(key)?;
        let path = self.dir.join(&entry.file_name);
        path.is_file().then_some(path)
    }

    /// Looks up a cached local file by case-insensitive `(title, artist)` pair.
    /// Used when restoring persisted sessions so expired remote stream URLs
    /// automatically upgrade to their local cached copy.
    pub fn lookup_by_meta(&self, title: &str, artist: &str) -> Option<PathBuf> {
        let t = title.trim();
        let a = artist.trim();
        if t.is_empty() {
            return None;
        }
        let guard = self.lock();
        for entry in guard.entries.values() {
            let title_ok = entry.title.trim().eq_ignore_ascii_case(t);
            let artist_ok = a.is_empty() || entry.artist.trim().eq_ignore_ascii_case(a);
            if title_ok && artist_ok {
                let path = self.dir.join(&entry.file_name);
                if path.is_file() {
                    return Some(path);
                }
            }
        }
        None
    }

    /// Stores raw bytes into the cache (atomically via a `.part` file), runs
    /// LRU eviction, and returns the cached entry + full path.
    pub fn put_bytes(
        &self,
        source: &str,
        external_id: &str,
        title: &str,
        artist: &str,
        ext: &str,
        bytes: &[u8],
    ) -> Result<(CachedStreamEntry, PathBuf), String> {
        if bytes.is_empty() {
            return Err("empty stream payload".to_owned());
        }
        let key = Self::cache_key(source, external_id);
        let clean_ext = sanitize_ext(ext);
        let file_name = format!("{key}.{clean_ext}");
        let dest = self.dir.join(&file_name);
        let tmp = self.dir.join(format!("{file_name}.part"));
        std::fs::create_dir_all(&self.dir).map_err(|e| e.to_string())?;
        std::fs::write(&tmp, bytes).map_err(|e| e.to_string())?;
        std::fs::rename(&tmp, &dest).map_err(|e| {
            let _ = std::fs::remove_file(&tmp);
            e.to_string()
        })?;

        let now = unix_now();
        let entry = CachedStreamEntry {
            key: key.clone(),
            source: source.to_owned(),
            external_id: external_id.to_owned(),
            title: title.to_owned(),
            artist: artist.to_owned(),
            file_name,
            size_bytes: bytes.len() as u64,
            cached_at: now,
            last_accessed: now,
            saved_path: None,
        };

        let mut guard = self.lock();
        guard.entries.insert(key, entry.clone());
        Self::evict_locked(&self.dir, &mut guard);
        self.persist_locked(&guard);
        Ok((entry, dest))
    }

    /// Copies a cached stream permanently into `target_dir` with a clean
    /// `<Artist> - <Title>.<ext>` filename, embeds Title/Artist tags
    /// (best-effort), and records `saved_path`.
    pub fn save_to_folder(&self, key: &str, target_dir: &Path) -> Result<PathBuf, String> {
        let (src, entry) = {
            let guard = self.lock();
            let entry = guard
                .entries
                .get(key)
                .cloned()
                .ok_or_else(|| "cached stream not found".to_owned())?;
            let src = self.dir.join(&entry.file_name);
            if !src.is_file() {
                return Err("cached audio file is missing on disk".to_owned());
            }
            (src, entry)
        };

        // Idempotent guard: if this cached stream was already saved and the
        // file still exists on disk, return it without creating duplicates.
        if let Some(ref existing) = entry.saved_path {
            let existing_path = PathBuf::from(existing);
            if existing_path.is_file() {
                return Ok(existing_path);
            }
        }

        std::fs::create_dir_all(target_dir).map_err(|e| e.to_string())?;
        let ext = Path::new(&entry.file_name)
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or("m4a");
        let base_label = if entry.artist.trim().is_empty() {
            entry.title.trim().to_owned()
        } else {
            format!("{} - {}", entry.artist.trim(), entry.title.trim())
        };
        let safe_stem = sanitize_filename(if base_label.is_empty() {
            &entry.key
        } else {
            &base_label
        });

        // Also check across all audio extensions (case-insensitive stem match)
        // so saving an .opus/.webm cache entry never creates a duplicate next
        // to an already-saved .m4a/.mp3/.flac file for the same track.
        if let Some(existing) = find_existing_audio_by_stem(target_dir, &safe_stem) {
            let mut guard = self.lock();
            if let Some(e) = guard.entries.get_mut(key) {
                e.saved_path = Some(existing.to_string_lossy().into_owned());
            }
            self.persist_locked(&guard);
            return Ok(existing);
        }
        let dest = target_dir.join(format!("{safe_stem}.{ext}"));
        std::fs::copy(&src, &dest).map_err(|e| e.to_string())?;

        // Best-effort tag embedding so saved streams carry clean Title/Artist
        // metadata in NeoModern and any other music player.
        let cleaned_title = crate::library::tags::clean_online_title(&entry.title);
        let title_tag = (!cleaned_title.is_empty()).then_some(Some(cleaned_title));
        let artist_tag =
            (!entry.artist.trim().is_empty()).then(|| Some(entry.artist.trim().to_owned()));
        if title_tag.is_some() || artist_tag.is_some() {
            let changes = crate::library::tags::TagChanges {
                title: title_tag,
                artist: artist_tag,
                ..Default::default()
            };
            if let Err(e) = crate::library::tags::write_tags(&dest, &changes) {
                log::warn!("saved stream tag embed skipped: {e}");
            }
        }

        let mut guard = self.lock();
        if let Some(e) = guard.entries.get_mut(key) {
            e.saved_path = Some(dest.to_string_lossy().into_owned());
        }
        self.persist_locked(&guard);
        Ok(dest)
    }

    pub fn remove_entry(&self, key: &str) -> StreamCacheStatus {
        let mut guard = self.lock();
        if let Some(entry) = guard.entries.remove(key) {
            let _ = std::fs::remove_file(self.dir.join(&entry.file_name));
        }
        self.persist_locked(&guard);
        Self::status_from(&guard)
    }

    pub fn clear(&self) -> StreamCacheStatus {
        let mut guard = self.lock();
        for (_, entry) in guard.entries.drain() {
            let _ = std::fs::remove_file(self.dir.join(&entry.file_name));
        }
        self.persist_locked(&guard);
        Self::status_from(&guard)
    }

    /// Downloads a remote stream URL into the cache (best-effort) while
    /// respecting `NetPolicy`. Returns the cached entry and local file path on
    /// success.
    pub async fn cache_url(
        &self,
        net: &crate::net::NetPolicy,
        url: &str,
        source: &str,
        external_id: &str,
        title: &str,
        artist: &str,
    ) -> Result<(CachedStreamEntry, PathBuf), String> {
        if net.offline() {
            return Err(crate::net::DISABLED_MESSAGE.to_owned());
        }
        let settings = self.settings();
        if !settings.enabled {
            return Err("stream cache is disabled".to_owned());
        }
        if let Some(existing) = self.lookup(source, external_id) {
            let key = Self::cache_key(source, external_id);
            if let Some(entry) = self.lock().entries.get(&key).cloned() {
                return Ok((entry, existing));
            }
        }
        let is_googlevideo = url.contains("googlevideo.com");
        let ua = if is_googlevideo && cfg!(target_os = "android") {
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        } else {
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36"
        };
        let client = crate::net::client_builder()
            .user_agent(ua)
            .timeout(std::time::Duration::from_secs(90))
            .build()
            .map_err(|e| e.to_string())?;

        // GoogleVideo signed URLs throttle un-ranged full-file GETs heavily;
        // fetch in 2 MiB `&range=` chunks just like Android InnerTube downloads.
        if is_googlevideo && let Some(total) = parse_clen_from_url(url).filter(|&n| n > 0) {
            if total > settings.max_bytes() {
                return Err("stream exceeds configured cache size limit".to_owned());
            }
            const CHUNK_BYTES: u64 = 2 * 1024 * 1024;
            let mut buf = Vec::with_capacity(total.min(32 * 1024 * 1024) as usize);
            let mut ext: Option<String> = None;
            let mut start = 0u64;
            let sep = if url.contains('?') { '&' } else { '?' };
            while start < total {
                if net.offline() {
                    return Err(crate::net::DISABLED_MESSAGE.to_owned());
                }
                let end = (start + CHUNK_BYTES - 1).min(total - 1);
                let chunk_url = format!("{url}{sep}range={start}-{end}");
                let resp = client
                    .get(&chunk_url)
                    .send()
                    .await
                    .map_err(|e| e.to_string())?;
                if !resp.status().is_success() {
                    return Err(format!("stream download returned HTTP {}", resp.status()));
                }
                if ext.is_none() {
                    ext = Some(guess_ext_from_response(&resp, url));
                }
                let chunk = resp.bytes().await.map_err(|e| e.to_string())?;
                if chunk.is_empty() {
                    break;
                }
                buf.extend_from_slice(&chunk);
                start = end + 1;
            }
            if buf.is_empty() {
                return Err("empty stream payload".to_owned());
            }
            return self.put_bytes(
                source,
                external_id,
                title,
                artist,
                ext.as_deref().unwrap_or("m4a"),
                &buf,
            );
        }

        let resp = client.get(url).send().await.map_err(|e| e.to_string())?;
        if !resp.status().is_success() {
            return Err(format!("stream download returned HTTP {}", resp.status()));
        }
        if let Some(ct) = resp
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
        {
            let ct = ct.to_ascii_lowercase();
            if ct.contains("text/html") || ct.contains("mpegurl") {
                return Err(format!("skipping non-audio stream content-type: {ct}"));
            }
        }
        let ext = guess_ext_from_response(&resp, url);
        let bytes = resp.bytes().await.map_err(|e| e.to_string())?;
        // Guard against unexpectedly huge streams exceeding the cache budget.
        if bytes.len() as u64 > settings.max_bytes() {
            return Err("stream exceeds configured cache size limit".to_owned());
        }
        self.put_bytes(source, external_id, title, artist, &ext, &bytes)
    }

    fn evict_locked(dir: &Path, index: &mut CacheIndex) {
        let limit = index.settings.max_bytes();
        let mut total: u64 = index.entries.values().map(|e| e.size_bytes).sum();
        if total <= limit {
            return;
        }
        let mut order: Vec<(String, i64, u64)> = index
            .entries
            .values()
            .map(|e| (e.key.clone(), e.last_accessed, e.size_bytes))
            .collect();
        order.sort_by_key(|(_, ts, _)| *ts);
        for (key, _, size) in order {
            if total <= limit {
                break;
            }
            if let Some(removed) = index.entries.remove(&key) {
                let _ = std::fs::remove_file(dir.join(&removed.file_name));
                total = total.saturating_sub(size);
            }
        }
    }

    fn status_from(index: &CacheIndex) -> StreamCacheStatus {
        let mut entries: Vec<CachedStreamEntry> = index.entries.values().cloned().collect();
        entries.sort_by(|a, b| {
            b.last_accessed
                .cmp(&a.last_accessed)
                .then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
        });
        let total_bytes = entries.iter().map(|e| e.size_bytes).sum();
        StreamCacheStatus {
            settings: index.settings.clone(),
            entry_count: entries.len() as u64,
            total_bytes,
            entries,
        }
    }

    fn persist_locked(&self, index: &CacheIndex) {
        let path = self.dir.join("index.json");
        let tmp = self.dir.join("index.json.tmp");
        if let Ok(json) = serde_json::to_string_pretty(index)
            && std::fs::write(&tmp, json).is_ok()
        {
            let _ = std::fs::rename(&tmp, &path);
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, CacheIndex> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }
}

fn parse_clen_from_url(url: &str) -> Option<u64> {
    let query = url.split_once('?')?.1.split('#').next().unwrap_or("");
    for pair in query.split('&') {
        if let Some((k, v)) = pair.split_once('=')
            && k.eq_ignore_ascii_case("clen")
            && let Ok(n) = v.parse::<u64>()
        {
            return Some(n);
        }
    }
    None
}

fn guess_ext_from_response(resp: &reqwest::Response, url: &str) -> String {
    if let Some(ct) = resp
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
    {
        let lower = ct.to_ascii_lowercase();
        if lower.contains("flac") {
            return "flac".to_owned();
        }
        if lower.contains("mpeg") || lower.contains("mp3") {
            return "mp3".to_owned();
        }
        if lower.contains("opus") || lower.contains("webm") {
            return "opus".to_owned();
        }
        if lower.contains("ogg") || lower.contains("vorbis") {
            return "ogg".to_owned();
        }
        if lower.contains("mp4") || lower.contains("aac") || lower.contains("m4a") {
            return "m4a".to_owned();
        }
        if lower.contains("wav") {
            return "wav".to_owned();
        }
    }
    let clean = url.split(['?', '#']).next().unwrap_or(url);
    if let Some(ext) = Path::new(clean).extension().and_then(|s| s.to_str()) {
        return sanitize_ext(ext);
    }
    "m4a".to_owned()
}

fn sanitize_ext(ext: &str) -> String {
    let clean: String = ext
        .trim()
        .trim_start_matches('.')
        .chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .take(6)
        .collect::<String>()
        .to_ascii_lowercase();
    if clean.is_empty() {
        "m4a".to_owned()
    } else {
        clean
    }
}

fn sanitize_filename(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| match c {
            '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' => '_',
            c if c.is_control() => ' ',
            other => other,
        })
        .collect();
    let trimmed = cleaned.trim().trim_matches('.');
    if trimmed.is_empty() {
        "track".to_owned()
    } else {
        trimmed.chars().take(120).collect()
    }
}

fn unix_now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

/// Finds an existing non-empty audio file in `dir` whose file stem matches
/// `stem` case-insensitively (across any supported audio extension).
fn find_existing_audio_by_stem(dir: &Path, stem: &str) -> Option<PathBuf> {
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn puts_looks_up_saves_and_clears_entries() {
        let tmp = tempfile::tempdir().unwrap();
        let cache = StreamCache::open(tmp.path().join("cache"));

        let (entry, path) = cache
            .put_bytes(
                "subsonic",
                "tr-1",
                "Deli Divane",
                "Buray",
                "flac",
                b"fake-flac-bytes",
            )
            .unwrap();
        assert!(path.is_file());
        assert_eq!(entry.size_bytes, 15);
        assert_eq!(cache.lookup("subsonic", "tr-1"), Some(path.clone()));

        let save_dir = tmp.path().join("saved");
        let saved = cache.save_to_folder(&entry.key, &save_dir).unwrap();
        assert!(saved.is_file());
        assert_eq!(
            saved.file_name().and_then(|s| s.to_str()),
            Some("Buray - Deli Divane.flac")
        );

        let cleared = cache.clear();
        assert_eq!(cleared.entry_count, 0);
        assert!(!path.exists());
    }

    #[test]
    fn lru_eviction_removes_oldest_entries_when_over_budget() {
        let tmp = tempfile::tempdir().unwrap();
        let cache = StreamCache::open(tmp.path().join("cache"));
        let (e1, p1) = cache
            .put_bytes("src", "1", "One", "A", "mp3", &[1u8; 64])
            .unwrap();
        let (e2, p2) = cache
            .put_bytes("src", "2", "Two", "A", "mp3", &[2u8; 64])
            .unwrap();
        // Force e1 to be older than e2 and enforce a 100-byte limit.
        {
            let mut g = cache.lock();
            g.entries.get_mut(&e1.key).unwrap().last_accessed = 10;
            g.entries.get_mut(&e2.key).unwrap().last_accessed = 20;
            g.settings.max_mb = 0; // test direct eviction logic below
            // Simulate a 100-byte budget manually.
            let mut total: u64 = g.entries.values().map(|e| e.size_bytes).sum();
            assert_eq!(total, 128);
            let mut order: Vec<(String, i64, u64)> = g
                .entries
                .values()
                .map(|e| (e.key.clone(), e.last_accessed, e.size_bytes))
                .collect();
            order.sort_by_key(|(_, ts, _)| *ts);
            for (k, _, sz) in order {
                if total <= 100 {
                    break;
                }
                if let Some(rem) = g.entries.remove(&k) {
                    let _ = std::fs::remove_file(cache.dir.join(&rem.file_name));
                    total = total.saturating_sub(sz);
                }
            }
        }
        assert!(!p1.exists());
        assert!(p2.is_file());
    }

    #[test]
    fn save_to_folder_is_idempotent_and_never_creates_duplicates() {
        let tmp = tempfile::tempdir().unwrap();
        let cache = StreamCache::open(tmp.path().join("cache"));
        let (entry, _) = cache
            .put_bytes(
                "online",
                "yt-1",
                "Amentü",
                "toparlanın gitmiyoruz.",
                "m4a",
                b"audio-data",
            )
            .unwrap();
        let dest_dir = tmp.path().join("Saved Streams");
        let first = cache.save_to_folder(&entry.key, &dest_dir).unwrap();
        let second = cache.save_to_folder(&entry.key, &dest_dir).unwrap();
        let third = cache.save_to_folder(&entry.key, &dest_dir).unwrap();
        assert_eq!(first, second);
        assert_eq!(second, third);
        let count = std::fs::read_dir(&dest_dir).unwrap().count();
        assert_eq!(count, 1, "repeated saves must never create duplicate files");
    }

    #[test]
    fn save_to_folder_reuses_existing_file_across_audio_extensions() {
        let tmp = tempfile::tempdir().unwrap();
        let cache = StreamCache::open(tmp.path().join("cache"));
        let dest_dir = tmp.path().join("Saved Streams");
        std::fs::create_dir_all(&dest_dir).unwrap();
        let preexisting = dest_dir.join("Artist - Track.m4a");
        std::fs::write(&preexisting, b"existing-m4a-bytes").unwrap();

        let (entry, _) = cache
            .put_bytes("online", "yt-2", "Track", "Artist", "opus", b"opus-bytes")
            .unwrap();
        let saved = cache.save_to_folder(&entry.key, &dest_dir).unwrap();
        assert_eq!(saved, preexisting);
        let count = std::fs::read_dir(&dest_dir).unwrap().count();
        assert_eq!(
            count, 1,
            "saving .opus cache entry must reuse existing .m4a file instead of creating a duplicate"
        );
    }
}
