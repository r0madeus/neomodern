//! Local Jam (decision K27, `docs/JAM.md`): friends on the same Wi-Fi add
//! songs from their phones to what the computer plays.
//!
//! - `host` – the computer's side: the Jam's code, its guests (in memory
//!   only) and the guest-mode session loop;
//! - `guest` – the phone's side: joining, the guest session, search and add.
//!
//! This file holds the messages inside a guest session. They are a closed
//! list separate from `protocol::Msg`: a guest that sends anything else
//! (a remote command, a sync message, an unknown type) is disconnected.

pub mod guest;
pub mod host;
pub mod listen_together;

use serde::{Deserialize, Serialize};

/// Largest message a guest may send (allows 32 KiB base64 audio upload chunks).
pub const MAX_GUEST_MESSAGE: usize = 64 * 1024;
/// Maximum audio file size a guest may upload to the Jam queue (25 MiB).
pub const MAX_UPLOAD_BYTES: u64 = 25 * 1024 * 1024;
/// Longest search query, in characters.
pub const MAX_QUERY_CHARS: usize = 100;
/// Most search results per page.
pub const MAX_SEARCH_PAGE: usize = 30;
/// Most "up next" entries in a Jam state.
pub const MAX_UP_NEXT: usize = 30;
/// Longest guest name shown, in characters.
pub const MAX_GUEST_NAME_CHARS: usize = 40;
/// Search offsets beyond this are refused.
const MAX_OFFSET: usize = 10_000_000;
/// Longest title / artist / album / name the guest accepts, in bytes.
const MAX_TEXT_BYTES: usize = 1024;

/// Allowed audio file extensions for guest-uploaded local tracks.
pub fn is_allowed_upload_ext(ext: &str) -> bool {
    matches!(
        ext.to_ascii_lowercase().as_str(),
        "mp3" | "m4a" | "ogg" | "opus" | "flac" | "wav" | "aac" | "webm" | "wma"
    )
}

/// Returns `true` when `upload_id` is a safe identifier (1..=64 ASCII
/// alphanumeric, `-`, or `_` chars; prevents any path traversal).
pub fn is_valid_upload_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 64
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

/// Guest → host. Every command carries an `id`; the answer has the same one.
// `deny_unknown_fields` on every variant: an extra field is refused.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub enum JamCmd {
    /// Answered with `jamState`. The guest also sends it as its keep-alive.
    JamState { id: u32 },
    /// Answered with `jamResults` (or `jamDone` with an error).
    JamSearch {
        id: u32,
        query: String,
        offset: usize,
        limit: usize,
    },
    /// Answered with `jamDone`.
    JamAdd { id: u32, track_id: i64 },
    /// Clock synchronization ping for Listen Together mode; answered with `jamPong`.
    JamPing { id: u32, client_time_ms: i64 },
    /// Fetches an encrypted chunk of the host's currently playing audio file
    /// when Listen Together is enabled and the guest lacks a local copy.
    JamAudioChunk { id: u32, offset: u64, len: u32 },
    /// Searches online catalogs through the host; answered with `jamOnlineResults`.
    JamOnlineSearch {
        id: u32,
        query: String,
        limit: usize,
    },
    /// Resolves & caches an online track on the host and appends it to the queue.
    JamAddOnline {
        id: u32,
        source_id: String,
        external_id: String,
        title: String,
        artist: String,
        duration_ms: Option<u64>,
    },
    /// Uploads one encrypted audio chunk from a guest's local library to the host's
    /// temporary Jam folder; when the last chunk completes, the host appends the
    /// track to its queue and replies `jamDone`.
    JamUploadChunk {
        id: u32,
        upload_id: String,
        title: String,
        artist: String,
        ext: String,
        total_bytes: u64,
        offset: u64,
        data_b64: String,
    },
}

impl JamCmd {
    /// Parses and validates one received guest message.
    pub fn parse(bytes: &[u8]) -> Result<Self, String> {
        if bytes.len() > MAX_GUEST_MESSAGE {
            return Err("guest message too large".into());
        }
        let cmd: Self = serde_json::from_slice(bytes).map_err(|e| format!("bad message: {e}"))?;
        cmd.validate()?;
        Ok(cmd)
    }

