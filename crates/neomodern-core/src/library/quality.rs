//! Audio quality scoring and duplicate track detection.
//!
//! Computes a deterministic 0-100 quality score and tier label from a track's
//! codec, bit depth, sample rate, and bitrate (extracted via `lofty` during
//! library scan or on-demand analysis), and groups duplicate tracks by
//! normalized `(title, primary_artist)` so the user can review and keep the
//! highest-quality copy without ever auto-deleting files.

use lofty::file::{AudioFile, FileType, TaggedFileExt};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::Path;

/// Extracted technical audio properties for a track.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioQualityInfo {
    pub codec: Option<String>,
    pub bitrate_kbps: Option<u32>,
    pub sample_rate_hz: Option<u32>,
    pub bit_depth: Option<u8>,
    pub channels: Option<u8>,
    pub quality_score: Option<u8>,
}

/// Summary of audio quality across the local library.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct QualitySummary {
    pub total_tracks: u64,
    pub analyzed_tracks: u64,
    pub unanalyzed_tracks: u64,
    pub hi_res_count: u64,
    pub lossless_count: u64,
    pub high_count: u64,
    pub standard_count: u64,
    pub low_count: u64,
    pub duplicate_groups: u64,
    pub extra_duplicate_tracks: u64,
    pub reclaimable_bytes: u64,
    pub verified_lossless_count: u64,
    pub suspect_transcode_count: u64,
    pub padded_bit_depth_count: u64,
    pub unverified_lossless_count: u64,
}

/// A single copy inside a [`DuplicateGroup`].
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DuplicateTrack {
    pub id: i64,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub path: String,
    pub duration_ms: Option<u64>,
    pub file_size: u64,
    pub codec: String,
    pub bitrate_kbps: Option<u32>,
    pub sample_rate_hz: Option<u32>,
    pub bit_depth: Option<u8>,
    pub quality_score: u8,
    pub quality_tier: String,
    pub recommended_keep: bool,
    pub hidden: bool,
    pub pcm_verdict: Option<String>,
    pub pcm_cutoff_hz: Option<u32>,
    pub pcm_effective_bits: Option<u8>,
    pub pcm_dr_db: Option<f32>,
    pub pcm_clipping_pct: Option<f32>,
    pub pcm_spectrum_bins: Vec<u8>,
}

/// Two or more tracks in the library that represent the same recording.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DuplicateGroup {
    pub key: String,
    pub display_title: String,
    pub display_artist: String,
    pub tracks: Vec<DuplicateTrack>,
}

/// Canonical short codec label from `lofty::file::FileType` and file extension.
pub fn codec_label(file_type: FileType, path: &Path) -> String {
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_uppercase())
        .unwrap_or_default();
    match file_type {
        FileType::Flac => "FLAC".to_owned(),
        FileType::Wav => "WAV".to_owned(),
        FileType::Aiff => "AIFF".to_owned(),
        FileType::Ape => "APE".to_owned(),
        FileType::WavPack => "WV".to_owned(),
        FileType::Opus => "OPUS".to_owned(),
        FileType::Vorbis => "OGG".to_owned(),
        FileType::Mpeg => "MP3".to_owned(),
        FileType::Mpc => "MPC".to_owned(),
        FileType::Speex => "SPX".to_owned(),
        FileType::Mp4 => {
            if ext == "ALAC" {
                "ALAC".to_owned()
            } else {
                "AAC".to_owned()
            }
        }
        _ => {
            if !ext.is_empty() {
                ext
            } else {
                "AUDIO".to_owned()
            }
        }
    }
}

/// Returns true when the codec is lossless (PCM, FLAC, ALAC, DSD, etc.).
pub fn is_lossless_codec(codec: &str) -> bool {
    matches!(
        codec.to_ascii_uppercase().as_str(),
        "FLAC" | "ALAC" | "WAV" | "AIFF" | "AIF" | "APE" | "WV" | "TTA" | "DSD" | "DSF" | "DFF"
    )
}

/// Detects ALAC stored inside an MP4/M4A container without misclassifying
/// multichannel (5.1/7.1) high-bitrate AAC as lossless.
fn detect_mp4_alac(
    codec: &str,
    bit_depth: Option<u8>,
    channels: Option<u8>,
    bitrate_kbps: Option<u32>,
) -> bool {
    if codec != "AAC" {
        return false;
    }
    if bit_depth.is_some() {
        return true;
    }
    channels.unwrap_or(2) <= 2 && bitrate_kbps.is_some_and(|b| b >= 550)
}

