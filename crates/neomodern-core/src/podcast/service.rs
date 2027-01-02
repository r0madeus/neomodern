//! Podcast network service: feed discovery/subscription, conditional refresh,
//! best-effort artwork caching and episode downloads.

use super::directory::{DirectoryClient, DirectoryShow};
use super::discover::{apple_podcast_id, discover_feed_urls, looks_like_html};
use super::extras::{
    Chapter, MAX_CHAPTERS_JSON_BYTES, MAX_TRANSCRIPT_BYTES, ParsedTranscript, parse_chapters_json,
    parse_transcript,
};
use super::feed::parse_feed;
use super::{
    MAX_ARTWORK_BYTES, MAX_EPISODE_BYTES, MAX_FEED_BYTES, PodcastError, USER_AGENT, body_error,
    require_net, validate_http_url,
};
use crate::library::podcast::PodcastFeedInput;
use crate::library::{Library, PodcastFeedRow};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::Semaphore;

/// Default interval between feed checks (30 minutes). Conditional GET keeps
/// unchanged feeds cheap; errors back off further.
pub const DEFAULT_REFRESH_SECS: i64 = 30 * 60;
const FETCH_TIMEOUT: Duration = Duration::from_secs(20);
const DOWNLOAD_CHUNK_TIMEOUT: Duration = Duration::from_secs(60);
const EXTRAS_TTL: Duration = Duration::from_secs(6 * 60 * 60);
const EXTRAS_CACHE_MAX: usize = 8;

#[derive(Clone)]
enum CachedExtra {
    Chapters(Vec<Chapter>),
    Transcript(ParsedTranscript),
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RefreshResult {
    pub feed_id: i64,
    pub not_modified: bool,
    pub added_episodes: u32,
    pub updated_episodes: u32,
    pub error: Option<String>,
}

/// Backoff after `error_count` consecutive failures (5 min doubling, 24 h cap).
pub fn backoff_secs(error_count: i64) -> i64 {
    let exp = error_count.clamp(1, 10) as u32;
    let secs = 300i64.saturating_mul(1i64 << (exp - 1));
    secs.min(24 * 60 * 60)
}

fn unix_now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

struct Fetched {
    final_url: String,
    content_type: Option<String>,
    etag: Option<String>,
    last_modified: Option<String>,
    not_modified: bool,
    body: Vec<u8>,
}

pub struct PodcastService {
    net: Arc<crate::net::NetPolicy>,
    http: reqwest::Client,
    directory: DirectoryClient,
    download_cancels: Mutex<HashMap<i64, Arc<AtomicBool>>>,
    extras_cache: Mutex<HashMap<String, (Instant, CachedExtra)>>,
}

impl PodcastService {
    pub fn new(net: Arc<crate::net::NetPolicy>) -> Result<Self, PodcastError> {
        Self::with_bases(
            net,
            "https://itunes.apple.com",
            "https://api.podcastindex.org",
        )
    }

    pub fn with_bases(
        net: Arc<crate::net::NetPolicy>,
        itunes_base: &str,
        index_base: &str,
    ) -> Result<Self, PodcastError> {
        let http = crate::net::client_builder()
            .user_agent(USER_AGENT)
            .connect_timeout(Duration::from_secs(5))
            .build()
            .map_err(PodcastError::from)?;
        let directory = DirectoryClient::with_bases(Arc::clone(&net), itunes_base, index_base)?;
        Ok(Self {
            net,
            http,
            directory,
            download_cancels: Mutex::new(HashMap::new()),
            extras_cache: Mutex::new(HashMap::new()),
        })
    }

    pub fn net(&self) -> &Arc<crate::net::NetPolicy> {
        &self.net
    }

    pub fn directory(&self) -> &DirectoryClient {
        &self.directory
    }

    pub async fn search(
        &self,
        term: &str,
        limit: usize,
    ) -> Result<Vec<DirectoryShow>, PodcastError> {
        self.directory.search(term, limit).await
    }

    pub async fn search_with_credentials(
        &self,
        term: &str,
        limit: usize,
        key: Option<&str>,
        secret: Option<&str>,
    ) -> Result<Vec<DirectoryShow>, PodcastError> {
        self.directory
            .search_with_credentials(term, limit, key, secret)
            .await
    }

    pub async fn lookup_apple_id(&self, id: &str) -> Result<Option<DirectoryShow>, PodcastError> {
        self.directory.lookup_apple_id(id).await
    }