    pub fn validate(&self) -> Result<(), &'static str> {
        match self {
            Self::JamState { .. } | Self::JamPing { .. } => Ok(()),
            Self::JamSearch {
                query,
                offset,
                limit,
                ..
            } => {
                if query.chars().count() > MAX_QUERY_CHARS || query.chars().any(char::is_control) {
                    Err("bad search query")
                } else if *offset > MAX_OFFSET || *limit == 0 || *limit > MAX_SEARCH_PAGE {
                    Err("search page out of range")
                } else {
                    Ok(())
                }
            }
            Self::JamAdd { track_id, .. } if *track_id <= 0 => Err("bad track id"),
            Self::JamAdd { .. } => Ok(()),
            Self::JamAudioChunk { len, .. } => {
                if *len == 0 || (*len as usize) > listen_together::MAX_AUDIO_CHUNK_BYTES {
                    Err("audio chunk size out of range")
                } else {
                    Ok(())
                }
            }
            Self::JamOnlineSearch { query, limit, .. } => {
                if query.trim().is_empty()
                    || query.chars().count() > MAX_QUERY_CHARS
                    || query.chars().any(char::is_control)
                {
                    Err("bad online search query")
                } else if *limit == 0 || *limit > MAX_SEARCH_PAGE {
                    Err("search limit out of range")
                } else {
                    Ok(())
                }
            }
            Self::JamAddOnline {
                source_id,
                external_id,
                title,
                artist,
                ..
            } => {
                if source_id.trim().is_empty()
                    || external_id.trim().is_empty()
                    || !text_ok(source_id)
                    || !text_ok(external_id)
                    || !text_ok(title)
                    || !text_ok(artist)
                {
                    Err("bad online track")
                } else {
                    Ok(())
                }
            }
            Self::JamUploadChunk {
                upload_id,
                title,
                artist,
                ext,
                total_bytes,
                offset,
                data_b64,
                ..
            } => {
                if !is_valid_upload_id(upload_id) {
                    Err("bad upload id")
                } else if !text_ok(title) || !text_ok(artist) {
                    Err("bad upload metadata")
                } else if !is_allowed_upload_ext(ext) {
                    Err("unsupported upload audio format")
                } else if *total_bytes == 0 || *total_bytes > MAX_UPLOAD_BYTES {
                    Err("upload size out of range")
                } else if *offset > *total_bytes {
                    Err("upload offset out of range")
                } else if data_b64.len() > listen_together::MAX_AUDIO_CHUNK_BYTES * 2 {
                    Err("upload chunk too large")
                } else {
                    Ok(())
                }
            }
        }
    }

    pub fn id(&self) -> u32 {
        match *self {
            Self::JamState { id }
            | Self::JamSearch { id, .. }
            | Self::JamAdd { id, .. }
            | Self::JamPing { id, .. }
            | Self::JamAudioChunk { id, .. }
            | Self::JamOnlineSearch { id, .. }
            | Self::JamAddOnline { id, .. }
            | Self::JamUploadChunk { id, .. } => id,
        }
    }

    /// The same command with request id `id`.
    pub fn with_id(self, id: u32) -> Self {
        match self {
            Self::JamState { .. } => Self::JamState { id },
            Self::JamSearch {
                query,
                offset,
                limit,
                ..
            } => Self::JamSearch {
                id,
                query,
                offset,
                limit,
            },
            Self::JamAdd { track_id, .. } => Self::JamAdd { id, track_id },
            Self::JamPing { client_time_ms, .. } => Self::JamPing { id, client_time_ms },
            Self::JamAudioChunk { offset, len, .. } => Self::JamAudioChunk { id, offset, len },
            Self::JamOnlineSearch { query, limit, .. } => {
                Self::JamOnlineSearch { id, query, limit }
            }
            Self::JamAddOnline {
                source_id,
                external_id,
                title,
                artist,
                duration_ms,
                ..
            } => Self::JamAddOnline {
                id,
                source_id,
                external_id,
                title,
                artist,
                duration_ms,
            },
            Self::JamUploadChunk {
                upload_id,
                title,
                artist,
                ext,
                total_bytes,
                offset,
                data_b64,
                ..
            } => Self::JamUploadChunk {
                id,
                upload_id,
                title,
                artist,
                ext,
                total_bytes,
                offset,
                data_b64,
            },
        }
    }

    pub fn to_bytes(&self) -> Vec<u8> {
        serde_json::to_vec(self).unwrap_or_default()
    }
}