/// Extract audio quality properties from a `lofty` `TaggedFile` and path.
pub fn extract_from_tagged(tagged: &lofty::file::TaggedFile, path: &Path) -> AudioQualityInfo {
    let props = tagged.properties();
    let mut codec = codec_label(tagged.file_type(), path);
    let bitrate_kbps = props.audio_bitrate().or_else(|| props.overall_bitrate());
    let sample_rate_hz = props.sample_rate();
    let bit_depth = props.bit_depth();
    let channels = props.channels();

    if detect_mp4_alac(&codec, bit_depth, channels, bitrate_kbps) {
        codec = "ALAC".to_owned();
    }

    let score = compute_quality_score(&codec, bitrate_kbps, sample_rate_hz, bit_depth);
    AudioQualityInfo {
        codec: Some(codec),
        bitrate_kbps,
        sample_rate_hz,
        bit_depth,
        channels,
        quality_score: Some(score),
    }
}

/// Read audio properties directly from disk for backfill analysis.
pub fn probe_file(path: &Path) -> AudioQualityInfo {
    if let Ok(tagged) = lofty::read_from_path(path) {
        return extract_from_tagged(&tagged, path);
    }
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_uppercase())
        .unwrap_or_else(|| "AUDIO".to_owned());
    let score = compute_quality_score(&ext, None, None, None);
    AudioQualityInfo {
        codec: Some(ext),
        bitrate_kbps: None,
        sample_rate_hz: None,
        bit_depth: None,
        channels: None,
        quality_score: Some(score),
    }
}

/// Deterministic quality score in `0..=100`.
pub fn compute_quality_score(
    codec: &str,
    bitrate_kbps: Option<u32>,
    sample_rate_hz: Option<u32>,
    bit_depth: Option<u8>,
) -> u8 {
    let upper = codec.to_ascii_uppercase();
    if is_lossless_codec(&upper) {
        if matches!(upper.as_str(), "DSD" | "DSF" | "DFF") {
            return 99;
        }
        let sr = sample_rate_hz.unwrap_or(44_100);
        let bd = bit_depth.unwrap_or(16);
        if bd >= 24 || sr >= 88_200 {
            let bonus = u8::from(bd >= 24) + u8::from(sr >= 88_200);
            return (96 + bonus).min(100);
        }
        if sr >= 44_100 && bd >= 16 {
            // Treat 16/44.1 (CD) and 16/48 equally so video-resampled 48 kHz
            // files do not outrank genuine 44.1 kHz CD rips.
            return 90;
        }
        return 84;
    }

    // Lossy codecs: apply perceptual efficiency factor so Opus 160 kbps
    // scores comparably to MP3 220+ kbps.
    let efficiency = match upper.as_str() {
        "OPUS" => 1.35_f32,
        "AAC" | "M4A" | "M4B" | "OGG" | "OGA" | "VORBIS" | "MPC" => 1.15_f32,
        _ => 1.0_f32,
    };

    let Some(kbps) = bitrate_kbps.filter(|&b| b > 0) else {
        return match upper.as_str() {
            "OPUS" | "AAC" | "M4A" | "OGG" | "OGA" => 58,
            "MP3" => 52,
            _ => 45,
        };
    };

    let eff = (kbps as f32) * efficiency;
    if eff >= 300.0 {
        (75.0 + ((eff - 300.0) / 30.0).min(7.0)).round() as u8
    } else if eff >= 220.0 {
        (64.0 + ((eff - 220.0) / 8.0).min(10.0)).round() as u8
    } else if eff >= 160.0 {
        (50.0 + ((eff - 160.0) / 4.6).min(13.0)).round() as u8
    } else if eff >= 112.0 {
        (35.0 + ((eff - 112.0) / 3.4).min(14.0)).round() as u8
    } else {
        (15.0 + (eff / 5.8).min(19.0)).round() as u8
    }
}

/// Human-readable quality tier key from score.
pub fn quality_tier(score: u8) -> &'static str {
    match score {
        96..=100 => "hi_res",
        84..=95 => "lossless",
        64..=83 => "high",
        50..=63 => "standard",
        _ => "low",
    }
}

