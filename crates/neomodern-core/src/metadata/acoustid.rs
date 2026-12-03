//! Pure-Rust audio fingerprinting (Chromaprint + Symphonia) and AcoustID
//! lookup client.
//!
//! Zero C/C++ dependencies so Linux, Windows, and Android builds stay
//! self-contained. Decoding is capped at the first 120 seconds of audio
//! (the Chromaprint standard window) and runs on a blocking worker thread.

use super::MetadataError;
use super::musicbrainz::{MbArtist, MbArtistCredit, MbRecording, MbRelease, MbReleaseGroup};
use crate::net::{Feature, NetPolicy, read_text_limited};
use reqwest::{Client, StatusCode};
use rusty_chromaprint::{Configuration, FingerprintCompressor, Fingerprinter};
use serde::Deserialize;
use std::fs::File;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use symphonia::core::codecs::audio::AudioDecoderOptions;
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::formats::probe::Hint;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;

pub const ACOUSTID_BASE_URL: &str = "https://api.acoustid.org/v2/lookup";
const USER_AGENT: &str = concat!(
    "NeoModern/",
    env!("CARGO_PKG_VERSION"),
    " ( https://github.com/r0madeus/neomodern )"
);
/// AcoustID allows up to 3 requests/second per IP; 350ms spacing stays safely under.
const DEFAULT_MIN_INTERVAL: Duration = Duration::from_millis(350);
/// Maximum audio window fed into Chromaprint (120 seconds is AcoustID's standard).
const MAX_FINGERPRINT_SECS: u64 = 120;
/// Largest AcoustID JSON answer we accept.
const MAX_JSON_BYTES: usize = 2 * 1024 * 1024;

/// Compressed Chromaprint fingerprint ready to send to AcoustID.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioFingerprint {
    pub duration_secs: u32,
    pub fingerprint: String,
}

/// Decodes up to 120 seconds of `path` using Symphonia and computes a
/// Chromaprint (algorithm 2) URL-safe base64 fingerprint.
pub fn fingerprint_file(path: &Path) -> Result<AudioFingerprint, MetadataError> {
    let file = File::open(path)?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());

    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }

    let mut format = symphonia::default::get_probe()
        .probe(
            &hint,
            mss,
            FormatOptions::default(),
            MetadataOptions::default(),
        )
        .map_err(|e| MetadataError::Invalid(format!("unable to open audio container: {e}")))?;

    let track = format
        .default_track(symphonia::core::formats::TrackType::Audio)
        .ok_or_else(|| MetadataError::Invalid("no audio track found in file".into()))?;

    let track_id = track.id;
    let audio_params = track
        .codec_params
        .as_ref()
        .and_then(|cp| cp.audio())
        .ok_or_else(|| MetadataError::Invalid("missing audio codec parameters".into()))?
        .clone();

    let container_duration_secs = track
        .num_frames
        .zip(audio_params.sample_rate)
        .filter(|&(_, sr)| sr > 0)
        .map(|(frames, sr)| (frames / u64::from(sr)) as u32)
        .filter(|&s| s > 0);

    let mut decoder = symphonia::default::get_codecs()
        .make_audio_decoder(&audio_params, &AudioDecoderOptions::default())
        .map_err(|e| MetadataError::Invalid(format!("unsupported audio codec: {e}")))?;

    let config = Configuration::preset_test2();
    let mut printer = Fingerprinter::new(&config);
    let mut started = false;
    let mut sample_rate: u32 = 0;
    let mut decoded_frames: u64 = 0;
    let mut max_frames: u64 = u64::MAX;
    let mut interleaved: Vec<i16> = Vec::new();

    loop {
        if decoded_frames >= max_frames {
            break;
        }
        let packet = match format.next_packet() {
            Ok(Some(pkt)) => pkt,
            Ok(None) => break,
            Err(SymphoniaError::IoError(ref e))
                if e.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break;
            }
            Err(SymphoniaError::ResetRequired) => {
                decoder.reset();
                continue;
            }
            Err(_) => break,
        };

        if packet.track_id != track_id {
            continue;
        }

        let decoded = match decoder.decode(&packet) {
            Ok(buf) => buf,
            Err(SymphoniaError::DecodeError(_)) => continue,
            Err(_) => break,
        };

        let spec = decoded.spec();
        let channels = spec.channels().count() as u32;
        let rate = spec.rate();
        if channels == 0 || rate == 0 {
            continue;
        }

        if !started {
            printer
                .start(rate, channels)
                .map_err(|e| MetadataError::Invalid(format!("chromaprint init failed: {e}")))?;
            started = true;
            sample_rate = rate;
            max_frames = u64::from(rate).saturating_mul(MAX_FINGERPRINT_SECS);
        }

        interleaved.clear();
        decoded.copy_to_vec_interleaved::<i16>(&mut interleaved);

        let frames_in_pkt = (interleaved.len() / channels as usize) as u64;
        let remaining = max_frames.saturating_sub(decoded_frames);
        if frames_in_pkt > remaining {
            let take_samples = (remaining as usize).saturating_mul(channels as usize);
            printer.consume(&interleaved[..take_samples.min(interleaved.len())]);
            decoded_frames = max_frames;
            break;
        } else {
            printer.consume(&interleaved);
            decoded_frames = decoded_frames.saturating_add(frames_in_pkt);
        }
    }

    if !started || decoded_frames == 0 {
        return Err(MetadataError::Invalid(
            "no decodable audio frames found for fingerprinting".into(),
        ));
    }

    printer.finish();
    let raw_fp = printer.fingerprint();
    if raw_fp.is_empty() {
        return Err(MetadataError::Invalid(
            "audio clip is too short to generate a fingerprint".into(),
        ));
    }

    let compressed = FingerprintCompressor::from(&config).compress(raw_fp);
    let encoded = base64url_encode(&compressed);

    let decoded_secs = if sample_rate > 0 {
        (decoded_frames / u64::from(sample_rate)) as u32
    } else {
        0
    };
    let duration_secs = container_duration_secs
        .or_else(|| {
            lofty::read_from_path(path)
                .ok()
                .map(|tf| {
                    lofty::prelude::AudioFile::properties(&tf)
                        .duration()
                        .as_secs() as u32
                })
                .filter(|&s| s > 0)
        })
        .unwrap_or(decoded_secs)
        .max(1);

    Ok(AudioFingerprint {
        duration_secs,
        fingerprint: encoded,
    })
}