/// Host → guest.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub enum JamMsg {
    /// The answer to `jamState` (`id` set), or pushed on a change (`id`
    /// `null`), at most 2 per second.
    JamState { id: Option<u32>, state: JamState },
    JamResults {
        id: u32,
        total: u64,
        items: Vec<JamTrack>,
    },
    /// Answer to `jamOnlineSearch`.
    JamOnlineResults { id: u32, items: Vec<JamOnlineTrack> },
    /// The answer to `jamAdd` (and to a refused search): no error = done.
    JamDone { id: u32, error: Option<JamFailure> },
    /// The Jam ended (`removed` false) or the host removed this guest; the
    /// host closes the connection next.
    JamEnded { removed: bool },
    /// Answer to `jamPing` for Listen Together clock offset estimation.
    JamPong {
        id: u32,
        client_time_ms: i64,
        host_time_ms: i64,
    },
    /// Answer to `jamAudioChunk` carrying an encrypted slice of the current track.
    JamAudioChunk {
        id: u32,
        track_key: String,
        ext: String,
        total_bytes: u64,
        offset: u64,
        data_b64: String,
    },
}

impl JamMsg {
    /// Parses and validates one message from the host.
    pub fn parse(bytes: &[u8]) -> Result<Self, String> {
        let msg: Self = serde_json::from_slice(bytes).map_err(|e| format!("bad message: {e}"))?;
        let ok = match &msg {
            Self::JamState { state, .. } => state.valid(),
            Self::JamResults { items, .. } => {
                items.len() <= MAX_SEARCH_PAGE && items.iter().all(JamTrack::valid)
            }
            Self::JamOnlineResults { items, .. } => {
                items.len() <= MAX_SEARCH_PAGE && items.iter().all(JamOnlineTrack::valid)
            }
            Self::JamAudioChunk {
                track_key,
                ext,
                total_bytes,
                offset,
                data_b64,
                ..
            } => {
                text_ok(track_key)
                    && is_allowed_upload_ext(ext)
                    && *total_bytes <= 128 * 1024 * 1024
                    && *offset <= *total_bytes
                    && data_b64.len() <= listen_together::MAX_AUDIO_CHUNK_BYTES * 2
            }
            Self::JamDone { .. } | Self::JamEnded { .. } | Self::JamPong { .. } => true,
        };
        if ok {
            Ok(msg)
        } else {
            Err("bad message from the host".into())
        }
    }

