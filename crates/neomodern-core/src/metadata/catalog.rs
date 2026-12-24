//! Keyless public metadata catalogs (iTunes Search + Deezer).
//!
//! Both APIs are free, require no account, and cover Turkish and global
//! releases. Used by the post-download metadata chain to check title
//! hypotheses and to fill artist, title, album, year, track number, genre and
//! a 1000×1000 cover. Every request respects `NetPolicy` (`Feature::Metadata`).

use super::MetadataError;
use crate::net::{Feature, NetPolicy, client_builder, read_json_limited};
use reqwest::Url;
use serde::Deserialize;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const MAX_RESPONSE_BYTES: usize = 2 * 1024 * 1024;
const SEARCH_LIMIT: u32 = 10;
/// Catalog answers are cached briefly: repeated opens of the same track or
/// "Review tags" dialog should not hit iTunes/Deezer again.
const CACHE_TTL: Duration = Duration::from_secs(6 * 60 * 60);
const CACHE_MAX_ENTRIES: usize = 512;
const USER_AGENT: &str = concat!(
    "NeoModern/",
    env!("CARGO_PKG_VERSION"),
    " (https://github.com/r0madeus/neomodern)"
);

type Result<T> = std::result::Result<T, MetadataError>;

/// Base URLs of the two catalog providers (overridable in tests).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CatalogConfig {
    pub itunes_base_url: String,
    pub deezer_base_url: String,
}

impl Default for CatalogConfig {
    fn default() -> Self {
        Self {
            itunes_base_url: "https://itunes.apple.com".to_owned(),
            deezer_base_url: "https://api.deezer.com".to_owned(),
        }
    }
}

/// One song hit from iTunes or Deezer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CatalogHit {
    /// Stable id used as the candidate key (`itunes:123`, `deezer:456`).
    pub source_id: String,
    pub source: &'static str,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub year: Option<i32>,
    pub track_no: Option<u32>,
    pub genre: Option<String>,
    pub cover_url: Option<String>,
    pub duration_ms: Option<u64>,
}

/// Trims, collapses whitespace and capitalises the first letter of a genre
/// name so the same genre is stored consistently.
pub fn normalize_genre(raw: &str) -> Option<String> {
    let collapsed = raw.split_whitespace().collect::<Vec<_>>().join(" ");
    if collapsed.is_empty() {
        return None;
    }
    let mut chars = collapsed.chars();
    let first = chars.next()?;
    let mut out = String::with_capacity(collapsed.len());
    out.extend(first.to_uppercase());
    out.push_str(chars.as_str());
    Some(out)
}

/// Client for the two keyless catalogs.
pub struct CatalogClient {
    /// `None` for a disabled client (hermetic tests); never touches the network.
    http: Option<reqwest::Client>,
    net: Arc<NetPolicy>,
    cfg: CatalogConfig,
    cache: Mutex<HashMap<String, (Instant, Vec<CatalogHit>)>>,
}

impl CatalogClient {
    pub fn new(net: Arc<NetPolicy>, cfg: CatalogConfig) -> Result<Self> {
        let http = client_builder()
            .user_agent(USER_AGENT)
            .connect_timeout(Duration::from_secs(5))
            .timeout(Duration::from_secs(10))
            .build()?;
        Ok(Self {
            http: Some(http),
            net,
            cfg,
            cache: Mutex::new(HashMap::new()),
        })
    }

    /// A client that never touches the network (hermetic MusicBrainz tests).
    pub fn disabled(net: Arc<NetPolicy>) -> Self {
        Self {
            http: None,
            net,
            cfg: CatalogConfig::default(),
            cache: Mutex::new(HashMap::new()),
        }
    }

    /// Shares the app-level internet switches.
    pub fn with_policy(mut self, net: Arc<NetPolicy>) -> Self {
        self.net = net;
        self
    }

    fn http(&self) -> Result<&reqwest::Client> {
        self.net
            .require(Feature::Metadata)
            .map_err(|_| MetadataError::Disabled)?;
        self.http.as_ref().ok_or(MetadataError::Disabled)
    }

