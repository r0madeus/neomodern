//! Keyless podcast directory search and lookup.
//!
//! Primary: Apple iTunes Search API (`media=podcast`), ~20 requests/minute,
//! results cached for hours. Fallback: Podcast Index "Apple Replacement"
//! endpoints (`https://api.podcastindex.org/search` and `/lookup`), which
//! need no key. The full Podcast Index API is intentionally not used here:
//! its terms forbid embedding API keys in open-source clients.

use super::{PodcastError, USER_AGENT, body_error, require_net, validate_http_url};
use crate::net::{NetPolicy, read_json_limited};
use serde::{Deserialize, Serialize};
use sha1::{Digest, Sha1};
use std::collections::HashMap;
use std::fmt::Write as _;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const MAX_RESPONSE_BYTES: usize = 2 * 1024 * 1024;
const CACHE_TTL: Duration = Duration::from_secs(6 * 60 * 60);
const LOOKUP_TTL: Duration = Duration::from_secs(24 * 60 * 60);
const CACHE_MAX_ENTRIES: usize = 256;
const MAX_RESULTS: usize = 25;
const REQUESTS_PER_MINUTE: usize = 20;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DirectoryShow {
    pub source: String,
    pub itunes_id: Option<String>,
    pub title: String,
    pub author: String,
    pub feed_url: Option<String>,
    pub artwork_url: Option<String>,
    pub genre: Option<String>,
    pub episode_count: Option<u32>,
}

pub struct DirectoryClient {
    net: Arc<NetPolicy>,
    http: reqwest::Client,
    itunes_base: String,
    index_base: String,
    cache: Mutex<HashMap<String, (Instant, Vec<DirectoryShow>)>>,
    lookup_cache: Mutex<HashMap<String, (Instant, Option<DirectoryShow>)>>,
    requests: Mutex<Vec<Instant>>,
}

impl DirectoryClient {
    pub fn new(net: Arc<NetPolicy>) -> Result<Self, PodcastError> {
        Self::with_bases(
            net,
            "https://itunes.apple.com",
            "https://api.podcastindex.org",
        )
    }

    pub fn with_bases(
        net: Arc<NetPolicy>,
        itunes_base: &str,
        index_base: &str,
    ) -> Result<Self, PodcastError> {
        let http = crate::net::client_builder()
            .user_agent(USER_AGENT)
            .connect_timeout(Duration::from_secs(5))
            .timeout(Duration::from_secs(10))
            .build()
            .map_err(PodcastError::from)?;
        Ok(Self {
            net,
            http,
            itunes_base: itunes_base.trim_end_matches('/').to_owned(),
            index_base: index_base.trim_end_matches('/').to_owned(),
            cache: Mutex::new(HashMap::new()),
            lookup_cache: Mutex::new(HashMap::new()),
            requests: Mutex::new(Vec::new()),
        })
    }

    fn check_rate(&self) -> Result<(), PodcastError> {
        let now = Instant::now();
        let mut guard = self.requests.lock().unwrap_or_else(|e| e.into_inner());
        guard.retain(|t| now.duration_since(*t) < Duration::from_secs(60));
        if guard.len() >= REQUESTS_PER_MINUTE {
            return Err(PodcastError::Other(
                "podcast directory rate limit reached; try again in a minute".into(),
            ));
        }
        guard.push(now);
        Ok(())
    }