    pub fn to_bytes(&self) -> Vec<u8> {
        serde_json::to_vec(self).unwrap_or_default()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum JamErrorCode {
    /// Too many adds (1 per 5 s, 20 per 10 minutes) or searches (one per
    /// 300 ms), or too many messages.
    RateLimited,
    /// 50 of the songs after the current one already come from guests.
    QueueFull,
    /// No such song in the host's library.
    NotFound,
    JamEnded,
    /// Host has online search/streaming disabled or offline mode active.
    OnlineUnavailable,
    /// Uploaded audio file exceeds the 25 MiB limit.
    UploadTooLarge,
    /// Host failed to receive or enqueue the uploaded audio file.
    UploadFailed,
}

impl JamErrorCode {
    /// What the guest's UI shows.
    pub fn message(self) -> &'static str {
        match self {
            Self::RateLimited => "Not so fast: try again in a few seconds",
            Self::QueueFull => "The queue is full, try later",
            Self::NotFound => "This song is not in the library any more",
            Self::JamEnded => "The Jam has ended",
            Self::OnlineUnavailable => "Online search is not available on this host",
            Self::UploadTooLarge => "This audio file is too large (max 25 MB)",
            Self::UploadFailed => "Could not send this song to the host",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct JamFailure {
    pub code: JamErrorCode,
}

fn default_playback_speed() -> f64 {
    1.0
}

/// What a guest sees of the host's player (the `jamState` answer and the
/// `jam://state` event).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct JamState {
    pub host_name: String,
    pub now_playing: Option<JamNowPlaying>,
    pub playing: bool,
    pub up_next: Vec<JamUpNext>,
    /// True when the host enabled LAN Listen Together (synchronized playback).
    #[serde(default)]
    pub listen_together: bool,
    /// Host playback position in ms at `state_at_host_ms`.
    #[serde(default)]
    pub position_ms: u64,
    /// Host unix timestamp (ms) when `position_ms` was sampled.
    #[serde(default)]
    pub state_at_host_ms: i64,
    /// Host playback speed multiplier (default 1.0).
    #[serde(default = "default_playback_speed")]
    pub playback_speed: f64,
    /// Normalized `artist|title` key for local library matching on guests.
    #[serde(default)]
    pub track_key: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct JamNowPlaying {
    pub title: String,
    pub artist: String,
    pub duration_ms: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct JamUpNext {
    pub title: String,
    pub artist: String,
    pub duration_ms: Option<u64>,
    /// The guest who added it; `None` for the host's own songs.
    pub added_by: Option<String>,
}

/// One search result: no path, no cover.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct JamTrack {
    pub track_id: i64,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: Option<u64>,
}

/// One online search result returned by the host for a Jam guest.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct JamOnlineTrack {
    pub source_id: String,
    pub external_id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: Option<u64>,
}

impl JamOnlineTrack {
    fn valid(&self) -> bool {
        text_ok(&self.source_id)
            && text_ok(&self.external_id)
            && text_ok(&self.title)
            && text_ok(&self.artist)
            && text_ok(&self.album)
    }
}

/// The answer of `jam_search`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct JamSearchPage {
    pub total: u64,
    pub items: Vec<JamTrack>,
}

fn text_ok(s: &str) -> bool {
    s.len() <= MAX_TEXT_BYTES
}

impl JamState {
    fn valid(&self) -> bool {
        text_ok(&self.host_name)
            && self
                .now_playing
                .as_ref()
                .is_none_or(|n| text_ok(&n.title) && text_ok(&n.artist))
            && self.track_key.as_deref().is_none_or(text_ok)
            && self.up_next.len() <= MAX_UP_NEXT
            && self.up_next.iter().all(|u| {
                text_ok(&u.title) && text_ok(&u.artist) && u.added_by.as_deref().is_none_or(text_ok)
            })
    }
}

impl JamTrack {
    fn valid(&self) -> bool {
        text_ok(&self.title) && text_ok(&self.artist) && text_ok(&self.album)
    }
}

/// A guest's display name as the host keeps it: trimmed, control
/// characters dropped, at most 40 characters; "Guest" when empty.
pub fn guest_name(raw: &str) -> String {
    let name: String = raw
        .chars()
        .filter(|c| !c.is_control())
        .collect::<String>()
        .trim()
        .chars()
        .take(MAX_GUEST_NAME_CHARS)
        .collect::<String>()
        .trim_end()
        .to_owned();
    if name.is_empty() {
        "Guest".into()
    } else {
        name
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn jam_online_and_upload_commands_roundtrip_and_validate() {
        let search = JamCmd::JamOnlineSearch {
            id: 7,
            query: "Daft Punk".into(),
            limit: 15,
        };
        let parsed = JamCmd::parse(&search.to_bytes()).expect("valid online search");
        assert_eq!(parsed, search);

        let add = JamCmd::JamAddOnline {
            id: 8,
            source_id: "online".into(),
            external_id: "abc123".into(),
            title: "Instant Crush".into(),
            artist: "Daft Punk".into(),
            duration_ms: Some(337_000),
        };
        assert_eq!(JamCmd::parse(&add.to_bytes()).unwrap(), add);

        let upload = JamCmd::JamUploadChunk {
            id: 9,
            upload_id: "u0123456789abcdef".into(),
            title: "My Track".into(),
            artist: "Local Artist".into(),
            ext: "mp3".into(),
            total_bytes: 1024,
            offset: 0,
            data_b64: "AAAA".into(),
        };
        assert_eq!(JamCmd::parse(&upload.to_bytes()).unwrap(), upload);
    }

    #[test]
    fn jam_upload_rejects_traversal_bad_ext_and_oversize() {
        let traversal = JamCmd::JamUploadChunk {
            id: 1,
            upload_id: "../evil".into(),
            title: "X".into(),
            artist: "Y".into(),
            ext: "mp3".into(),
            total_bytes: 10,
            offset: 0,
            data_b64: "AA==".into(),
        };
        assert!(traversal.validate().is_err());

        let bad_ext = JamCmd::JamUploadChunk {
            id: 2,
            upload_id: "ok123".into(),
            title: "X".into(),
            artist: "Y".into(),
            ext: "exe".into(),
            total_bytes: 10,
            offset: 0,
            data_b64: "AA==".into(),
        };
        assert!(bad_ext.validate().is_err());

        let too_big = JamCmd::JamUploadChunk {
            id: 3,
            upload_id: "ok123".into(),
            title: "X".into(),
            artist: "Y".into(),
            ext: "flac".into(),
            total_bytes: MAX_UPLOAD_BYTES + 1,
            offset: 0,
            data_b64: "AA==".into(),
        };
        assert!(too_big.validate().is_err());
    }
}