    async fn fetch_url(
        &self,
        url: &str,
        accept: &str,
        limit: usize,
        etag: Option<&str>,
        last_modified: Option<&str>,
    ) -> Result<Fetched, PodcastError> {
        require_net(&self.net)?;
        let parsed = validate_http_url(url)?;
        let mut req = self
            .http
            .get(parsed)
            .header(reqwest::header::ACCEPT, accept);
        if let Some(tag) = etag.filter(|s| !s.trim().is_empty()) {
            req = req.header(reqwest::header::IF_NONE_MATCH, tag);
        }
        if let Some(since) = last_modified.filter(|s| !s.trim().is_empty()) {
            req = req.header(reqwest::header::IF_MODIFIED_SINCE, since);
        }
        let fut = async {
            let resp = req.send().await?;
            let status = resp.status();
            let final_url = validate_http_url(resp.url().as_str())
                .map_err(|e| PodcastError::Http(format!("bad redirect target: {e}")))?;
            let etag = resp
                .headers()
                .get(reqwest::header::ETAG)
                .and_then(|v| v.to_str().ok())
                .map(str::to_owned);
            let last_modified = resp
                .headers()
                .get(reqwest::header::LAST_MODIFIED)
                .and_then(|v| v.to_str().ok())
                .map(str::to_owned);
            let content_type = resp
                .headers()
                .get(reqwest::header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .map(str::to_owned);
            if status == reqwest::StatusCode::NOT_MODIFIED {
                return Ok(Fetched {
                    final_url: final_url.to_string(),
                    content_type,
                    etag,
                    last_modified,
                    not_modified: true,
                    body: Vec::new(),
                });
            }
            if !status.is_success() {
                return Err(PodcastError::Http(format!("feed returned HTTP {status}")));
            }
            let body = match crate::net::read_body_limited(resp, limit).await {
                Ok(b) => b,
                Err(crate::net::BodyError::TooLarge { .. }) => {
                    return Err(PodcastError::TooLarge { limit });
                }
                Err(e) => return Err(body_error(e)),
            };
            Ok(Fetched {
                final_url: final_url.to_string(),
                content_type,
                etag,
                last_modified,
                not_modified: false,
                body,
            })
        };
        match tokio::time::timeout(FETCH_TIMEOUT, fut).await {
            Ok(result) => result,
            Err(_) => Err(PodcastError::Http("request timed out".into())),
        }
    }

    /// Turns pasted input (RSS/Atom URL, HTML page, Apple Podcasts link) into
    /// a direct feed URL.
    async fn resolve_input(&self, input: &str) -> Result<(String, Option<String>), PodcastError> {
        let input = input.trim();
        if input.is_empty() {
            return Err(PodcastError::InvalidUrl("empty input".into()));
        }
        if let Some(id) = apple_podcast_id(input) {
            let show = self
                .directory
                .lookup_apple_id(&id)
                .await?
                .ok_or_else(|| PodcastError::NotFound(format!("Apple podcast {id}")))?;
            let feed = show
                .feed_url
                .ok_or_else(|| PodcastError::NotFound("show has no public RSS feed".into()))?;
            return Ok((feed, Some(id)));
        }
        Ok((validate_http_url(input)?.to_string(), None))
    }

    /// Subscribes the active profile to a show: resolves Apple links/HTML
    /// pages, parses the feed and stores it. Also fetches artwork best-effort.
    pub async fn subscribe(
        &self,
        library: &Library,
        input: &str,
    ) -> Result<PodcastFeedRow, PodcastError> {
        require_net(&self.net)?;
        let (mut feed_url, itunes_id) = self.resolve_input(input).await?;
        let mut fetched = self
            .fetch_url(
                &feed_url,
                "application/rss+xml, application/atom+xml, application/xml, text/xml, */*",
                MAX_FEED_BYTES,
                None,
                None,
            )
            .await?;
        let mut parsed = None;
        let mut last_error: Option<PodcastError> = None;
        if looks_like_html(fetched.content_type.as_deref(), &fetched.body) {
            let html = String::from_utf8_lossy(&fetched.body);
            let candidates = discover_feed_urls(&html, &fetched.final_url);
            if candidates.is_empty() {
                return Err(PodcastError::Other(
                    "page has no RSS feed link (<link rel=\"alternate\">)".into(),
                ));
            }
            let mut found = None;
            for candidate in candidates.into_iter().take(3) {
                let page = self
                    .fetch_url(
                        &candidate,
                        "application/rss+xml, application/atom+xml, application/xml, text/xml, */*",
                        MAX_FEED_BYTES,
                        None,
                        None,
                    )
                    .await;
                match page {
                    Ok(page) if !looks_like_html(page.content_type.as_deref(), &page.body) => {
                        match parse_feed(&page.body, Some(&page.final_url)) {
                            Ok(feed) => {
                                feed_url = candidate;
                                fetched = page;
                                found = Some(feed);
                                break;
                            }
                            Err(e) => last_error = Some(PodcastError::Feed(e)),
                        }
                    }
                    Ok(_) => {}
                    Err(e) => last_error = Some(e),
                }
            }
            match found {
                Some(feed) => parsed = Some(feed),
                None => {
                    return Err(last_error.unwrap_or_else(|| {
                        PodcastError::Other("could not find a readable feed link".into())
                    }));
                }
            }
        } else {
            match parse_feed(&fetched.body, Some(&fetched.final_url)) {
                Ok(feed) => parsed = Some(feed),
                Err(e) => last_error = Some(PodcastError::Feed(e)),
            }
        }
        let parsed = match parsed {
            Some(p) => p,
            None => {
                return Err(last_error.unwrap_or_else(|| {
                    PodcastError::Other("could not parse podcast feed".into())
                }));
            }
        };
        let next_refresh = unix_now() + DEFAULT_REFRESH_SECS;
        let outcome = library.podcast_upsert_feed(PodcastFeedInput {
            feed_url: &feed_url,
            canonical_url: &fetched.final_url,
            parsed: &parsed,
            etag: fetched.etag.as_deref(),
            last_modified: fetched.last_modified.as_deref(),
            itunes_id: itunes_id.as_deref(),
            next_refresh_at: next_refresh,
            subscribe: true,
        })?;
        if let Err(e) = self.ensure_artwork(library, outcome.feed_id).await {
            log::debug!("podcast artwork fetch skipped: {e}");
        }
        library
            .podcast_feed(outcome.feed_id)?
            .ok_or_else(|| PodcastError::NotFound(format!("podcast feed {}", outcome.feed_id)))
    }

    /// Refreshes one subscribed feed with a conditional GET. Errors are
    /// recorded on the feed and returned inside [`RefreshResult`] so one bad
    /// feed never aborts a batch.
    pub async fn refresh_feed(
        &self,
        library: &Library,
        feed_id: i64,
    ) -> Result<RefreshResult, PodcastError> {
        require_net(&self.net)?;
        let feed = library
            .podcast_feed(feed_id)?
            .ok_or_else(|| PodcastError::NotFound(format!("podcast feed {feed_id}")))?;
        let now = unix_now();
        let fetched = self
            .fetch_url(
                &feed.feed_url,
                "application/rss+xml, application/atom+xml, application/xml, text/xml, */*",
                MAX_FEED_BYTES,
                feed.etag.as_deref(),
                feed.last_modified.as_deref(),
            )
            .await;
        match fetched {
            Ok(fetched) if fetched.not_modified => {
                library.podcast_record_not_modified(
                    feed_id,
                    fetched.etag.as_deref(),
                    fetched.last_modified.as_deref(),
                    now + DEFAULT_REFRESH_SECS,
                )?;
                Ok(RefreshResult {
                    feed_id,
                    not_modified: true,
                    added_episodes: 0,
                    updated_episodes: 0,
                    error: None,
                })
            }
            Ok(fetched) => {
                if looks_like_html(fetched.content_type.as_deref(), &fetched.body) {
                    let message = "feed URL returned an HTML page".to_owned();
                    library.podcast_record_refresh_failure(
                        feed_id,
                        &message,
                        now + backoff_secs(feed.error_count + 1),
                    )?;
                    return Ok(RefreshResult {
                        feed_id,
                        not_modified: false,
                        added_episodes: 0,
                        updated_episodes: 0,
                        error: Some(message),
                    });
                }
                match parse_feed(&fetched.body, Some(&fetched.final_url)) {
                    Ok(parsed) => {
                        let outcome = library.podcast_upsert_feed(PodcastFeedInput {
                            feed_url: &feed.feed_url,
                            canonical_url: &fetched.final_url,
                            parsed: &parsed,
                            etag: fetched.etag.as_deref(),
                            last_modified: fetched.last_modified.as_deref(),
                            itunes_id: None,
                            next_refresh_at: now + DEFAULT_REFRESH_SECS,
                            subscribe: false,
                        })?;
                        let artwork_missing = feed
                            .image_path
                            .as_deref()
                            .is_none_or(|p| !Path::new(p).is_file());
                        if (outcome.feed_created
                            || parsed.image_url.as_deref() != feed.image_url.as_deref()
                            || artwork_missing)
                            && let Err(e) = self.ensure_artwork(library, feed_id).await
                        {
                            log::debug!("podcast artwork refresh skipped: {e}");
                        }
                        Ok(RefreshResult {
                            feed_id,
                            not_modified: false,
                            added_episodes: outcome.added_episodes,
                            updated_episodes: outcome.updated_episodes,
                            error: None,
                        })
                    }
                    Err(e) => {
                        let message = PodcastError::Feed(e).to_string();
                        library.podcast_record_refresh_failure(
                            feed_id,
                            &message,
                            now + backoff_secs(feed.error_count + 1),
                        )?;
                        Ok(RefreshResult {
                            feed_id,
                            not_modified: false,
                            added_episodes: 0,
                            updated_episodes: 0,
                            error: Some(message),
                        })
                    }
                }
            }
            Err(e) => {
                let message = e.to_string();
                library.podcast_record_refresh_failure(
                    feed_id,
                    &message,
                    now + backoff_secs(feed.error_count + 1),
                )?;
                Ok(RefreshResult {
                    feed_id,
                    not_modified: false,
                    added_episodes: 0,
                    updated_episodes: 0,
                    error: Some(message),
                })
            }
        }
    }

    /// Refreshes up to `limit` due feeds with bounded concurrency.
    pub async fn refresh_due(
        self: &Arc<Self>,
        library: Arc<Library>,
        limit: usize,
        concurrency: usize,
    ) -> Vec<RefreshResult> {
        if require_net(&self.net).is_err() {
            return Vec::new();
        }
        let due = match library.podcast_due_feeds(unix_now(), limit.clamp(1, 200) as u32) {
            Ok(v) => v,
            Err(e) => {
                log::warn!("could not list due podcast feeds: {e}");
                return Vec::new();
            }
        };
        let ids: Vec<i64> = due.into_iter().map(|f| f.id).collect();
        self.refresh_feeds(library, ids, concurrency).await
    }

    /// Refreshes the given feeds with bounded concurrency.
    pub async fn refresh_feeds(
        self: &Arc<Self>,
        library: Arc<Library>,
        feed_ids: Vec<i64>,
        concurrency: usize,
    ) -> Vec<RefreshResult> {
        if require_net(&self.net).is_err() {
            return Vec::new();
        }
        let sem = Arc::new(Semaphore::new(concurrency.clamp(1, 8)));
        let mut set = tokio::task::JoinSet::new();
        for feed_id in feed_ids {
            let service = Arc::clone(self);
            let lib = Arc::clone(&library);
            let permit = Arc::clone(&sem);
            set.spawn(async move {
                let _permit = permit.acquire_owned().await.ok();
                match service.refresh_feed(&lib, feed_id).await {
                    Ok(r) => r,
                    Err(e) => RefreshResult {
                        feed_id,
                        not_modified: false,
                        added_episodes: 0,
                        updated_episodes: 0,
                        error: Some(e.to_string()),
                    },
                }
            });
        }
        let mut results = Vec::new();
        while let Some(joined) = set.join_next().await {
            if let Ok(r) = joined {
                results.push(r);
            }
        }
        results.sort_by_key(|r| r.feed_id);
        results
    }

    /// Downloads cached grid/show artwork into the cache directory.
    pub async fn ensure_artwork(
        &self,
        library: &Library,
        feed_id: i64,
    ) -> Result<Option<String>, PodcastError> {
        require_net(&self.net)?;
        let feed = library
            .podcast_feed(feed_id)?
            .ok_or_else(|| PodcastError::NotFound(format!("podcast feed {feed_id}")))?;
        let Some(image_url) = feed.image_url.clone() else {
            return Ok(None);
        };
        if let Some(existing) = feed.image_path.as_deref()
            && Path::new(existing).is_file()
        {
            return Ok(Some(existing.to_owned()));
        }
        let url = validate_http_url(&image_url)?;
        let fut = async {
            let resp = self
                .http
                .get(url)
                .header(reqwest::header::ACCEPT, "image/*")
                .send()
                .await?;
            if !resp.status().is_success() {
                return Err(PodcastError::Http(format!(
                    "artwork returned HTTP {}",
                    resp.status()
                )));
            }
            let bytes = match crate::net::read_body_limited(resp, MAX_ARTWORK_BYTES).await {
                Ok(b) => b,
                Err(crate::net::BodyError::TooLarge { .. }) => {
                    return Err(PodcastError::TooLarge {
                        limit: MAX_ARTWORK_BYTES,
                    });
                }
                Err(e) => return Err(body_error(e)),
            };
            Ok(bytes)
        };
        let bytes = tokio::time::timeout(FETCH_TIMEOUT, fut)
            .await
            .map_err(|_| PodcastError::Http("artwork request timed out".into()))??;
        let ext = inspect_image_bytes(&bytes)?;
        let dir = library.podcast_artwork_dir();
        std::fs::create_dir_all(&dir)?;
        let dest = dir.join(format!("feed-{feed_id}.{ext}"));
        let tmp = dir.join(format!("feed-{feed_id}.{ext}.part"));
        write_new_part(&tmp, &bytes)?;
        std::fs::rename(&tmp, &dest)?;
        let path = dest.to_string_lossy().into_owned();
        library.podcast_set_artwork(feed_id, &image_url, &path)?;
        Ok(Some(path))
    }

    fn cached_extra<F, T>(&self, key: &str, pick: F) -> Option<T>
    where
        F: FnOnce(&CachedExtra) -> Option<T>,
    {
        let guard = self.extras_cache.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .get(key)
            .filter(|(at, _)| at.elapsed() < EXTRAS_TTL)
            .and_then(|(_, value)| pick(value))
    }

    fn remember_extra(&self, key: String, value: CachedExtra) {
        let mut guard = self.extras_cache.lock().unwrap_or_else(|e| e.into_inner());
        if guard.len() >= EXTRAS_CACHE_MAX {
            guard.clear();
        }
        guard.insert(key, (Instant::now(), value));
    }

    /// Fetches and parses the episode's Podcasting 2.0 chapters JSON.
    pub async fn fetch_chapters(
        &self,
        library: &Library,
        episode_id: i64,
    ) -> Result<Vec<Chapter>, PodcastError> {
        require_net(&self.net)?;
        let row = library
            .podcast_episode(episode_id)?
            .ok_or_else(|| PodcastError::NotFound(format!("podcast episode {episode_id}")))?;
        let url = row
            .chapters_url
            .as_deref()
            .ok_or_else(|| PodcastError::NotFound("chapters for this episode".into()))?;
        let url = validate_http_url(url)?.to_string();
        let key = format!("chapters:{url}");
        if let Some(hit) = self.cached_extra(&key, |v| match v {
            CachedExtra::Chapters(c) => Some(c.clone()),
            _ => None,
        }) {
            return Ok(hit);
        }
        let fetched = self
            .fetch_url(
                &url,
                "application/json, application/json+chapters, */*",
                MAX_CHAPTERS_JSON_BYTES,
                None,
                None,
            )
            .await?;
        let chapters = parse_chapters_json(&fetched.body)?;
        self.remember_extra(key, CachedExtra::Chapters(chapters.clone()));
        Ok(chapters)
    }

    /// Fetches and parses one of the episode's declared transcripts by index.
    pub async fn fetch_transcript(
        &self,
        library: &Library,
        episode_id: i64,
        index: usize,
    ) -> Result<ParsedTranscript, PodcastError> {
        require_net(&self.net)?;
        let row = library
            .podcast_episode(episode_id)?
            .ok_or_else(|| PodcastError::NotFound(format!("podcast episode {episode_id}")))?;
        let reference = row
            .transcripts
            .get(index)
            .ok_or_else(|| PodcastError::NotFound("transcript for this episode".into()))?;
        let url = validate_http_url(&reference.url)?.to_string();
        let key = format!("transcript:{url}");
        if let Some(hit) = self.cached_extra(&key, |v| match v {
            CachedExtra::Transcript(t) => Some(t.clone()),
            _ => None,
        }) {
            return Ok(hit);
        }
        let fetched = self
            .fetch_url(
                &url,
                "text/vtt, application/json, text/plain, text/html, */*",
                MAX_TRANSCRIPT_BYTES,
                None,
                None,
            )
            .await?;
        let transcript = parse_transcript(
            &fetched.body,
            reference.mime_type.as_deref(),
            &url,
            reference.language.as_deref(),
        )?;
        self.remember_extra(key, CachedExtra::Transcript(transcript.clone()));
        Ok(transcript)
    }

    /// Fetches a bounded, validated image (chapter or directory artwork)
    /// into the cache folder and returns its local path. Used instead of
    /// loading arbitrary remote images directly in the UI.
    pub async fn fetch_cached_image(
        &self,
        library: &Library,
        url: &str,
    ) -> Result<PathBuf, PodcastError> {
        require_net(&self.net)?;
        let url = validate_http_url(url)?.to_string();
        let mut hasher = Sha256::new();
        hasher.update(url.as_bytes());
        let digest = hasher.finalize();
        let mut name = String::with_capacity(16);
        for byte in &digest[..16] {
            let _ = std::fmt::Write::write_fmt(&mut name, format_args!("{byte:02x}"));
        }
        let dir = library.podcast_artwork_dir().join("remote");
        std::fs::create_dir_all(&dir)?;
        let dest = dir.join(format!("{name}.img"));
        if dest.is_file() {
            return Ok(dest);
        }
        let fetched = self
            .fetch_url(&url, "image/*", MAX_ARTWORK_BYTES, None, None)
            .await?;
        let _ = inspect_image_bytes(&fetched.body)?;
        let part = dir.join(format!("{name}.img.part"));
        write_new_part(&part, &fetched.body)?;
        std::fs::rename(&part, &dest).map_err(|e| {
            let _ = std::fs::remove_file(&part);
            PodcastError::Io(e)
        })?;
        Ok(dest)
    }

    /// Downloads one episode into `<podcasts_dir>/feed-<id>/<episode>-<slug>.<ext>`.
    /// Never imports it into the music library or tags it as a song.
    pub fn cancel_download(&self, episode_id: i64) {
        let guard = self
            .download_cancels
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if let Some(flag) = guard.get(&episode_id) {
            flag.store(true, Ordering::SeqCst);
        }
    }

    pub fn is_downloading(&self, episode_id: i64) -> bool {
        self.download_cancels
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .contains_key(&episode_id)
    }

    pub async fn download_episode(
        &self,
        library: &Library,
        episode_id: i64,
    ) -> Result<PathBuf, PodcastError> {
        require_net(&self.net)?;
        if self.is_downloading(episode_id) {
            return Err(PodcastError::Other("download already running".into()));
        }
        let info = library
            .podcast_download_info(episode_id)?
            .ok_or_else(|| PodcastError::NotFound(format!("podcast episode {episode_id}")))?;
        if let Some(existing) = info.downloaded_path.as_deref()
            && Path::new(existing).is_file()
        {
            return Ok(PathBuf::from(existing));
        }
        let url = validate_http_url(&info.enclosure_url)?;
        let cancel = Arc::new(AtomicBool::new(false));
        self.download_cancels
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(episode_id, Arc::clone(&cancel));
        library.podcast_download_started(episode_id)?;
        let result = self
            .download_to_file(library, &info, url.as_str(), &cancel)
            .await;
        self.download_cancels
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&episode_id);
        let cancelled = cancel.load(Ordering::SeqCst);
        match result {
            Ok(path) if !cancelled => {
                let path_str = path.to_string_lossy().into_owned();
                if let Err(e) = library.podcast_download_completed(episode_id, &path_str) {
                    let _ = std::fs::remove_file(&path);
                    let msg = e.to_string();
                    let _ = library.podcast_download_failed(episode_id, &msg);
                    return Err(PodcastError::Library(e));
                }
                Ok(path)
            }
            Ok(path) => {
                let _ = std::fs::remove_file(&path);
                let _ = library.podcast_download_cancelled(episode_id);
                Err(PodcastError::Other("download cancelled".into()))
            }
            Err(e) => {
                if cancelled {
                    let _ = library.podcast_download_cancelled(episode_id);
                } else {
                    let _ = library.podcast_download_failed(episode_id, &e.to_string());
                }
                Err(e)
            }
        }
    }