    /// Searches shows by name. Apple is tried first; an error or no result
    /// falls back to Podcast Index's keyless Apple-compatible endpoint.
    pub async fn search(
        &self,
        term: &str,
        limit: usize,
    ) -> Result<Vec<DirectoryShow>, PodcastError> {
        require_net(&self.net)?;
        let term: String = term.trim().chars().take(120).collect();
        let term = term.as_str();
        if term.is_empty() {
            return Ok(Vec::new());
        }
        let limit = limit.clamp(1, MAX_RESULTS);
        let key = term.to_lowercase();
        if let Some(hit) = self.cached_search(&key, CACHE_TTL) {
            let mut out = hit;
            out.truncate(limit);
            return Ok(out);
        }

        let mut any_ok = false;
        let mut last_error: Option<PodcastError> = None;
        let apple = self.fetch_itunes_search(term, MAX_RESULTS as u32).await;
        let mut results = match apple {
            Ok(v) => {
                any_ok = true;
                v
            }
            Err(e) => {
                log::debug!("iTunes podcast search failed: {e}");
                last_error = Some(e);
                Vec::new()
            }
        };
        if results.is_empty() {
            match self.fetch_index_search(term).await {
                Ok(v) => {
                    any_ok = true;
                    results = v;
                }
                Err(e) => {
                    log::debug!("Podcast Index search failed: {e}");
                    last_error = Some(e);
                }
            }
        }
        if !any_ok && let Some(e) = last_error {
            return Err(e);
        }
        self.remember_search(key, results.clone());
        results.truncate(limit);
        Ok(results)
    }

    /// Searches with the user's own Podcast Index API key when configured
    /// (BYOK), falling back to the keyless Apple/Podcast Index endpoints if
    /// the authenticated request fails or returns nothing. Credentials are
    /// never logged or included in error messages.
    pub async fn search_with_credentials(
        &self,
        term: &str,
        limit: usize,
        key: Option<&str>,
        secret: Option<&str>,
    ) -> Result<Vec<DirectoryShow>, PodcastError> {
        let key = key.map(str::trim).filter(|k| !k.is_empty());
        let secret = secret.map(str::trim).filter(|s| !s.is_empty());
        if let (Some(key), Some(secret)) = (key, secret) {
            match self.search_full(term, limit, key, secret).await {
                Ok(results) if !results.is_empty() => return Ok(results),
                Ok(_) => {}
                Err(e) => log::debug!("Podcast Index full search unavailable: {e}"),
            }
        }
        self.search(term, limit).await
    }