    /// Searches both catalogs; errors in one provider never hide the other.
    /// Returns an empty list when offline, the feature is off, or no hit.
    pub async fn search(&self, artist: &str, title: &str) -> Vec<CatalogHit> {
        if self.http.is_none() || !self.net.allowed(Feature::Metadata) {
            return Vec::new();
        }
        let term = format!("{} {}", artist.trim(), title.trim())
            .trim()
            .to_owned();
        if term.is_empty() {
            return Vec::new();
        }
        let key = term.to_lowercase();
        {
            let cache = self.cache.lock().unwrap_or_else(|e| e.into_inner());
            if let Some((at, hits)) = cache.get(&key)
                && at.elapsed() < CACHE_TTL
            {
                return hits.clone();
            }
        }
        let (itunes, deezer) = tokio::join!(self.search_itunes(&term), self.search_deezer(&term));
        let mut out = Vec::new();
        match itunes {
            Ok(mut hits) => out.append(&mut hits),
            Err(e) => log::debug!("iTunes catalog search failed: {e}"),
        }
        match deezer {
            Ok(mut hits) => out.append(&mut hits),
            Err(e) => log::debug!("Deezer catalog search failed: {e}"),
        }
        // Cache non-empty answers so repeated lookups of the same track stop
        // hitting the network (empty answers may be transient errors).
        if !out.is_empty() {
            let mut cache = self.cache.lock().unwrap_or_else(|e| e.into_inner());
            if cache.len() >= CACHE_MAX_ENTRIES {
                cache.retain(|_, (at, _)| at.elapsed() < CACHE_TTL);
                if cache.len() >= CACHE_MAX_ENTRIES {
                    cache.clear();
                }
            }
            cache.insert(key, (Instant::now(), out.clone()));
        }
        out
    }

    async fn search_itunes(&self, term: &str) -> Result<Vec<CatalogHit>> {
        let limit = SEARCH_LIMIT.to_string();
        let url = build_url(
            &self.cfg.itunes_base_url,
            "/search",
            &[
                ("term", term),
                ("entity", "song"),
                ("media", "music"),
                ("limit", &limit),
            ],
        )?;
        let resp = self
            .http()?
            .get(url)
            .header("Accept", "application/json")
            .send()
            .await?
            .error_for_status()?;
        let body: ItunesResponse = read_json_limited(resp, MAX_RESPONSE_BYTES).await?;
        Ok(body
            .results
            .into_iter()
            .filter_map(ItunesItem::into_hit)
            .collect())
    }

    async fn search_deezer(&self, term: &str) -> Result<Vec<CatalogHit>> {
        let limit = SEARCH_LIMIT.to_string();
        let url = build_url(
            &self.cfg.deezer_base_url,
            "/search",
            &[("q", term), ("limit", &limit)],
        )?;
        let resp = self
            .http()?
            .get(url)
            .header("Accept", "application/json")
            .send()
            .await?
            .error_for_status()?;
        let body: DeezerResponse = read_json_limited(resp, MAX_RESPONSE_BYTES).await?;
        Ok(body
            .data
            .into_iter()
            .filter_map(DeezerItem::into_hit)
            .collect())
    }
}

fn build_url(base: &str, path: &str, query: &[(&str, &str)]) -> Result<Url> {
    let mut url = Url::parse(&format!("{}{}", base.trim_end_matches('/'), path))
        .map_err(|_| MetadataError::Invalid("invalid catalog base URL".into()))?;
    url.query_pairs_mut().extend_pairs(query.iter().copied());
    Ok(url)
}

fn is_http_url(s: &str) -> bool {
    Url::parse(s)
        .ok()
        .is_some_and(|u| matches!(u.scheme(), "http" | "https") && u.host_str().is_some())
}

/// iTunes artwork URLs use a size token (`100x100bb.jpg`); ask for 1000×1000.
pub fn upscale_itunes_artwork(url: &str) -> String {
    let up = url
        .replace("100x100bb", "1000x1000bb")
        .replace("100x100-75", "1000x1000-75");
    if up == url && url.contains("/100x100.") {
        url.replace("/100x100.", "/1000x1000bb.")
    } else {
        up
    }
}

// ---------------------------------------------------------------------
// iTunes Search JSON
// ---------------------------------------------------------------------

#[derive(Debug, Default, Deserialize)]
struct ItunesResponse {
    #[serde(default)]
    results: Vec<ItunesItem>,
}

#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct ItunesItem {
    track_id: Option<u64>,
    track_name: Option<String>,
    artist_name: Option<String>,
    collection_name: Option<String>,
    release_date: Option<String>,
    track_number: Option<u32>,
    primary_genre_name: Option<String>,
    artwork_url_100: Option<String>,
    track_time_millis: Option<u64>,
}