    /// Downloads the newest unplayed episodes of a feed when auto-download is
    /// enabled on the active profile's subscription.
    pub async fn auto_download_feed(
        self: &Arc<Self>,
        library: &Arc<Library>,
        feed_id: i64,
        max: usize,
    ) -> usize {
        let Ok(Some(feed)) = library.podcast_feed(feed_id) else {
            return 0;
        };
        if !feed.auto_download {
            return 0;
        }
        let Ok(ids) = library.podcast_auto_download_candidates(feed_id, max.clamp(1, 10) as u32)
        else {
            return 0;
        };
        let mut downloaded = 0;
        for id in ids {
            if self.is_downloading(id) {
                continue;
            }
            if self.download_episode(library, id).await.is_ok() {
                downloaded += 1;
            }
        }
        downloaded
    }

    async fn download_to_file(
        &self,
        library: &Library,
        info: &crate::library::PodcastDownloadInfo,
        url: &str,
        cancel: &Arc<AtomicBool>,
    ) -> Result<PathBuf, PodcastError> {
        if cancel.load(Ordering::SeqCst) {
            return Err(PodcastError::Other("download cancelled".into()));
        }
        let resp = tokio::time::timeout(FETCH_TIMEOUT, self.http.get(url).send())
            .await
            .map_err(|_| PodcastError::Http("download request timed out".into()))??;
        let status = resp.status();
        if !status.is_success() {
            return Err(PodcastError::Http(format!(
                "episode download returned HTTP {status}"
            )));
        }
        if let Some(ct) = resp
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            && ct.to_ascii_lowercase().contains("text/html")
        {
            return Err(PodcastError::Other(
                "episode URL returned an HTML page instead of audio".into(),
            ));
        }
        if let Some(len) = resp.content_length()
            && len > MAX_EPISODE_BYTES
        {
            return Err(PodcastError::TooLarge {
                limit: MAX_EPISODE_BYTES as usize,
            });
        }
        let ext = episode_extension(info.mime_type.as_deref(), url);
        let dir = library
            .podcasts_dir()
            .join(format!("feed-{}", info.feed_id));
        std::fs::create_dir_all(&dir)?;
        let slug = slugify(&info.title, 60);
        let file_name = format!("{}-{slug}.{ext}", info.episode_id);
        let dest = dir.join(file_name);
        let part = dest.with_extension(format!("{ext}.part"));
        let mut file = create_new_part(&part)?;
        let mut resp = resp;
        let mut total: u64 = 0;
        loop {
            if cancel.load(Ordering::SeqCst) {
                drop(file);
                let _ = std::fs::remove_file(&part);
                return Err(PodcastError::Other("download cancelled".into()));
            }
            let chunk = match tokio::time::timeout(DOWNLOAD_CHUNK_TIMEOUT, resp.chunk()).await {
                Ok(Ok(Some(chunk))) => chunk,
                Ok(Ok(None)) => break,
                Ok(Err(e)) => {
                    drop(file);
                    let _ = std::fs::remove_file(&part);
                    return Err(PodcastError::from(e));
                }
                Err(_) => {
                    drop(file);
                    let _ = std::fs::remove_file(&part);
                    return Err(PodcastError::Http("episode download stalled".into()));
                }
            };
            total = total.saturating_add(chunk.len() as u64);
            if total > MAX_EPISODE_BYTES {
                drop(file);
                let _ = std::fs::remove_file(&part);
                return Err(PodcastError::TooLarge {
                    limit: MAX_EPISODE_BYTES as usize,
                });
            }
            if let Err(e) = file.write_all(&chunk) {
                drop(file);
                let _ = std::fs::remove_file(&part);
                return Err(PodcastError::Io(e));
            }
        }
        file.flush().map_err(|e| {
            let _ = std::fs::remove_file(&part);
            PodcastError::Io(e)
        })?;
        drop(file);
        if total == 0 {
            let _ = std::fs::remove_file(&part);
            return Err(PodcastError::Other("episode download was empty".into()));
        }
        std::fs::rename(&part, &dest).map_err(|e| {
            let _ = std::fs::remove_file(&part);
            PodcastError::Io(e)
        })?;
        Ok(dest)
    }