/// URL-safe base64 encoding without padding (AcoustID / Chromaprint format).
pub(crate) fn base64url_encode(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
    for chunk in input.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let triple = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((triple >> 18) & 0x3F) as usize] as char);
        out.push(TABLE[((triple >> 12) & 0x3F) as usize] as char);
        if chunk.len() > 1 {
            out.push(TABLE[((triple >> 6) & 0x3F) as usize] as char);
        }
        if chunk.len() > 2 {
            out.push(TABLE[(triple & 0x3F) as usize] as char);
        }
    }
    out
}

// ---------------------------------------------------------------------
// AcoustID HTTP client & tolerant JSON shapes
// ---------------------------------------------------------------------

#[derive(Debug, Clone)]
pub struct AcoustIdConfig {
    pub base_url: String,
    pub min_interval: Duration,
}

impl Default for AcoustIdConfig {
    fn default() -> Self {
        Self {
            base_url: ACOUSTID_BASE_URL.into(),
            min_interval: DEFAULT_MIN_INTERVAL,
        }
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
struct AcoustIdResponse {
    status: String,
    error: Option<AcoustIdApiError>,
    results: Vec<AcoustIdResult>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
struct AcoustIdApiError {
    code: i32,
    message: String,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
struct AcoustIdResult {
    score: f64,
    recordings: Vec<AcoustIdRecording>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
struct AcoustIdRecording {
    id: String,
    title: String,
    duration: Option<f64>,
    artists: Vec<AcoustIdArtist>,
    releasegroups: Vec<AcoustIdReleaseGroup>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
struct AcoustIdArtist {
    id: String,
    name: String,
    joinphrase: String,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
struct AcoustIdReleaseGroup {
    id: String,
    title: String,
    #[serde(rename = "type")]
    primary_type: Option<String>,
    secondarytypes: Vec<String>,
    releases: Vec<AcoustIdRelease>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
struct AcoustIdRelease {
    id: String,
    title: String,
    country: Option<String>,
    date: Option<AcoustIdDate>,
    medium_count: Option<u32>,
    track_count: Option<u32>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
struct AcoustIdDate {
    year: Option<i32>,
    month: Option<u32>,
    day: Option<u32>,
}

impl AcoustIdDate {
    fn to_iso(&self) -> Option<String> {
        let y = self.year?;
        match (self.month, self.day) {
            (Some(m), Some(d)) => Some(format!("{y:04}-{m:02}-{d:02}")),
            (Some(m), None) => Some(format!("{y:04}-{m:02}")),
            _ => Some(format!("{y:04}")),
        }
    }
}

/// One AcoustID recording match translated into MusicBrainz shapes so it plugs
/// directly into `MetadataService`'s candidate builder, preview, apply, and undo.
#[derive(Debug, Clone)]
pub struct AcoustIdMatch {
    pub score: u8,
    pub recording: MbRecording,
}

pub struct AcoustIdClient {
    http: Client,
    cfg: AcoustIdConfig,
    net: Arc<NetPolicy>,
    last: Mutex<Option<Instant>>,
}

impl AcoustIdClient {
    pub fn new(net: Arc<NetPolicy>) -> Result<Self, MetadataError> {
        Self::with_config(AcoustIdConfig::default(), net)
    }

    pub fn with_config(cfg: AcoustIdConfig, net: Arc<NetPolicy>) -> Result<Self, MetadataError> {
        let http = crate::net::client_builder()
            .user_agent(USER_AGENT)
            .timeout(Duration::from_secs(15))
            .build()?;
        Ok(Self {
            http,
            cfg,
            net,
            last: Mutex::new(None),
        })
    }

    async fn wait_slot(&self) {
        let wait = {
            let mut last = self.last.lock().unwrap_or_else(|e| e.into_inner());
            let now = Instant::now();
            match *last {
                Some(prev) => {
                    let next = prev + self.cfg.min_interval;
                    if next > now {
                        *last = Some(next);
                        next - now
                    } else {
                        *last = Some(now);
                        Duration::ZERO
                    }
                }
                None => {
                    *last = Some(now);
                    Duration::ZERO
                }
            }
        };
        if !wait.is_zero() {
            tokio::time::sleep(wait).await;
        }
    }

    /// Queries AcoustID for `fp` using `api_key` and returns scored recordings.
    pub async fn lookup(
        &self,
        api_key: &str,
        fp: &AudioFingerprint,
    ) -> Result<Vec<AcoustIdMatch>, MetadataError> {
        if !self.net.allowed(Feature::Metadata) {
            return Err(MetadataError::Disabled);
        }
        let key = api_key.trim();
        if key.is_empty() {
            return Err(MetadataError::Invalid(
                "AcoustID API key is not configured. Add a free key in Settings → Library & Metadata."
                    .into(),
            ));
        }

        self.wait_slot().await;

        let encoded_key: String = key
            .bytes()
            .map(|b| {
                if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
                    (b as char).to_string()
                } else {
                    format!("%{b:02X}")
                }
            })
            .collect();
        let form_body = format!(
            "client={encoded_key}&duration={}&fingerprint={}&meta=recordings+releasegroups+releases+compress",
            fp.duration_secs, fp.fingerprint
        );

        let resp = self
            .http
            .post(&self.cfg.base_url)
            .header(
                reqwest::header::CONTENT_TYPE,
                "application/x-www-form-urlencoded",
            )
            .body(form_body)
            .send()
            .await?;

        let status = resp.status();
        let body = read_text_limited(resp, MAX_JSON_BYTES).await?;
        if status != StatusCode::OK {
            if let Ok(parsed) = serde_json::from_str::<AcoustIdResponse>(&body)
                && let Some(err) = parsed.error
                && !err.message.is_empty()
            {
                return Err(MetadataError::Invalid(format!(
                    "AcoustID error ({}): {}",
                    err.code, err.message
                )));
            }
            return Err(MetadataError::Status(status.as_u16()));
        }

        parse_acoustid_response(&body)
    }
}

pub(crate) fn parse_acoustid_response(body: &str) -> Result<Vec<AcoustIdMatch>, MetadataError> {
    let parsed: AcoustIdResponse = serde_json::from_str(body)?;
    if parsed.status != "ok" {
        if let Some(err) = parsed.error {
            return Err(MetadataError::Invalid(format!(
                "AcoustID error ({}): {}",
                err.code, err.message
            )));
        }
        return Err(MetadataError::Invalid(
            "AcoustID returned an error status".into(),
        ));
    }

    let mut out = Vec::new();
    let mut seen_recordings = std::collections::HashSet::new();

    for result in parsed.results {
        let score = (result.score.clamp(0.0, 1.0) * 100.0).round() as u8;
        for rec in result.recordings {
            if rec.id.is_empty() || rec.title.is_empty() || !seen_recordings.insert(rec.id.clone())
            {
                continue;
            }
            let artist_credit: Vec<MbArtistCredit> = rec
                .artists
                .iter()
                .map(|a| MbArtistCredit {
                    name: a.name.clone(),
                    joinphrase: a.joinphrase.clone(),
                    artist: MbArtist {
                        id: a.id.clone(),
                        name: a.name.clone(),
                    },
                })
                .collect();

            let mut releases = Vec::new();
            for rg in rec.releasegroups {
                let mb_rg = MbReleaseGroup {
                    id: rg.id.clone(),
                    primary_type: rg.primary_type.clone(),
                    secondary_types: rg.secondarytypes.clone(),
                };
                if rg.releases.is_empty() {
                    releases.push(MbRelease {
                        id: rg.id.clone(),
                        title: rg.title.clone(),
                        status: Some("Official".into()),
                        release_group: Some(mb_rg),
                        artist_credit: artist_credit.clone(),
                        ..MbRelease::default()
                    });
                } else {
                    for rel in rg.releases {
                        releases.push(MbRelease {
                            id: rel.id,
                            title: if rel.title.is_empty() {
                                rg.title.clone()
                            } else {
                                rel.title
                            },
                            status: Some("Official".into()),
                            date: rel.date.and_then(|d| d.to_iso()),
                            country: rel.country,
                            release_group: Some(mb_rg.clone()),
                            artist_credit: artist_credit.clone(),
                            ..MbRelease::default()
                        });
                    }
                }
            }

            if releases.is_empty() {
                continue;
            }

            out.push(AcoustIdMatch {
                score,
                recording: MbRecording {
                    id: rec.id,
                    title: rec.title,
                    length: rec.duration.map(|d| (d * 1000.0).round() as u64),
                    score: Some(u32::from(score)),
                    artist_credit,
                    releases,
                },
            });
        }
    }

    out.sort_by_key(|m| std::cmp::Reverse(m.score));
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f32::consts::PI;

    #[test]
    fn base64url_encodes_without_padding() {
        assert_eq!(base64url_encode(b""), "");
        assert_eq!(base64url_encode(b"f"), "Zg");
        assert_eq!(base64url_encode(b"fo"), "Zm8");
        assert_eq!(base64url_encode(b"foo"), "Zm9v");
        assert_eq!(base64url_encode(&[0xfb, 0xff, 0xfe]), "-__-");
    }

    #[test]
    fn fingerprints_generated_wav_deterministically() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("tone.wav");

        let spec = hound::WavSpec {
            channels: 2,
            sample_rate: 44_100,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        };
        let mut writer = hound::WavWriter::create(&path, spec).unwrap();
        // 4 seconds of rich multi-harmonic audio so Chromaprint produces sub-fingerprints.
        let total_frames = 44_100 * 4;
        for i in 0..total_frames {
            let t = i as f32 / 44_100.0;
            let sample = (0.3 * (2.0 * PI * 440.0 * t).sin()
                + 0.25 * (2.0 * PI * 554.37 * t).sin()
                + 0.2 * (2.0 * PI * 659.25 * t).sin())
                * i16::MAX as f32;
            let s = sample as i16;
            writer.write_sample(s).unwrap();
            writer.write_sample(s).unwrap();
        }
        writer.finalize().unwrap();

        let fp1 = fingerprint_file(&path).unwrap();
        let fp2 = fingerprint_file(&path).unwrap();

        assert_eq!(fp1, fp2);
        assert_eq!(fp1.duration_secs, 4);
        assert!(!fp1.fingerprint.is_empty());
        assert!(!fp1.fingerprint.contains('='));
    }

    #[test]
    fn parses_acoustid_lookup_response() {
        let json = r#"{
            "status": "ok",
            "results": [{
                "id": "aid-1",
                "score": 0.94,
                "recordings": [{
                    "id": "rec-123",
                    "title": "Nude",
                    "duration": 255.0,
                    "artists": [{"id": "art-1", "name": "Radiohead"}],
                    "releasegroups": [{
                        "id": "rg-1",
                        "title": "In Rainbows",
                        "type": "Album",
                        "releases": [{
                            "id": "rel-1",
                            "title": "In Rainbows",
                            "country": "GB",
                            "date": {"year": 2007, "month": 10, "day": 10}
                        }]
                    }]
                }]
            }]
        }"#;

        let matches = parse_acoustid_response(json).unwrap();
        assert_eq!(matches.len(), 1);
        assert_eq!(matches[0].score, 94);
        assert_eq!(matches[0].recording.title, "Nude");
        assert_eq!(matches[0].recording.length, Some(255_000));
        assert_eq!(matches[0].recording.releases[0].title, "In Rainbows");
        assert_eq!(
            matches[0].recording.releases[0].date.as_deref(),
            Some("2007-10-10")
        );
    }

    #[test]
    fn surfaces_acoustid_api_errors() {
        let json = r#"{"status":"error","error":{"code":4,"message":"invalid API key"}}"#;
        let err = parse_acoustid_response(json).unwrap_err();
        assert!(err.to_string().contains("invalid API key"));
    }
}