    /// Authenticated Podcast Index `search/byterm` call (user's own key).
    async fn search_full(
        &self,
        term: &str,
        limit: usize,
        key: &str,
        secret: &str,
    ) -> Result<Vec<DirectoryShow>, PodcastError> {
        require_net(&self.net)?;
        let term: String = term.trim().chars().take(120).collect();
        let term = term.as_str();
        if term.is_empty() {
            return Ok(Vec::new());
        }
        let limit = limit.clamp(1, MAX_RESULTS);
        let key: String = key.chars().take(128).collect();
        let secret: String = secret.chars().take(256).collect();
        let cache_key = format!("full:{}", term.to_lowercase());
        if let Some(hit) = self.cached_search(&cache_key, CACHE_TTL) {
            let mut out = hit;
            out.truncate(limit);
            return Ok(out);
        }
        self.check_rate()?;
        let date = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0)
            .to_string();
        let mut hasher = Sha1::new();
        hasher.update(key.as_bytes());
        hasher.update(secret.as_bytes());
        hasher.update(date.as_bytes());
        let digest = hasher.finalize();
        let mut auth = String::with_capacity(40);
        for byte in digest {
            let _ = write!(&mut auth, "{byte:02x}");
        }
        let url = format!("{}/api/1.0/search/byterm", self.index_base);
        let resp = self
            .http
            .get(url)
            .header("X-Auth-Key", &key)
            .header("X-Auth-Date", &date)
            .header("Authorization", &auth)
            .query(&[("q", term), ("max", &limit.to_string())])
            .send()
            .await?;
        if !resp.status().is_success() {
            return Err(PodcastError::Http(format!(
                "Podcast Index API returned HTTP {}",
                resp.status()
            )));
        }
        let body: FullResponse = read_json_limited(resp, MAX_RESPONSE_BYTES)
            .await
            .map_err(body_error)?;
        let mut out = Vec::new();
        let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
        for feed in body.feeds {
            let title = feed.title.unwrap_or_default().trim().to_owned();
            if title.is_empty() {
                continue;
            }
            let feed_url = feed
                .url
                .or(feed.original_url)
                .as_deref()
                .and_then(|u| validate_http_url(u).ok())
                .map(|u| u.to_string());
            if let Some(url) = &feed_url
                && !seen.insert(url.clone())
            {
                continue;
            }
            out.push(DirectoryShow {
                source: "podcastIndexFull".to_owned(),
                itunes_id: feed.itunes_id.and_then(IdValue::into_string),
                title,
                author: feed
                    .author
                    .or(feed.owner_name)
                    .unwrap_or_default()
                    .trim()
                    .to_owned(),
                feed_url,
                artwork_url: feed
                    .image
                    .or(feed.artwork)
                    .as_deref()
                    .and_then(|u| validate_http_url(u).ok())
                    .map(|u| u.to_string()),
                genre: None,
                episode_count: feed.episode_count,
            });
            if out.len() >= MAX_RESULTS {
                break;
            }
        }
        self.remember_search(cache_key, out.clone());
        out.truncate(limit);
        Ok(out)
    }

    /// Resolves an Apple Podcasts collection id to a show (including its RSS
    /// `feed_url`). Used for pasted `podcasts.apple.com/.../id123` links.
    pub async fn lookup_apple_id(&self, id: &str) -> Result<Option<DirectoryShow>, PodcastError> {
        require_net(&self.net)?;
        let id = id.trim();
        if id.is_empty() || id.len() > 32 || !id.chars().all(|c| c.is_ascii_digit()) {
            return Err(PodcastError::InvalidUrl("invalid Apple podcast id".into()));
        }
        if let Some(hit) = self
            .lookup_cache
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(id)
            .filter(|(at, _)| at.elapsed() < LOOKUP_TTL)
            .map(|(_, v)| v.clone())
        {
            return Ok(hit);
        }
        let apple = self.fetch_itunes_lookup(id).await;
        let found = match apple {
            Ok(Some(show)) => Some(show),
            _ => self
                .fetch_index_lookup(id)
                .await
                .map_err(|e| log::debug!("Podcast Index lookup failed: {e}"))
                .ok()
                .flatten(),
        };
        let mut cache = self.lookup_cache.lock().unwrap_or_else(|e| e.into_inner());
        if cache.len() >= CACHE_MAX_ENTRIES {
            cache.clear();
        }
        cache.insert(id.to_owned(), (Instant::now(), found.clone()));
        Ok(found)
    }

    fn cached_search(&self, key: &str, ttl: Duration) -> Option<Vec<DirectoryShow>> {
        let guard = self.cache.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .get(key)
            .filter(|(at, _)| at.elapsed() < ttl)
            .map(|(_, v)| v.clone())
    }

    fn remember_search(&self, key: String, results: Vec<DirectoryShow>) {
        let mut guard = self.cache.lock().unwrap_or_else(|e| e.into_inner());
        if guard.len() >= CACHE_MAX_ENTRIES {
            guard.clear();
        }
        guard.insert(key, (Instant::now(), results));
    }

    async fn fetch_itunes_search(
        &self,
        term: &str,
        limit: u32,
    ) -> Result<Vec<DirectoryShow>, PodcastError> {
        self.check_rate()?;
        let url = format!("{}/search", self.itunes_base);
        let resp = self
            .http
            .get(url)
            .query(&[
                ("media", "podcast"),
                ("entity", "podcast"),
                ("term", term),
                ("limit", &limit.to_string()),
            ])
            .send()
            .await?;
        if !resp.status().is_success() {
            return Err(PodcastError::Http(format!(
                "iTunes search returned HTTP {}",
                resp.status()
            )));
        }
        let body: RawResponse = read_json_limited(resp, MAX_RESPONSE_BYTES)
            .await
            .map_err(body_error)?;
        Ok(map_results(body, "apple"))
    }

    async fn fetch_itunes_lookup(&self, id: &str) -> Result<Option<DirectoryShow>, PodcastError> {
        self.check_rate()?;
        let url = format!("{}/lookup", self.itunes_base);
        let resp = self
            .http
            .get(url)
            .query(&[("id", id), ("entity", "podcast")])
            .send()
            .await?;
        if !resp.status().is_success() {
            return Err(PodcastError::Http(format!(
                "iTunes lookup returned HTTP {}",
                resp.status()
            )));
        }
        let body: RawResponse = read_json_limited(resp, MAX_RESPONSE_BYTES)
            .await
            .map_err(body_error)?;
        Ok(map_results(body, "apple").into_iter().next())
    }

    async fn fetch_index_search(&self, term: &str) -> Result<Vec<DirectoryShow>, PodcastError> {
        self.check_rate()?;
        let url = format!("{}/search", self.index_base);
        let resp = self.http.get(url).query(&[("term", term)]).send().await?;
        if !resp.status().is_success() {
            return Err(PodcastError::Http(format!(
                "Podcast Index search returned HTTP {}",
                resp.status()
            )));
        }
        let body: RawResponse = read_json_limited(resp, MAX_RESPONSE_BYTES)
            .await
            .map_err(body_error)?;
        let mut results = map_results(body, "podcastIndex");
        results.truncate(MAX_RESULTS);
        Ok(results)
    }

    async fn fetch_index_lookup(&self, id: &str) -> Result<Option<DirectoryShow>, PodcastError> {
        self.check_rate()?;
        let url = format!("{}/lookup", self.index_base);
        let resp = self
            .http
            .get(url)
            .query(&[("id", id), ("entity", "podcast")])
            .send()
            .await?;
        if !resp.status().is_success() {
            return Err(PodcastError::Http(format!(
                "Podcast Index lookup returned HTTP {}",
                resp.status()
            )));
        }
        let body: RawResponse = read_json_limited(resp, MAX_RESPONSE_BYTES)
            .await
            .map_err(body_error)?;
        Ok(map_results(body, "podcastIndex").into_iter().next())
    }
}