impl ItunesItem {
    fn into_hit(self) -> Option<CatalogHit> {
        let title = self.track_name?.trim().to_owned();
        if title.is_empty() {
            return None;
        }
        let artist = self.artist_name.unwrap_or_default().trim().to_owned();
        let album = self.collection_name.unwrap_or_default().trim().to_owned();
        let year = super::scoring::year_of(self.release_date.as_deref());
        let source_id = match self.track_id {
            Some(id) => format!("itunes:{id}"),
            None => format!(
                "itunes:{}:{}",
                super::scoring::normalize(&artist),
                super::scoring::normalize(&title)
            ),
        };
        Some(CatalogHit {
            source_id,
            source: "iTunes",
            title,
            artist,
            album,
            year,
            track_no: self.track_number,
            genre: self.primary_genre_name.as_deref().and_then(normalize_genre),
            cover_url: self
                .artwork_url_100
                .filter(|u| is_http_url(u))
                .map(|u| upscale_itunes_artwork(&u)),
            duration_ms: self.track_time_millis,
        })
    }
}

// ---------------------------------------------------------------------
// Deezer search JSON
// ---------------------------------------------------------------------

#[derive(Debug, Default, Deserialize)]
struct DeezerResponse {
    #[serde(default)]
    data: Vec<DeezerItem>,
}

#[derive(Debug, Default, Deserialize)]
struct DeezerItem {
    id: Option<u64>,
    title: Option<String>,
    duration: Option<u64>,
    artist: Option<DeezerArtist>,
    album: Option<DeezerAlbum>,
}

#[derive(Debug, Default, Deserialize)]
struct DeezerArtist {
    name: Option<String>,
}

#[derive(Debug, Default, Deserialize)]
struct DeezerAlbum {
    title: Option<String>,
    cover_xl: Option<String>,
    cover_big: Option<String>,
}