    /// Removes a downloaded episode file and clears its download fields.
    pub fn delete_download(
        &self,
        library: &Library,
        episode_id: i64,
    ) -> Result<bool, PodcastError> {
        self.cancel_download(episode_id);
        let old = library.podcast_clear_download(episode_id)?;
        match old {
            Some(path) => {
                if path
                    .components()
                    .any(|c| matches!(c, std::path::Component::ParentDir))
                    || !path.starts_with(library.podcasts_dir())
                {
                    log::warn!("refusing to delete a podcast file outside the podcasts folder");
                    return Ok(false);
                }
                let Ok(canonical_root) = std::fs::canonicalize(library.podcasts_dir()) else {
                    return Ok(false);
                };
                let Ok(canonical_path) = std::fs::canonicalize(&path) else {
                    return Ok(false);
                };
                if !canonical_path.starts_with(&canonical_root) {
                    log::warn!("refusing to delete a podcast file outside the podcasts folder");
                    return Ok(false);
                }
                let existed = canonical_path.is_file();
                if let Err(e) = std::fs::remove_file(&canonical_path)
                    && e.kind() != std::io::ErrorKind::NotFound
                {
                    log::debug!("could not remove podcast download: {e}");
                }
                Ok(existed)
            }
            None => Ok(false),
        }
    }
}

/// Validates and decodes an image with strict dimension/allocation limits;
/// returns its extension (`png`, `jpg` or `webp`).
fn inspect_image_bytes(bytes: &[u8]) -> Result<&'static str, PodcastError> {
    let format = image::guess_format(bytes)
        .map_err(|e| PodcastError::Other(format!("unknown artwork format: {e}")))?;
    let ext = match format {
        image::ImageFormat::Png => "png",
        image::ImageFormat::Jpeg => "jpg",
        image::ImageFormat::WebP => "webp",
        _ => return Err(PodcastError::Other("unsupported artwork format".into())),
    };
    let mut reader = image::ImageReader::new(std::io::Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|e| PodcastError::Other(format!("invalid artwork image: {e}")))?;
    let mut limits = image::Limits::default();
    limits.max_image_width = Some(4096);
    limits.max_image_height = Some(4096);
    limits.max_alloc = Some(64 * 1024 * 1024);
    reader.limits(limits);
    let decoded = reader
        .decode()
        .map_err(|e| PodcastError::Other(format!("invalid artwork image: {e}")))?;
    if decoded.width() > 4096 || decoded.height() > 4096 {
        return Err(PodcastError::Other("artwork image is too large".into()));
    }
    Ok(ext)
}