#[derive(Debug, Deserialize)]
struct FullResponse {
    #[serde(default)]
    feeds: Vec<FullFeed>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct FullFeed {
    #[serde(default)]
    title: Option<String>,
    #[serde(default)]
    url: Option<String>,
    #[serde(default)]
    original_url: Option<String>,
    #[serde(default)]
    image: Option<String>,
    #[serde(default)]
    artwork: Option<String>,
    #[serde(default)]
    author: Option<String>,
    #[serde(default)]
    owner_name: Option<String>,
    #[serde(default)]
    episode_count: Option<u32>,
    #[serde(default)]
    itunes_id: Option<IdValue>,
}

#[derive(Debug, Deserialize)]
struct RawResponse {
    #[serde(default)]
    results: Vec<RawShow>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawShow {
    #[serde(default)]
    collection_id: Option<IdValue>,
    #[serde(default)]
    collection_name: Option<String>,
    #[serde(default)]
    track_name: Option<String>,
    #[serde(default)]
    artist_name: Option<String>,
    #[serde(default)]
    feed_url: Option<String>,
    #[serde(default, rename = "artworkUrl600")]
    artwork_url600: Option<String>,
    #[serde(default, rename = "artworkUrl100")]
    artwork_url100: Option<String>,
    #[serde(default)]
    primary_genre_name: Option<String>,
    #[serde(default)]
    track_count: Option<u32>,
}

#[derive(Debug, Deserialize)]
#[serde(untagged)]
enum IdValue {
    Number(i64),
    Text(String),
}

impl IdValue {
    fn into_string(self) -> Option<String> {
        match self {
            IdValue::Number(n) => Some(n.to_string()),
            IdValue::Text(s) => {
                let s = s.trim().to_owned();
                (!s.is_empty()).then_some(s)
            }
        }
    }
}

fn map_results(body: RawResponse, source: &str) -> Vec<DirectoryShow> {
    let mut out = Vec::new();
    let mut seen_feeds: std::collections::HashSet<String> = std::collections::HashSet::new();
    for raw in body.results {
        let feed_url = raw
            .feed_url
            .as_deref()
            .and_then(|u| validate_http_url(u).ok())
            .map(|u| u.to_string());
        if let Some(url) = &feed_url
            && !seen_feeds.insert(url.clone())
        {
            continue;
        }
        let title = raw
            .collection_name
            .or(raw.track_name)
            .unwrap_or_default()
            .trim()
            .to_owned();
        if title.is_empty() {
            continue;
        }
        out.push(DirectoryShow {
            source: source.to_owned(),
            itunes_id: raw.collection_id.and_then(IdValue::into_string),
            title,
            author: raw.artist_name.unwrap_or_default().trim().to_owned(),
            feed_url,
            artwork_url: raw
                .artwork_url600
                .or(raw.artwork_url100)
                .as_deref()
                .and_then(|u| validate_http_url(u).ok())
                .map(|u| u.to_string()),
            genre: raw
                .primary_genre_name
                .map(|g| g.trim().to_owned())
                .filter(|g| !g.is_empty()),
            episode_count: raw.track_count,
        });
        if out.len() >= MAX_RESULTS {
            break;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::net::Feature;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn serve_canned(status: &str, body: &str, hits: Arc<AtomicUsize>) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let body = body.to_owned();
        let status = status.to_owned();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { break };
                let mut buf = [0u8; 4096];
                let _ = stream.read(&mut buf);
                hits.fetch_add(1, Ordering::SeqCst);
                let response = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(response.as_bytes());
            }
        });
        format!("http://{addr}")
    }