/// Normalize a track title for duplicate grouping and playlist matching.
///
/// Strips common noise suffixes (`(Official Video)`, `[Remastered 2020]`,
/// `(feat. ...)`) and collapses punctuation/whitespace.
pub fn normalize_title(raw: &str) -> String {
    let mut s = strip_noise_brackets(raw);
    // Also strip trailing " - Remastered..." or " - Official..."
    for sep in [" - ", " – ", " — "] {
        if let Some((head, tail)) = s.rsplit_once(sep)
            && is_noise_segment(tail)
            && !head.trim().is_empty()
        {
            s = head.to_owned();
        }
    }
    collapse_alnum(&s)
}

/// Normalize the primary artist name for duplicate grouping.
pub fn normalize_primary_artist(raw: &str) -> String {
    let trimmed = raw.trim();
    // Strip YouTube auto-generated " - Topic" suffix.
    let without_topic = trimmed
        .strip_suffix(" - Topic")
        .or_else(|| trimmed.strip_suffix(" - topic"))
        .unwrap_or(trimmed);
    let primary = super::db::split_artists(without_topic)
        .into_iter()
        .next()
        .unwrap_or_else(|| without_topic.to_owned());
    collapse_alnum(&primary)
}

fn strip_noise_brackets(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let chars: Vec<char> = s.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        let open = chars[i];
        if open == '(' || open == '[' {
            let close = if open == '(' { ')' } else { ']' };
            if let Some(rel_end) = chars[i + 1..].iter().position(|&c| c == close) {
                let inner: String = chars[i + 1..i + 1 + rel_end].iter().collect();
                if is_noise_segment(&inner) {
                    i = i + 2 + rel_end;
                    continue;
                }
            }
        }
        out.push(open);
        i += 1;
    }
    out
}

fn is_noise_segment(seg: &str) -> bool {
    let lower = seg.trim().to_ascii_lowercase();
    if lower.is_empty() {
        return true;
    }
    const KEYWORDS: &[&str] = &[
        "feat.",
        "feat ",
        "ft.",
        "ft ",
        "featuring ",
        "official video",
        "official audio",
        "official music video",
        "official lyric",
        "lyric video",
        "lyrics",
        "audio",
        "hd",
        "4k",
        "hq",
        "remaster",
        "remastered",
        "explicit",
        "clean",
        "radio edit",
        "album version",
        "single version",
        "topic",
    ];
    KEYWORDS.iter().any(|k| lower.contains(k))
}

fn collapse_alnum(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut last_space = true;
    for ch in s.to_lowercase().chars() {
        if ch.is_alphanumeric() {
            out.push(ch);
            last_space = false;
        } else if !last_space {
            out.push(' ');
            last_space = true;
        }
    }
    out.trim().to_owned()
}

/// Raw track record fed into [`group_duplicates`].
#[derive(Debug, Clone, Default)]
pub struct DuplicateCandidate {
    pub id: i64,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub path: String,
    pub duration_ms: Option<u64>,
    pub file_size: u64,
    pub codec: Option<String>,
    pub bitrate_kbps: Option<u32>,
    pub sample_rate_hz: Option<u32>,
    pub bit_depth: Option<u8>,
    pub quality_score: Option<u8>,
    pub hidden: bool,
    pub pcm_verdict: Option<String>,
    pub pcm_cutoff_hz: Option<u32>,
    pub pcm_effective_bits: Option<u8>,
    pub pcm_dr_db: Option<f32>,
    pub pcm_clipping_pct: Option<f32>,
    pub pcm_spectrum_bins: Vec<u8>,
}

/// Returns true when a track title or album explicitly marks a remastered edition
/// so the duplicates manager does not conflate distinct masters (e.g. an original
/// dynamic CD master vs a brickwalled 24-bit remaster).
fn is_remaster_edition(title: &str, album: &str) -> bool {
    let t = title.to_ascii_lowercase();
    let a = album.to_ascii_lowercase();
    t.contains("remaster") || a.contains("remaster")
}