/// Creates a fresh `.part` path without following a pre-existing symlink.
fn create_new_part(path: &Path) -> std::io::Result<std::fs::File> {
    match std::fs::remove_file(path) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(e),
    }
    std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
}

fn write_new_part(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write as _;
    let mut file = create_new_part(path)?;
    file.write_all(bytes)?;
    file.sync_all()
}

fn episode_extension(mime_type: Option<&str>, url: &str) -> String {
    if let Some(mime) = mime_type {
        let mime = mime.to_ascii_lowercase();
        let ext = match mime.split(';').next().unwrap_or("").trim() {
            "audio/mpeg" | "audio/mp3" => Some("mp3"),
            "audio/mp4" | "audio/x-m4a" | "audio/m4a" => Some("m4a"),
            "audio/aac" | "audio/aacp" => Some("aac"),
            "audio/ogg" | "application/ogg" => Some("ogg"),
            "audio/opus" => Some("opus"),
            "audio/wav" | "audio/x-wav" => Some("wav"),
            "audio/flac" | "audio/x-flac" => Some("flac"),
            "video/mp4" => Some("mp4"),
            _ => None,
        };
        if let Some(ext) = ext {
            return ext.to_owned();
        }
    }
    if let Ok(url) = reqwest::Url::parse(url)
        && let Some(ext) = Path::new(url.path()).extension().and_then(|e| e.to_str())
    {
        let ext = ext.to_ascii_lowercase();
        if (2..=4).contains(&ext.len()) && ext.chars().all(|c| c.is_ascii_alphanumeric()) {
            return ext;
        }
    }
    "mp3".to_owned()
}