    fn apple_body() -> &'static str {
        r#"{"resultCount":1,"results":[{"collectionId":12345,"collectionName":"Show A","artistName":"Author","feedUrl":"https://example.com/a.xml","artworkUrl600":"https://example.com/art.jpg","primaryGenreName":"Tech","trackCount":12}]}"#
    }

    #[tokio::test]
    async fn apple_search_maps_and_caches() {
        let hits = Arc::new(AtomicUsize::new(0));
        let base = serve_canned("200 OK", apple_body(), Arc::clone(&hits));
        let dir = DirectoryClient::with_bases(
            Arc::new(NetPolicy::default()),
            &base,
            "http://127.0.0.1:1",
        )
        .unwrap();
        let first = dir.search("show", 10).await.unwrap();
        assert_eq!(first.len(), 1);
        assert_eq!(first[0].itunes_id.as_deref(), Some("12345"));
        assert_eq!(
            first[0].feed_url.as_deref(),
            Some("https://example.com/a.xml")
        );
        assert_eq!(first[0].source, "apple");
        let second = dir.search("SHOW", 10).await.unwrap();
        assert_eq!(second, first);
        assert_eq!(hits.load(Ordering::SeqCst), 1, "second search hits cache");
    }

    #[tokio::test]
    async fn falls_back_to_podcast_index_when_apple_is_empty() {
        let apple_hits = Arc::new(AtomicUsize::new(0));
        let index_hits = Arc::new(AtomicUsize::new(0));
        let apple = serve_canned("200 OK", r#"{"resultCount":0,"results":[]}"#, apple_hits);
        let index = serve_canned("200 OK", apple_body(), index_hits);
        let dir =
            DirectoryClient::with_bases(Arc::new(NetPolicy::default()), &apple, &index).unwrap();
        let results = dir.search("x", 5).await.unwrap();
        assert_eq!(results.len(), 1);
        assert_eq!(results[0].source, "podcastIndex");
    }

    #[tokio::test]
    async fn offline_and_disabled_are_refused() {
        let net = Arc::new(NetPolicy::default());
        let dir = DirectoryClient::new(net.clone()).unwrap();
        net.set_offline(true);
        assert!(matches!(
            dir.lookup_apple_id("1").await,
            Err(PodcastError::Disabled(_))
        ));
        net.set_offline(false);
        net.set_feature(Feature::Podcasts, false);
        assert!(matches!(
            dir.search("x", 5).await,
            Err(PodcastError::Disabled(_))
        ));
        assert!(dir.lookup_apple_id("../etc").await.is_err());
    }

    #[tokio::test]
    async fn byok_full_search_signs_request_and_maps_feeds() {
        use sha1::{Digest, Sha1};
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_clone = Arc::clone(&hits);
        let seen = Arc::new(std::sync::Mutex::new(Vec::<(String, String, String)>::new()));
        let seen_clone = Arc::clone(&seen);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { break };
                let mut raw = String::new();
                let mut buf = [0u8; 4096];
                loop {
                    let n = stream.read(&mut buf).unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    raw.push_str(&String::from_utf8_lossy(&buf[..n]));
                    if raw.contains("\r\n\r\n") {
                        break;
                    }
                }
                hits_clone.fetch_add(1, Ordering::SeqCst);
                let mut key = String::new();
                let mut date = String::new();
                let mut auth = String::new();
                for line in raw.lines() {
                    if let Some((name, value)) = line.split_once(':') {
                        let value = value.trim().to_owned();
                        match name.trim().to_ascii_lowercase().as_str() {
                            "x-auth-key" => key = value,
                            "x-auth-date" => date = value,
                            "authorization" => auth = value,
                            _ => {}
                        }
                    }
                }
                seen_clone.lock().unwrap().push((key, date, auth));
                let body = r#"{"status":"true","feeds":[{"id":9,"title":"Full Show","url":"https://example.com/full.xml","originalUrl":"https://example.com/orig.xml","image":"https://example.com/art.jpg","author":"Author","itunesId":12345,"episodeCount":9}]}"#;
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(response.as_bytes());
            }
        });
        let dir = DirectoryClient::with_bases(
            Arc::new(NetPolicy::default()),
            "http://127.0.0.1:1",
            &format!("http://{addr}"),
        )
        .unwrap();
        let results = dir
            .search_with_credentials("show", 10, Some("KEY123"), Some("SECRET456"))
            .await
            .unwrap();
        assert_eq!(results.len(), 1);
        assert_eq!(results[0].title, "Full Show");
        assert_eq!(results[0].source, "podcastIndexFull");
        assert_eq!(
            results[0].feed_url.as_deref(),
            Some("https://example.com/full.xml")
        );
        assert_eq!(results[0].itunes_id.as_deref(), Some("12345"));
        assert_eq!(results[0].episode_count, Some(9));
        assert_eq!(hits.load(Ordering::SeqCst), 1);
        let (key, date, auth) = seen.lock().unwrap()[0].clone();
        assert_eq!(key, "KEY123");
        assert!(date.chars().all(|c| c.is_ascii_digit()));
        let mut hasher = Sha1::new();
        hasher.update(format!("KEY123SECRET456{date}").as_bytes());
        let expected: String = hasher
            .finalize()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        assert_eq!(auth, expected);
        // Cached result: same call should not hit the server again.
        let again = dir
            .search_with_credentials("show", 10, Some("KEY123"), Some("SECRET456"))
            .await
            .unwrap();
        assert_eq!(again, results);
        assert_eq!(hits.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn failed_authenticated_search_falls_back_without_leaking_secret() {
        let hits = Arc::new(AtomicUsize::new(0));
        let server = serve_canned(
            "401 Unauthorized",
            r#"{"error":"bad key"}"#,
            Arc::clone(&hits),
        );
        let dir = DirectoryClient::with_bases(
            Arc::new(NetPolicy::default()),
            "http://127.0.0.1:1",
            &server,
        )
        .unwrap();
        // Full API fails (401), then the keyless endpoints fail too because the
        // mock serves 401 for every path; the error must not contain secrets.
        let err = dir
            .search_with_credentials("x", 5, Some("KEY"), Some("TOPSECRET"))
            .await
            .unwrap_err();
        let text = err.to_string();
        assert!(!text.contains("TOPSECRET"));
        assert!(!text.contains("KEY"));
    }

    #[tokio::test]
    async fn lookup_reads_feed_url() {
        let hits = Arc::new(AtomicUsize::new(0));
        let base = serve_canned("200 OK", apple_body(), hits);
        let dir = DirectoryClient::with_bases(
            Arc::new(NetPolicy::default()),
            &base,
            "http://127.0.0.1:1",
        )
        .unwrap();
        let show = dir.lookup_apple_id("12345").await.unwrap().unwrap();
        assert_eq!(show.feed_url.as_deref(), Some("https://example.com/a.xml"));
    }
}