impl DeezerItem {
    fn into_hit(self) -> Option<CatalogHit> {
        let title = self.title?.trim().to_owned();
        if title.is_empty() {
            return None;
        }
        let artist = self
            .artist
            .and_then(|a| a.name)
            .unwrap_or_default()
            .trim()
            .to_owned();
        let album = self
            .album
            .as_ref()
            .and_then(|a| a.title.clone())
            .unwrap_or_default();
        let album = album.trim().to_owned();
        let cover_url = self
            .album
            .and_then(|a| a.cover_xl.or(a.cover_big))
            .filter(|u| is_http_url(u));
        // `self.album` is moved above; nothing uses it afterwards.
        let source_id = match self.id {
            Some(id) => format!("deezer:{id}"),
            None => format!(
                "deezer:{}:{}",
                super::scoring::normalize(&artist),
                super::scoring::normalize(&title)
            ),
        };
        Some(CatalogHit {
            source_id,
            source: "Deezer",
            title,
            artist,
            album,
            year: None,
            track_no: None,
            genre: None,
            cover_url,
            duration_ms: self.duration.map(|s| s.saturating_mul(1000)),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn serve_once(body: &str, hits: Arc<AtomicUsize>) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let body = body.to_owned();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { break };
                let mut buf = [0u8; 4096];
                let _ = stream.read(&mut buf);
                hits.fetch_add(1, Ordering::SeqCst);
                let raw = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(raw.as_bytes());
            }
        });
        format!("http://{addr}")
    }

    #[test]
    fn searches_both_catalogs_and_normalizes_fields() {
        let itunes_hits = Arc::new(AtomicUsize::new(0));
        let deezer_hits = Arc::new(AtomicUsize::new(0));
        let itunes = serve_once(
            r#"{"resultCount":1,"results":[{"trackId":42,"trackName":"Time","artistName":"Pink Floyd","collectionName":"The Dark Side of the Moon","releaseDate":"1973-03-01T12:00:00Z","trackNumber":4,"primaryGenreName":"rock","artworkUrl100":"https://img.example.invalid/100x100bb.jpg","trackTimeMillis":413000}]}"#,
            Arc::clone(&itunes_hits),
        );
        let deezer = serve_once(
            r#"{"data":[{"id":99,"title":"Time","duration":414,"artist":{"name":"Pink Floyd"},"album":{"title":"The Dark Side of the Moon","cover_xl":"https://img.example.invalid/xl.jpg"}}]}"#,
            Arc::clone(&deezer_hits),
        );
        let cfg = CatalogConfig {
            itunes_base_url: itunes,
            deezer_base_url: deezer,
        };
        let client = CatalogClient::new(Arc::new(NetPolicy::default()), cfg).unwrap();
        let hits = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(client.search("Pink Floyd", "Time"));
        assert_eq!(itunes_hits.load(Ordering::SeqCst), 1);
        assert_eq!(deezer_hits.load(Ordering::SeqCst), 1);
        assert_eq!(hits.len(), 2);
        let it = &hits[0];
        assert_eq!(it.source, "iTunes");
        assert_eq!(it.source_id, "itunes:42");
        assert_eq!(
            (it.title.as_str(), it.artist.as_str()),
            ("Time", "Pink Floyd")
        );
        assert_eq!(it.album, "The Dark Side of the Moon");
        assert_eq!(it.year, Some(1973));
        assert_eq!(it.track_no, Some(4));
        assert_eq!(it.genre.as_deref(), Some("Rock"));
        assert_eq!(
            it.cover_url.as_deref(),
            Some("https://img.example.invalid/1000x1000bb.jpg")
        );
        assert_eq!(it.duration_ms, Some(413_000));
        let dz = &hits[1];
        assert_eq!(dz.source, "Deezer");
        assert_eq!(dz.source_id, "deezer:99");
        assert_eq!(dz.duration_ms, Some(414_000));
        assert_eq!(
            dz.cover_url.as_deref(),
            Some("https://img.example.invalid/xl.jpg")
        );
    }

    #[test]
    fn repeated_catalog_searches_are_cached() {
        let itunes_hits = Arc::new(AtomicUsize::new(0));
        let deezer_hits = Arc::new(AtomicUsize::new(0));
        let itunes = serve_once(
            r#"{"results":[{"trackId":1,"trackName":"Time","artistName":"Pink Floyd"}]}"#,
            Arc::clone(&itunes_hits),
        );
        let deezer = serve_once(
            r#"{"data":[{"id":1,"title":"Time","duration":1,"artist":{"name":"Pink Floyd"},"album":{"title":"X"}}]}"#,
            Arc::clone(&deezer_hits),
        );
        let cfg = CatalogConfig {
            itunes_base_url: itunes,
            deezer_base_url: deezer,
        };
        let client = CatalogClient::new(Arc::new(NetPolicy::default()), cfg).unwrap();
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        assert_eq!(rt.block_on(client.search("Pink Floyd", "Time")).len(), 2);
        assert_eq!(itunes_hits.load(Ordering::SeqCst), 1);
        assert_eq!(deezer_hits.load(Ordering::SeqCst), 1);
        // Same query, different case: served from the cache.
        assert_eq!(rt.block_on(client.search("pink floyd", "TIME")).len(), 2);
        assert_eq!(itunes_hits.load(Ordering::SeqCst), 1);
        assert_eq!(deezer_hits.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn catalog_search_is_gated_by_the_metadata_switch_and_offline_mode() {
        let hits = Arc::new(AtomicUsize::new(0));
        let mock = serve_once("{}", Arc::clone(&hits));
        let cfg = CatalogConfig {
            itunes_base_url: mock.clone(),
            deezer_base_url: mock,
        };
        let policy = Arc::new(NetPolicy::default());
        let client = CatalogClient::new(Arc::clone(&policy), cfg).unwrap();
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        policy.set_feature(Feature::Metadata, false);
        assert!(rt.block_on(client.search("a", "b")).is_empty());
        policy.set_feature(Feature::Metadata, true);
        policy.set_offline(true);
        assert!(rt.block_on(client.search("a", "b")).is_empty());
        assert_eq!(hits.load(Ordering::SeqCst), 0);

        // Disabled clients never hit the network either.
        let disabled = CatalogClient::disabled(Arc::new(NetPolicy::default()));
        assert!(rt.block_on(disabled.search("a", "b")).is_empty());
        assert_eq!(hits.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn bad_provider_responses_are_ignored_without_failing_the_other() {
        let hits = Arc::new(AtomicUsize::new(0));
        let broken = serve_once("not json", Arc::clone(&hits));
        let good = serve_once(
            r#"{"data":[{"id":7,"title":"Parça","duration":100,"artist":{"name":"Sanatçı"},"album":{"title":"Albüm"}}]}"#,
            Arc::clone(&hits),
        );
        let cfg = CatalogConfig {
            itunes_base_url: broken,
            deezer_base_url: good,
        };
        let client = CatalogClient::new(Arc::new(NetPolicy::default()), cfg).unwrap();
        let out = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(client.search("Sanatçı", "Parça"));
        assert_eq!(out.len(), 1);
        assert_eq!(out[0].artist, "Sanatçı");
        assert_eq!(out[0].duration_ms, Some(100_000));
    }

    #[test]
    fn genre_normalization_and_artwork_upscaling() {
        assert_eq!(
            normalize_genre("  rock   pop ").as_deref(),
            Some("Rock pop")
        );
        assert_eq!(normalize_genre("R&B").as_deref(), Some("R&B"));
        assert_eq!(normalize_genre("   "), None);
        assert_eq!(
            upscale_itunes_artwork("https://x/a/100x100bb.jpg"),
            "https://x/a/1000x1000bb.jpg"
        );
        assert_eq!(
            upscale_itunes_artwork("https://x/a/100x100.jpg"),
            "https://x/a/1000x1000bb.jpg"
        );
    }
}