fn slugify(title: &str, max_chars: usize) -> String {
    let mut out = String::new();
    let mut last_dash = true;
    for ch in title.chars() {
        if ch.is_alphanumeric() {
            for lower in ch.to_lowercase() {
                out.push(lower);
            }
            last_dash = false;
            if out.chars().count() >= max_chars {
                break;
            }
        } else if !last_dash {
            out.push('-');
            last_dash = true;
        }
    }
    let trimmed = out.trim_matches('-').to_owned();
    if trimmed.is_empty() {
        "episode".to_owned()
    } else {
        trimmed
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::library::Hooks;
    use crate::net::NetPolicy;
    use std::collections::HashMap;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use tempfile::TempDir;

    type Handler = Box<
        dyn Fn(&str, &HashMap<String, String>) -> (u16, Vec<(String, String)>, Vec<u8>)
            + Send
            + Sync,
    >;

    type Hits = Arc<std::sync::Mutex<Vec<(String, HashMap<String, String>)>>>;

    struct TestServer {
        base: String,
        hits: Hits,
    }

    impl TestServer {
        fn start(builder: impl FnOnce(String) -> Handler) -> Self {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let addr = listener.local_addr().unwrap();
            let base = format!("http://{addr}");
            let handler = Arc::new(builder(base.clone()));
            let hits = Arc::new(std::sync::Mutex::new(Vec::new()));
            let hits_clone = Arc::clone(&hits);
            std::thread::spawn(move || {
                for stream in listener.incoming() {
                    let Ok(mut stream) = stream else { break };
                    let mut raw = Vec::new();
                    let mut buf = [0u8; 1024];
                    loop {
                        match stream.read(&mut buf) {
                            Ok(0) => break,
                            Ok(n) => {
                                raw.extend_from_slice(&buf[..n]);
                                if raw.windows(4).any(|w| w == b"\r\n\r\n") {
                                    break;
                                }
                            }
                            Err(_) => break,
                        }
                    }
                    let text = String::from_utf8_lossy(&raw);
                    let mut lines = text.lines();
                    let request_line = lines.next().unwrap_or("");
                    let target = request_line
                        .split_whitespace()
                        .nth(1)
                        .unwrap_or("/")
                        .to_owned();
                    let mut headers = HashMap::new();
                    for line in lines {
                        if let Some((k, v)) = line.split_once(':') {
                            headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_owned());
                        }
                    }
                    hits_clone
                        .lock()
                        .unwrap()
                        .push((target.clone(), headers.clone()));
                    let (status, extra, body) = handler(&target, &headers);
                    let reason = match status {
                        200 => "OK",
                        304 => "Not Modified",
                        404 => "Not Found",
                        500 => "Internal Server Error",
                        _ => "Status",
                    };
                    let mut response = format!(
                        "HTTP/1.1 {status} {reason}\r\nContent-Length: {}\r\nConnection: close\r\n",
                        body.len()
                    );
                    for (k, v) in extra {
                        response.push_str(&format!("{k}: {v}\r\n"));
                    }
                    response.push_str("\r\n");
                    let _ = stream.write_all(response.as_bytes());
                    let _ = stream.write_all(&body);
                }
            });
            Self { base, hits }
        }

        fn hits(&self) -> Vec<(String, HashMap<String, String>)> {
            self.hits.lock().unwrap().clone()
        }
    }

    fn lib(dir: &TempDir) -> Arc<Library> {
        Arc::new(
            Library::open(
                &dir.path().join("library.sqlite3"),
                &dir.path().join("covers"),
                Hooks::none(),
            )
            .unwrap()
            .with_podcasts_dir(dir.path().join("podcasts")),
        )
    }

    fn feed_xml(base: &str, title: &str, extra_item: &str) -> String {
        format!(
            r#"<?xml version="1.0"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
<channel>
  <title>Test Show</title>
  <itunes:author>Author</itunes:author>
  <itunes:image href="{base}/art.png" />
  <item>
    <title>{title}</title>
    <guid>ep-1</guid>
    <pubDate>Wed, 02 Oct 2024 08:00:00 +0000</pubDate>
    <itunes:duration>30:00</itunes:duration>
    <enclosure url="{base}/ep1.mp3" type="audio/mpeg" length="10" />
  </item>
  {extra_item}
</channel></rss>"#
        )
    }

    fn png_bytes() -> Vec<u8> {
        let img = image::RgbaImage::from_pixel(2, 2, image::Rgba([10, 20, 30, 255]));
        let mut out = std::io::Cursor::new(Vec::new());
        image::DynamicImage::ImageRgba8(img)
            .write_to(&mut out, image::ImageFormat::Png)
            .unwrap();
        out.into_inner()
    }

    #[tokio::test]
    async fn subscribe_discovers_feed_through_html_and_caches_artwork() {
        let dir = TempDir::new().unwrap();
        let library = lib(&dir);
        let png = png_bytes();
        let server = TestServer::start(move |base: String| {
            let feed = feed_xml(&base, "Episode 1", "");
            let png = png.clone();
            Box::new(move |path, _| {
                match path {
                "/page" => (
                    200,
                    vec![("Content-Type".into(), "text/html".into())],
                    b"<html><head><link rel=\"alternate\" type=\"application/rss+xml\" href=\"/feed.xml\"></head></html>".to_vec(),
                ),
                "/feed.xml" => (
                    200,
                    vec![
                        ("Content-Type".into(), "application/rss+xml".into()),
                        ("ETag".into(), "\"v1\"".into()),
                    ],
                    feed.clone().into_bytes(),
                ),
                "/art.png" => (
                    200,
                    vec![("Content-Type".into(), "image/png".into())],
                    png.clone(),
                ),
                _ => (404, vec![], b"missing".to_vec()),
            }
            })
        });
        let service = PodcastService::new(Arc::new(NetPolicy::default())).unwrap();
        let feed = service
            .subscribe(&library, &format!("{}/page", server.base))
            .await
            .unwrap();
        assert_eq!(feed.feed_url, format!("{}/feed.xml", server.base));
        assert_eq!(feed.title, "Test Show");
        assert_eq!(feed.author, "Author");
        assert_eq!(feed.episode_count, 1);
        assert!(feed.subscribed);
        let image = feed.image_path.expect("artwork cached");
        assert!(Path::new(&image).is_file());
        let hits = server.hits();
        assert!(hits.iter().any(|(p, _)| p == "/page"));
        assert!(hits.iter().any(|(p, _)| p == "/feed.xml"));
        assert!(hits.iter().any(|(p, _)| p == "/art.png"));
    }

    #[tokio::test]
    async fn refresh_uses_conditional_get_and_adds_new_episodes() {
        let dir = TempDir::new().unwrap();
        let library = lib(&dir);
        let png = png_bytes();
        let newer = Arc::new(AtomicBool::new(false));
        let newer_for_handler = Arc::clone(&newer);
        let server = TestServer::start(move |base: String| {
            let png = png.clone();
            let newer = Arc::clone(&newer_for_handler);
            Box::new(move |path, headers| match path {
                "/feed.xml" => {
                    let extra = if newer.load(Ordering::SeqCst) {
                        format!(
                            r#"<item><title>Episode 2</title><guid>ep-2</guid>
                            <enclosure url="{base}/ep2.mp3" type="audio/mpeg" /></item>"#
                        )
                    } else {
                        String::new()
                    };
                    let body = feed_xml(&base, "Episode 1", &extra);
                    if !newer.load(Ordering::SeqCst)
                        && headers.get("if-none-match").map(String::as_str) == Some("\"v1\"")
                    {
                        return (304, vec![("ETag".into(), "\"v1\"".into())], Vec::new());
                    }
                    let etag = if newer.load(Ordering::SeqCst) {
                        "\"v2\""
                    } else {
                        "\"v1\""
                    };
                    (
                        200,
                        vec![
                            ("Content-Type".into(), "application/rss+xml".into()),
                            ("ETag".into(), etag.into()),
                        ],
                        body.into_bytes(),
                    )
                }
                "/art.png" => (
                    200,
                    vec![("Content-Type".into(), "image/png".into())],
                    png.clone(),
                ),
                _ => (404, vec![], Vec::new()),
            })
        });
        let service = Arc::new(PodcastService::new(Arc::new(NetPolicy::default())).unwrap());
        let feed = service
            .subscribe(&library, &format!("{}/feed.xml", server.base))
            .await
            .unwrap();
        assert_eq!(feed.etag.as_deref(), Some("\"v1\""));
        let r = service.refresh_feed(&library, feed.id).await.unwrap();
        assert!(r.not_modified);
        assert!(r.error.is_none());
        let last = server
            .hits()
            .iter()
            .rev()
            .find(|(p, _)| p == "/feed.xml")
            .unwrap()
            .clone();
        assert_eq!(
            last.1.get("if-none-match").map(String::as_str),
            Some("\"v1\"")
        );
        newer.store(true, Ordering::SeqCst);
        let r = service.refresh_feed(&library, feed.id).await.unwrap();
        assert!(!r.not_modified);
        assert_eq!(r.added_episodes, 1);
        let after = library.podcast_feed(feed.id).unwrap().unwrap();
        assert_eq!(after.etag.as_deref(), Some("\"v2\""));
        assert_eq!(after.episode_count, 2);
    }

    #[tokio::test]
    async fn refresh_failure_backs_off_and_keeps_old_episodes() {
        let dir = TempDir::new().unwrap();
        let library = lib(&dir);
        let fail = Arc::new(AtomicBool::new(false));
        let fail_handler = Arc::clone(&fail);
        let server = TestServer::start(|base: String| {
            let fail = Arc::clone(&fail_handler);
            Box::new(move |path, _| match path {
                "/feed.xml" if !fail.load(Ordering::SeqCst) => (
                    200,
                    vec![("Content-Type".into(), "application/rss+xml".into())],
                    feed_xml(&base, "Episode 1", "").into_bytes(),
                ),
                _ => (500, vec![], b"boom".to_vec()),
            })
        });
        let service = PodcastService::new(Arc::new(NetPolicy::default())).unwrap();
        let feed = service
            .subscribe(&library, &format!("{}/feed.xml", server.base))
            .await
            .unwrap();
        // Artwork fails too on this server; subscribe still succeeds.
        fail.store(true, Ordering::SeqCst);
        let r = service.refresh_feed(&library, feed.id).await.unwrap();
        assert!(r.error.is_some());
        assert!(!r.not_modified);
        let after = library.podcast_feed(feed.id).unwrap().unwrap();
        assert_eq!(after.error_count, 1);
        assert!(after.last_error.is_some());
        assert!(after.next_refresh_at > unix_now());
        assert_eq!(after.episode_count, 1, "old episodes are kept");
        assert!(backoff_secs(1) == 300 && backoff_secs(2) == 600 && backoff_secs(20) == 86_400);
    }

    #[tokio::test]
    async fn download_writes_podcast_folder_not_music_library() {
        let dir = TempDir::new().unwrap();
        let library = lib(&dir);
        let png = png_bytes();
        let audio: &'static [u8] = b"ID3fake-audio-bytes-0123456789";
        let server = TestServer::start(move |base: String| {
            let feed = feed_xml(&base, "Episode 1", "");
            let png = png.clone();
            Box::new(move |path, _| match path {
                "/feed.xml" => (
                    200,
                    vec![("Content-Type".into(), "application/rss+xml".into())],
                    feed.clone().into_bytes(),
                ),
                "/art.png" => (
                    200,
                    vec![("Content-Type".into(), "image/png".into())],
                    png.clone(),
                ),
                "/ep1.mp3" => (
                    200,
                    vec![("Content-Type".into(), "audio/mpeg".into())],
                    audio.to_vec(),
                ),
                _ => (404, vec![], Vec::new()),
            })
        });
        let service = PodcastService::new(Arc::new(NetPolicy::default())).unwrap();
        let feed = service
            .subscribe(&library, &format!("{}/feed.xml", server.base))
            .await
            .unwrap();
        let episode = library
            .podcast_episodes_page(feed.id, 0, 10, "all")
            .unwrap()
            .items[0]
            .clone();
        let path = service
            .download_episode(&library, episode.id)
            .await
            .unwrap();
        assert!(path.is_file());
        assert!(path.starts_with(library.podcasts_dir()));
        assert_eq!(std::fs::read(&path).unwrap(), audio);
        assert_eq!(library.stats().unwrap().tracks, 0, "not a music track");
        let ep = library.podcast_episode(episode.id).unwrap().unwrap();
        assert_eq!(ep.download_state, "downloaded");
        assert_eq!(ep.downloaded_path.as_deref(), path.to_str());
        let playback = library.podcast_playback(episode.id).unwrap().unwrap();
        assert_eq!(playback.path, path.to_string_lossy());
        assert!(service.delete_download(&library, episode.id).unwrap());
        assert!(!path.exists());
        let ep = library.podcast_episode(episode.id).unwrap().unwrap();
        assert_eq!(ep.download_state, "removed");
        assert!(ep.downloaded_path.is_none());
    }

    #[tokio::test]
    async fn download_rejects_html_pages_and_records_error_state() {
        let dir = TempDir::new().unwrap();
        let library = lib(&dir);
        let server = TestServer::start(move |base| {
            let feed = feed_xml(&base, "Episode 1", "");
            Box::new(move |path, _| match path {
                "/feed.xml" => (
                    200,
                    vec![("Content-Type".into(), "application/rss+xml".into())],
                    feed.clone().into_bytes(),
                ),
                "/ep1.mp3" => (
                    200,
                    vec![("Content-Type".into(), "text/html".into())],
                    b"<html>not audio</html>".to_vec(),
                ),
                _ => (404, vec![], Vec::new()),
            })
        });
        let service = PodcastService::new(Arc::new(NetPolicy::default())).unwrap();
        let feed = service
            .subscribe(&library, &format!("{}/feed.xml", server.base))
            .await
            .unwrap();
        let episode_id = library
            .podcast_episodes_page(feed.id, 0, 10, "all")
            .unwrap()
            .items[0]
            .id;
        let err = service
            .download_episode(&library, episode_id)
            .await
            .unwrap_err();
        assert!(err.to_string().contains("HTML"));
        let ep = library.podcast_episode(episode_id).unwrap().unwrap();
        assert_eq!(ep.download_state, "error");
        assert!(ep.download_error.is_some());
        assert!(ep.downloaded_path.is_none());
        assert!(
            library
                .podcasts_dir()
                .read_dir()
                .map(|mut d| d.next().is_none())
                .unwrap_or(true)
        );
    }

    #[tokio::test]
    async fn auto_download_feed_downloads_latest_unplayed_episodes() {
        let dir = TempDir::new().unwrap();
        let library = lib(&dir);
        let server = TestServer::start(move |base| {
            let body = format!(
                r#"<?xml version="1.0"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
<channel><title>Show</title>
  <item><title>Episode 1</title><guid>a</guid><pubDate>Wed, 02 Oct 2024 08:00:00 +0000</pubDate>
    <enclosure url="{base}/a.mp3" type="audio/mpeg" /></item>
  <item><title>Episode 2</title><guid>b</guid><pubDate>Thu, 03 Oct 2024 08:00:00 +0000</pubDate>
    <enclosure url="{base}/b.mp3" type="audio/mpeg" /></item>
</channel></rss>"#
            );
            Box::new(move |path, _| match path {
                "/feed.xml" => (
                    200,
                    vec![("Content-Type".into(), "application/rss+xml".into())],
                    body.clone().into_bytes(),
                ),
                "/a.mp3" => (
                    200,
                    vec![("Content-Type".into(), "audio/mpeg".into())],
                    b"a-audio".to_vec(),
                ),
                "/b.mp3" => (
                    200,
                    vec![("Content-Type".into(), "audio/mpeg".into())],
                    b"b-audio".to_vec(),
                ),
                _ => (404, vec![], Vec::new()),
            })
        });
        let service = Arc::new(PodcastService::new(Arc::new(NetPolicy::default())).unwrap());
        let feed = service
            .subscribe(&library, &format!("{}/feed.xml", server.base))
            .await
            .unwrap();
        library.podcast_set_auto_download(feed.id, true).unwrap();
        let n = service.auto_download_feed(&library, feed.id, 2).await;
        assert_eq!(n, 2);
        let downloaded = library.podcast_downloads().unwrap();
        assert_eq!(downloaded.len(), 2);
        assert!(downloaded.iter().all(|e| e.download_state == "downloaded"));
        // A second pass has nothing left to download.
        assert_eq!(service.auto_download_feed(&library, feed.id, 2).await, 0);
    }

    #[tokio::test]
    async fn chapters_and_transcript_fetch_validate_and_cache() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let dir = TempDir::new().unwrap();
        let library = lib(&dir);
        let chapter_hits = Arc::new(AtomicUsize::new(0));
        let transcript_hits = Arc::new(AtomicUsize::new(0));
        let ch = Arc::clone(&chapter_hits);
        let tr = Arc::clone(&transcript_hits);
        let server = TestServer::start(move |base| {
            let body = format!(
                r#"<?xml version="1.0"?>
<rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0">
<channel><title>Show</title>
  <item><title>Episode 1</title><guid>g</guid>
    <pubDate>Wed, 02 Oct 2024 08:00:00 +0000</pubDate>
    <enclosure url="{base}/ep1.mp3" type="audio/mpeg" />
    <podcast:chapters url="{base}/chapters.json" type="application/json+chapters" />
    <podcast:transcript url="{base}/ep.vtt" type="text/vtt" language="tr" />
  </item>
</channel></rss>"#
            );
            let ch = Arc::clone(&ch);
            let tr = Arc::clone(&tr);
            Box::new(move |path, _| match path {
                "/feed.xml" => (
                    200,
                    vec![("Content-Type".into(), "application/rss+xml".into())],
                    body.clone().into_bytes(),
                ),
                "/chapters.json" => {
                    ch.fetch_add(1, Ordering::SeqCst);
                    (
                        200,
                        vec![("Content-Type".into(), "application/json".into())],
                        br#"{"chapters":[{"startTime":0,"title":"Intro"},{"startTime":60,"title":"Part 2","img":"https://example.com/c.jpg"}]}"#.to_vec(),
                    )
                }
                "/ep.vtt" => {
                    tr.fetch_add(1, Ordering::SeqCst);
                    (
                        200,
                        vec![("Content-Type".into(), "text/vtt".into())],
                        b"WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nMerhaba\n".to_vec(),
                    )
                }
                "/ep1.mp3" => (
                    200,
                    vec![("Content-Type".into(), "audio/mpeg".into())],
                    b"audio".to_vec(),
                ),
                _ => (404, vec![], Vec::new()),
            })
        });
        let service = PodcastService::new(Arc::new(NetPolicy::default())).unwrap();
        let feed = service
            .subscribe(&library, &format!("{}/feed.xml", server.base))
            .await
            .unwrap();
        let episode_id = library
            .podcast_episodes_page(feed.id, 0, 10, "all")
            .unwrap()
            .items[0]
            .id;
        let chapters = service.fetch_chapters(&library, episode_id).await.unwrap();
        assert_eq!(chapters.len(), 2);
        assert_eq!(chapters[1].title, "Part 2");
        assert_eq!(
            chapters[1].img.as_deref(),
            Some("https://example.com/c.jpg")
        );
        let _ = service.fetch_chapters(&library, episode_id).await.unwrap();
        assert_eq!(chapter_hits.load(Ordering::SeqCst), 1, "chapters cached");
        let transcript = service
            .fetch_transcript(&library, episode_id, 0)
            .await
            .unwrap();
        assert_eq!(transcript.format, "vtt");
        assert_eq!(transcript.cues[0].text, "Merhaba");
        let _ = service
            .fetch_transcript(&library, episode_id, 0)
            .await
            .unwrap();
        assert_eq!(
            transcript_hits.load(Ordering::SeqCst),
            1,
            "transcript cached"
        );
        assert!(matches!(
            service.fetch_transcript(&library, episode_id, 5).await,
            Err(PodcastError::NotFound(_))
        ));
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn download_does_not_follow_a_symlinked_part_file() {
        let dir = TempDir::new().unwrap();
        let library = lib(&dir);
        let server = TestServer::start(move |base| {
            let body = feed_xml(&base, "Episode 1", "");
            Box::new(move |path, _| match path {
                "/feed.xml" => (
                    200,
                    vec![("Content-Type".into(), "application/rss+xml".into())],
                    body.clone().into_bytes(),
                ),
                "/ep1.mp3" => (
                    200,
                    vec![("Content-Type".into(), "audio/mpeg".into())],
                    b"downloaded-audio".to_vec(),
                ),
                _ => (404, vec![], Vec::new()),
            })
        });
        let service = PodcastService::new(Arc::new(NetPolicy::default())).unwrap();
        let feed = service
            .subscribe(&library, &format!("{}/feed.xml", server.base))
            .await
            .unwrap();
        let episode = library
            .podcast_episodes_page(feed.id, 0, 10, "all")
            .unwrap()
            .items[0]
            .clone();
        let victim = dir.path().join("victim.txt");
        std::fs::write(&victim, b"do-not-touch").unwrap();
        let feed_dir = library.podcasts_dir().join(format!("feed-{}", feed.id));
        std::fs::create_dir_all(&feed_dir).unwrap();
        let part = feed_dir.join(format!("{}-episode-1.mp3.part", episode.id));
        std::os::unix::fs::symlink(&victim, &part).unwrap();
        let path = service
            .download_episode(&library, episode.id)
            .await
            .unwrap();
        assert_eq!(std::fs::read(&victim).unwrap(), b"do-not-touch");
        assert_eq!(std::fs::read(&path).unwrap(), b"downloaded-audio");
    }

    #[tokio::test]
    async fn cached_remote_image_is_bounded_cached_and_validated() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let dir = TempDir::new().unwrap();
        let library = lib(&dir);
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_server = Arc::clone(&hits);
        let png = png_bytes();
        let server = TestServer::start(move |base| {
            let _ = base;
            let png = png.clone();
            let hits = Arc::clone(&hits_server);
            Box::new(move |path, _| match path {
                "/art.png" => {
                    hits.fetch_add(1, Ordering::SeqCst);
                    (
                        200,
                        vec![("Content-Type".into(), "image/png".into())],
                        png.clone(),
                    )
                }
                "/not-image" => (
                    200,
                    vec![("Content-Type".into(), "image/png".into())],
                    b"<html>no</html>".to_vec(),
                ),
                _ => (404, vec![], Vec::new()),
            })
        });
        let service = PodcastService::new(Arc::new(NetPolicy::default())).unwrap();
        let first = service
            .fetch_cached_image(&library, &format!("{}/art.png", server.base))
            .await
            .unwrap();
        assert!(first.is_file());
        let second = service
            .fetch_cached_image(&library, &format!("{}/art.png", server.base))
            .await
            .unwrap();
        assert_eq!(first, second);
        assert_eq!(hits.load(Ordering::SeqCst), 1);
        assert!(
            service
                .fetch_cached_image(&library, "file:///etc/passwd")
                .await
                .is_err()
        );
        assert!(
            service
                .fetch_cached_image(&library, &format!("{}/not-image", server.base))
                .await
                .is_err()
        );
    }

    #[tokio::test]
    async fn offline_and_disabled_block_network_and_due_refresh() {
        let dir = TempDir::new().unwrap();
        let library = lib(&dir);
        let net = Arc::new(NetPolicy::default());
        let service = Arc::new(PodcastService::new(Arc::clone(&net)).unwrap());
        net.set_offline(true);
        assert!(matches!(
            service
                .subscribe(&library, "https://example.com/feed.xml")
                .await,
            Err(PodcastError::Disabled(_))
        ));
        assert!(matches!(
            service.search("x", 5).await,
            Err(PodcastError::Disabled(_))
        ));
        let due = service.refresh_due(Arc::clone(&library), 10, 3).await;
        assert!(due.is_empty());
        net.set_offline(false);
        net.set_feature(crate::net::Feature::Podcasts, false);
        assert!(matches!(
            service
                .subscribe(&library, "https://example.com/feed.xml")
                .await,
            Err(PodcastError::Disabled(_))
        ));
    }

    #[tokio::test]
    async fn refresh_due_processes_feeds_with_bounded_concurrency() {
        let dir = TempDir::new().unwrap();
        let library = lib(&dir);
        let calls = Arc::new(AtomicUsize::new(0));
        let server = TestServer::start(|base: String| {
            Box::new(move |path, _| match path {
                "/a.xml" => (
                    200,
                    vec![("Content-Type".into(), "application/rss+xml".into())],
                    feed_xml(&base, "A", "").replace("ep-1", "a-1").into_bytes(),
                ),
                "/b.xml" => (
                    200,
                    vec![("Content-Type".into(), "application/rss+xml".into())],
                    feed_xml(&base, "B", "").replace("ep-1", "b-1").into_bytes(),
                ),
                _ => (404, vec![], Vec::new()),
            })
        });
        let service = Arc::new(PodcastService::new(Arc::new(NetPolicy::default())).unwrap());
        for name in ["a", "b"] {
            service
                .subscribe(&library, &format!("{}/{name}.xml", server.base))
                .await
                .unwrap();
        }
        // Make both feeds due now.
        {
            let conn = library.conn();
            conn.execute("UPDATE podcast_feeds SET next_refresh_at = 1", [])
                .unwrap();
        }
        calls.store(0, Ordering::SeqCst);
        let results = service.refresh_due(Arc::clone(&library), 10, 2).await;
        assert_eq!(results.len(), 2);
        assert!(results.iter().all(|r| r.error.is_none()));
    }
}
