//! Podcast core: RSS/OPML parsing, directory discovery, feed refresh,
//! episode state and downloads.
//!
//! The network side of this module always goes through [`crate::net::NetPolicy`]
//! with [`Feature::Podcasts`]. Feed parsing is bounded and rejects DTDs; see
//! [`feed::parse_feed`]. Storage lives in the library database (schema v23).

pub mod directory;
pub mod discover;
pub mod extras;
pub mod feed;
pub mod opml;
pub mod service;

pub use directory::{DirectoryClient, DirectoryShow};
pub use extras::{Chapter, ParsedTranscript, TranscriptCue, parse_chapters_json, parse_transcript};
pub use feed::{
    AlternateEnclosure, FeedError, ParsedEpisode, ParsedFeed, TranscriptRef, parse_feed,
};
pub use opml::{OpmlSubscription, parse_opml, write_opml};
pub use service::{DEFAULT_REFRESH_SECS, PodcastService, RefreshResult, backoff_secs};

use crate::library::LibraryError;
use crate::net::{DISABLED_MESSAGE, Feature, NetPolicy};
use reqwest::Url;

/// Identifies the app honestly to podcast hosts and directories.
pub const USER_AGENT: &str = concat!(
    "NeoModern/",
    env!("CARGO_PKG_VERSION"),
    " (+https://github.com/r0madeus/neomodern)"
);

/// Largest feed document accepted from the network or OPML import.
pub const MAX_FEED_BYTES: usize = 16 * 1024 * 1024;
/// Largest HTML page fetched only to discover its feed link.
pub const MAX_DISCOVERY_BYTES: usize = 2 * 1024 * 1024;
/// Largest artwork image accepted.
pub const MAX_ARTWORK_BYTES: usize = 5 * 1024 * 1024;
/// Largest single episode file accepted for download (2 GiB).
pub const MAX_EPISODE_BYTES: u64 = 2 * 1024 * 1024 * 1024;
/// Longest URL kept from untrusted input.
pub const MAX_URL_CHARS: usize = 2048;

#[derive(Debug, thiserror::Error)]
pub enum PodcastError {
    #[error("{0}")]
    Disabled(&'static str),
    #[error("invalid URL: {0}")]
    InvalidUrl(String),
    #[error("http error: {0}")]
    Http(String),
    #[error("response is larger than {limit} bytes")]
    TooLarge { limit: usize },
    #[error("feed error: {0}")]
    Feed(#[from] FeedError),
    #[error("not found: {0}")]
    NotFound(String),
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
    #[error("library error: {0}")]
    Library(#[from] LibraryError),
    #[error("{0}")]
    Other(String),
}

impl PodcastError {
    pub fn disabled() -> Self {
        Self::Disabled(DISABLED_MESSAGE)
    }
}

impl From<reqwest::Error> for PodcastError {
    fn from(value: reqwest::Error) -> Self {
        // URLs may carry tracking or signed query tokens; keep them out of
        // error strings that reach logs, the UI and backups.
        Self::Http(value.without_url().to_string())
    }
}

/// Maps a bounded-body error without keeping request URLs in the message.
pub fn body_error(error: crate::net::BodyError) -> PodcastError {
    match error {
        crate::net::BodyError::TooLarge { limit } => PodcastError::TooLarge { limit },
        crate::net::BodyError::Http(e) => PodcastError::from(e),
        crate::net::BodyError::Json(_) => PodcastError::Other("invalid JSON response".into()),
    }
}

/// Requires the podcast network switch (and offline mode off).
pub fn require_net(net: &NetPolicy) -> Result<(), PodcastError> {
    net.require(Feature::Podcasts)
        .map_err(PodcastError::Disabled)
}

/// Validates an absolute `http`/`https` URL without embedded credentials.
pub fn validate_http_url(raw: &str) -> Result<Url, PodcastError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(PodcastError::InvalidUrl("empty URL".into()));
    }
    if trimmed.len() > MAX_URL_CHARS {
        return Err(PodcastError::InvalidUrl("URL is too long".into()));
    }
    let url = Url::parse(trimmed).map_err(|e| PodcastError::InvalidUrl(e.to_string()))?;
    if !matches!(url.scheme(), "http" | "https") {
        return Err(PodcastError::InvalidUrl(format!(
            "unsupported scheme: {}",
            url.scheme()
        )));
    }
    if url.host_str().is_none() {
        return Err(PodcastError::InvalidUrl("missing host".into()));
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err(PodcastError::InvalidUrl(
            "credentials in URL are not allowed".into(),
        ));
    }
    Ok(url)
}

/// Validates `raw`, or resolves it relative to `base` when it is relative.
pub fn resolve_http_url(base: Option<&str>, raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > MAX_URL_CHARS {
        return None;
    }
    if let Ok(url) = validate_http_url(trimmed) {
        return Some(url.to_string());
    }
    let base = base?;
    let base = Url::parse(base).ok()?;
    if !matches!(base.scheme(), "http" | "https") {
        return None;
    }
    let joined = base.join(trimmed).ok()?;
    validate_http_url(joined.as_str())
        .ok()
        .map(|u| u.to_string())
}