/// Group duplicate candidates by normalized `(primary_artist, title, edition)`
/// and rank each group from highest to lowest audio quality.
pub fn group_duplicates(candidates: Vec<DuplicateCandidate>) -> Vec<DuplicateGroup> {
    let mut buckets: HashMap<String, Vec<DuplicateCandidate>> = HashMap::new();
    for c in candidates {
        let title_key = normalize_title(&c.title);
        if title_key.is_empty() {
            continue;
        }
        let artist_key = normalize_primary_artist(&c.artist);
        let edition = if is_remaster_edition(&c.title, &c.album) {
            "remaster"
        } else {
            "orig"
        };
        let key = format!("{artist_key}\u{0}{title_key}\u{0}{edition}");
        buckets.entry(key).or_default().push(c);
    }

    let mut groups: Vec<DuplicateGroup> = buckets
        .into_iter()
        .filter(|(_, items)| items.len() >= 2)
        .map(|(key, items)| {
            let mut tracks: Vec<DuplicateTrack> = items
                .into_iter()
                .map(|c| {
                    let codec = c.codec.unwrap_or_else(|| {
                        Path::new(&c.path)
                            .extension()
                            .and_then(|e| e.to_str())
                            .map(|e| e.to_ascii_uppercase())
                            .unwrap_or_else(|| "AUDIO".to_owned())
                    });
                    let base_score = c.quality_score.unwrap_or_else(|| {
                        compute_quality_score(&codec, c.bitrate_kbps, c.sample_rate_hz, c.bit_depth)
                    });
                    let effective_score = super::pcm_verify::effective_duplicate_score(
                        base_score,
                        c.pcm_verdict.as_deref(),
                    );
                    DuplicateTrack {
                        id: c.id,
                        title: c.title,
                        artist: c.artist,
                        album: c.album,
                        path: c.path,
                        duration_ms: c.duration_ms,
                        file_size: c.file_size,
                        quality_tier: quality_tier(effective_score).to_owned(),
                        codec,
                        bitrate_kbps: c.bitrate_kbps,
                        sample_rate_hz: c.sample_rate_hz,
                        bit_depth: c.bit_depth,
                        quality_score: effective_score,
                        recommended_keep: false,
                        hidden: c.hidden,
                        pcm_verdict: c.pcm_verdict,
                        pcm_cutoff_hz: c.pcm_cutoff_hz,
                        pcm_effective_bits: c.pcm_effective_bits,
                        pcm_dr_db: c.pcm_dr_db,
                        pcm_clipping_pct: c.pcm_clipping_pct,
                        pcm_spectrum_bins: c.pcm_spectrum_bins,
                    }
                })
                .collect();

            tracks.sort_by(|a, b| {
                b.quality_score
                    .cmp(&a.quality_score)
                    .then_with(|| is_lossless_codec(&b.codec).cmp(&is_lossless_codec(&a.codec)))
                    .then_with(|| b.bitrate_kbps.cmp(&a.bitrate_kbps))
                    .then_with(|| b.sample_rate_hz.cmp(&a.sample_rate_hz))
                    .then_with(|| b.file_size.cmp(&a.file_size))
                    .then_with(|| a.id.cmp(&b.id))
            });
            if let Some(best) = tracks.first_mut() {
                best.recommended_keep = true;
            }
            let display_title = tracks.first().map(|t| t.title.clone()).unwrap_or_default();
            let display_artist = tracks.first().map(|t| t.artist.clone()).unwrap_or_default();
            DuplicateGroup {
                key,
                display_title,
                display_artist,
                tracks,
            }
        })
        .collect();

    groups.sort_by(|a, b| {
        b.tracks
            .len()
            .cmp(&a.tracks.len())
            .then_with(|| {
                a.display_artist
                    .to_lowercase()
                    .cmp(&b.display_artist.to_lowercase())
            })
            .then_with(|| {
                a.display_title
                    .to_lowercase()
                    .cmp(&b.display_title.to_lowercase())
            })
    });
    groups
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lossless_and_hires_rank_above_lossy() {
        let hi_res = compute_quality_score("FLAC", Some(2800), Some(96_000), Some(24));
        let cd_flac = compute_quality_score("FLAC", Some(950), Some(44_100), Some(16));
        let dat_flac = compute_quality_score("FLAC", Some(1000), Some(48_000), Some(16));
        let mp3_320 = compute_quality_score("MP3", Some(320), Some(44_100), None);
        let opus_160 = compute_quality_score("OPUS", Some(160), Some(48_000), None);
        let mp3_128 = compute_quality_score("MP3", Some(128), Some(44_100), None);

        assert!(hi_res > cd_flac);
        assert_eq!(cd_flac, dat_flac);
        assert!(cd_flac > mp3_320);
        assert!(mp3_320 > opus_160);
        assert!(opus_160 > mp3_128);
        assert_eq!(quality_tier(hi_res), "hi_res");
        assert_eq!(quality_tier(cd_flac), "lossless");
        assert_eq!(quality_tier(mp3_320), "high");
        assert_eq!(quality_tier(mp3_128), "low");
    }

    #[test]
    fn multichannel_aac_is_not_misclassified_as_alac() {
        assert!(!detect_mp4_alac("AAC", None, Some(6), Some(640)));
        assert!(detect_mp4_alac("AAC", Some(16), Some(2), Some(900)));
        assert!(detect_mp4_alac("AAC", None, Some(2), Some(850)));
        assert!(!detect_mp4_alac("AAC", None, Some(2), Some(256)));
    }

    #[test]
    fn normalizes_remaster_and_youtube_noise() {
        assert_eq!(
            normalize_title("Deli Divane (Official Audio)"),
            "deli divane"
        );
        assert_eq!(
            normalize_title("Deli Divane [Remastered 2022]"),
            "deli divane"
        );
        assert_eq!(normalize_title("Starboy (feat. Daft Punk)"), "starboy");
        assert_eq!(normalize_primary_artist("Buray - Topic"), "buray");
        assert_eq!(
            normalize_primary_artist("The Weeknd feat. Daft Punk"),
            "the weeknd"
        );
    }

    #[test]
    fn groups_duplicates_and_marks_best_copy() {
        let groups = group_duplicates(vec![
            DuplicateCandidate {
                id: 1,
                title: "Song A (Official Audio)".into(),
                artist: "Artist X".into(),
                album: "Album 1".into(),
                path: "/music/song_a.mp3".into(),
                duration_ms: Some(200_000),
                file_size: 4_000_000,
                codec: Some("MP3".into()),
                bitrate_kbps: Some(128),
                sample_rate_hz: Some(44_100),
                bit_depth: None,
                quality_score: None,
                hidden: false,
                ..Default::default()
            },
            DuplicateCandidate {
                id: 2,
                title: "Song A".into(),
                artist: "Artist X".into(),
                album: "Album 1".into(),
                path: "/music/song_a.flac".into(),
                duration_ms: Some(200_500),
                file_size: 28_000_000,
                codec: Some("FLAC".into()),
                bitrate_kbps: Some(980),
                sample_rate_hz: Some(44_100),
                bit_depth: Some(16),
                quality_score: None,
                hidden: false,
                ..Default::default()
            },
            DuplicateCandidate {
                id: 3,
                title: "Unique Song".into(),
                artist: "Artist Y".into(),
                album: "Album 2".into(),
                path: "/music/unique.mp3".into(),
                duration_ms: Some(180_000),
                file_size: 5_000_000,
                codec: Some("MP3".into()),
                bitrate_kbps: Some(320),
                sample_rate_hz: Some(44_100),
                bit_depth: None,
                quality_score: None,
                hidden: false,
                ..Default::default()
            },
        ]);

        assert_eq!(groups.len(), 1);
        assert_eq!(groups[0].tracks.len(), 2);
        assert_eq!(groups[0].tracks[0].id, 2);
        assert!(groups[0].tracks[0].recommended_keep);
        assert_eq!(groups[0].tracks[1].id, 1);
        assert!(!groups[0].tracks[1].recommended_keep);
    }

    #[test]
    fn keeps_original_and_remaster_separate_in_duplicates() {
        let groups = group_duplicates(vec![
            DuplicateCandidate {
                id: 10,
                title: "Classic Track".into(),
                artist: "Band Z".into(),
                album: "Original Album (1991)".into(),
                path: "/music/orig.flac".into(),
                duration_ms: Some(240_000),
                file_size: 25_000_000,
                codec: Some("FLAC".into()),
                bitrate_kbps: Some(900),
                sample_rate_hz: Some(44_100),
                bit_depth: Some(16),
                quality_score: None,
                hidden: false,
                ..Default::default()
            },
            DuplicateCandidate {
                id: 11,
                title: "Classic Track (2020 Remaster)".into(),
                artist: "Band Z".into(),
                album: "Original Album (2020 Remaster)".into(),
                path: "/music/remaster.flac".into(),
                duration_ms: Some(240_000),
                file_size: 80_000_000,
                codec: Some("FLAC".into()),
                bitrate_kbps: Some(2800),
                sample_rate_hz: Some(96_000),
                bit_depth: Some(24),
                quality_score: None,
                hidden: false,
                ..Default::default()
            },
        ]);

        assert!(groups.is_empty());
    }
}
