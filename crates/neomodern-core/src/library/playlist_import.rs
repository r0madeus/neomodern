//! Playlist import from M3U/M3U8 and CSV files (Spotify/Exportify,
//! YouTube Music / Google Takeout, and generic track lists).
//!
//! Entries are matched against the local library without any network calls:
//! 1. For M3U entries, exact path and path-suffix matching via [`super::m3u`].
//! 2. Normalized `(primary_artist, title)` matching (stripping `(Official Video)`,
//!    `[Remastered]`, `(feat. ...)`, and ` - Topic` channel suffixes).
//! 3. Secondary artist matching when the source lists multiple artists.
//! 4. Unique normalized-title matching when the source has no artist column.
//!
//! When multiple local copies match (for instance FLAC + MP3), the copy with
//! the highest quality score (and closest duration on ties) is picked.

use super::m3u;
use super::quality::{normalize_primary_artist, normalize_title};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::path::Path;

/// A candidate track in the local library for playlist import matching.
#[derive(Debug, Clone)]
pub struct ImportCandidate {
    pub id: i64,
    pub path: String,
    pub title: String,
    pub artist: String,
    pub duration_ms: Option<u64>,
    pub quality_score: u8,
    pub hidden: bool,
}

/// Preview row showing how a source entry matched a local track.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ImportMatchRow {
    pub source_label: String,
    pub track_id: i64,
    pub matched_title: String,
    pub matched_artist: String,
}

/// Full preview returned before creating a playlist.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PlaylistImportPreview {
    pub suggested_name: String,
    pub detected_format: String,
    pub total_entries: u32,
    pub matched_count: u32,
    pub unmatched_count: u32,
    pub matched_track_ids: Vec<i64>,
    pub matched_preview: Vec<ImportMatchRow>,
    pub unmatched_samples: Vec<String>,
    pub unmatched_entries: Vec<super::db::PendingTrackInput>,
}

#[derive(Debug, Clone)]
struct ParsedEntry {
    path: Option<String>,
    title: String,
    artist: String,
    duration_ms: Option<u64>,
    label: String,
}

/// Preview matching a playlist file (`filename` + UTF-8 `text`) against
/// `library` tracks.
pub fn preview_import(
    filename: &str,
    text: &str,
    base_dir: Option<&Path>,
    library: &[ImportCandidate],
) -> PlaylistImportPreview {
    let suggested_name = Path::new(filename)
        .file_stem()
        .and_then(|s| s.to_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("Imported Playlist")
        .to_owned();

    let ext = Path::new(filename)
        .extension()
        .and_then(|s| s.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();

    let stripped = text.strip_prefix('\u{feff}').unwrap_or(text);
    let is_m3u = matches!(ext.as_str(), "m3u" | "m3u8")
        || stripped
            .lines()
            .find(|l| !l.trim().is_empty())
            .is_some_and(|l| l.trim_start().starts_with("#EXTM3U"));

    let (detected_format, entries) = if is_m3u {
        ("M3U".to_owned(), parse_m3u_entries(stripped, base_dir))
    } else {
        parse_csv_entries(stripped)
    };

    // Build lookup indexes over visible tracks first; fall back to all tracks
    // only if a track has no visible copy.
    let mut active: Vec<&ImportCandidate> = library.iter().filter(|c| !c.hidden).collect();
    if active.is_empty() {
        active = library.iter().collect();
    }

    let m3u_candidates: Vec<m3u::Candidate> = active
        .iter()
        .map(|c| m3u::Candidate {
            id: c.id,
            path: c.path.clone(),
            artist: c.artist.clone(),
            title: c.title.clone(),
            duration_ms: c.duration_ms,
        })
        .collect();

    let by_id: HashMap<i64, &ImportCandidate> = active.iter().map(|c| (c.id, *c)).collect();
    let mut by_artist_title: HashMap<(String, String), Vec<&ImportCandidate>> = HashMap::new();
    let mut by_title_only: HashMap<String, Vec<&ImportCandidate>> = HashMap::new();

    for &c in &active {
        let norm_t = normalize_title(&c.title);
        if norm_t.is_empty() {
            continue;
        }
        let norm_primary = normalize_primary_artist(&c.artist);
        if !norm_primary.is_empty() {
            by_artist_title
                .entry((norm_primary, norm_t.clone()))
                .or_default()
                .push(c);
        }
        for a in super::db::split_artists(&c.artist) {
            let norm_a = normalize_primary_artist(&a);
            if !norm_a.is_empty() {
                let list = by_artist_title.entry((norm_a, norm_t.clone())).or_default();
                if !list.iter().any(|x| x.id == c.id) {
                    list.push(c);
                }
            }
        }
        by_title_only.entry(norm_t).or_default().push(c);
    }

    let mut matched_track_ids = Vec::new();
    let mut seen_ids = HashSet::new();
    let mut matched_preview = Vec::new();
    let mut unmatched_samples = Vec::new();
    let mut unmatched_entries = Vec::new();
    let mut matched_count: u32 = 0;
    let mut unmatched_count: u32 = 0;

    for entry in &entries {
        let mut matched: Option<&ImportCandidate> = None;

        // 1. M3U exact path / path-suffix resolver (tags handled in step 2
        // with quality-aware tie-breaking).
        if let Some(ref p) = entry.path {
            let single = vec![m3u::Entry {
                path: p.clone(),
                artist: None,
                title: None,
                duration_secs: None,
            }];
            if let Some(Some(id)) = m3u::resolve(&single, &m3u_candidates).into_iter().next() {
                matched = by_id.get(&id).copied();
            }
        }

        // 2. Normalized (artist, title) match (handles Spotify/YT CSV & cross-device M3U).
        if matched.is_none() && !entry.title.is_empty() {
            let norm_t = normalize_title(&entry.title);
            if !norm_t.is_empty() {
                if !entry.artist.is_empty() {
                    let mut artist_keys = Vec::new();
                    let primary = normalize_primary_artist(&entry.artist);
                    if !primary.is_empty() {
                        artist_keys.push(primary);
                    }
                    for part in split_csv_artists(&entry.artist) {
                        let k = normalize_primary_artist(&part);
                        if !k.is_empty() && !artist_keys.contains(&k) {
                            artist_keys.push(k);
                        }
                    }
                    for ak in artist_keys {
                        if let Some(cands) = by_artist_title.get(&(ak, norm_t.clone())) {
                            matched = pick_best(cands, entry.duration_ms);
                            if matched.is_some() {
                                break;
                            }
                        }
                    }
                } else if let Some(cands) = by_title_only.get(&norm_t) {
                    // Only match by bare title when all candidates are the same
                    // artist (avoids matching generic titles like "Intro" wrongly).
                    let first_artist = cands
                        .first()
                        .map(|c| normalize_primary_artist(&c.artist))
                        .unwrap_or_default();
                    if cands
                        .iter()
                        .all(|c| normalize_primary_artist(&c.artist) == first_artist)
                    {
                        matched = pick_best(cands, entry.duration_ms);
                    }
                }
            }
        }

        if let Some(c) = matched {
            matched_count += 1;
            if seen_ids.insert(c.id) {
                matched_track_ids.push(c.id);
                if matched_preview.len() < 50 {
                    matched_preview.push(ImportMatchRow {
                        source_label: entry.label.clone(),
                        track_id: c.id,
                        matched_title: c.title.clone(),
                        matched_artist: c.artist.clone(),
                    });
                }
            }
        } else {
            unmatched_count += 1;
            if unmatched_samples.len() < 50 {
                unmatched_samples.push(entry.label.clone());
            }
            let title = if entry.title.trim().is_empty() {
                entry.label.trim().to_owned()
            } else {
                entry.title.trim().to_owned()
            };
            if !title.is_empty() {
                unmatched_entries.push(super::db::PendingTrackInput {
                    title,
                    artist: entry.artist.trim().to_owned(),
                    album: String::new(),
                    duration_ms: entry.duration_ms.map(|d| d as i64),
                });
            }
        }
    }

    PlaylistImportPreview {
        suggested_name,
        detected_format,
        total_entries: entries.len() as u32,
        matched_count,
        unmatched_count,
        matched_track_ids,
        matched_preview,
        unmatched_samples,
        unmatched_entries,
    }
}

fn pick_best<'a>(
    cands: &[&'a ImportCandidate],
    want_duration_ms: Option<u64>,
) -> Option<&'a ImportCandidate> {
    cands.iter().copied().max_by(|a, b| {
        // Prefer highest quality score; break ties by closest duration.
        a.quality_score.cmp(&b.quality_score).then_with(|| {
            let da = duration_diff(a.duration_ms, want_duration_ms);
            let db = duration_diff(b.duration_ms, want_duration_ms);
            db.cmp(&da)
        })
    })
}

fn duration_diff(actual: Option<u64>, want: Option<u64>) -> u64 {
    match (actual, want) {
        (Some(a), Some(w)) => a.abs_diff(w),
        _ => u64::MAX,
    }
}

fn parse_m3u_entries(text: &str, base_dir: Option<&Path>) -> Vec<ParsedEntry> {
    m3u::parse(text)
        .into_iter()
        .map(|mut e| {
            if let Some(base) = base_dir {
                let p = Path::new(&e.path);
                if !p.is_absolute() && !e.path.contains(":\\") && !e.path.starts_with('/') {
                    e.path = base.join(p).to_string_lossy().into_owned();
                }
            }
            let artist = e.artist.unwrap_or_default();
            let title = e.title.unwrap_or_else(|| {
                Path::new(&e.path)
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .unwrap_or(&e.path)
                    .to_owned()
            });
            let label = if artist.is_empty() {
                title.clone()
            } else {
                format!("{artist} - {title}")
            };
            ParsedEntry {
                path: Some(e.path),
                title,
                artist,
                duration_ms: e
                    .duration_secs
                    .and_then(|s| u64::try_from(s).ok())
                    .map(|s| s * 1000),
                label,
            }
        })
        .collect()
}

fn parse_csv_entries(text: &str) -> (String, Vec<ParsedEntry>) {
    let rows = parse_csv_rows(text);
    if rows.is_empty() {
        return ("CSV".to_owned(), Vec::new());
    }

    let header: Vec<String> = rows[0]
        .iter()
        .map(|c| c.trim().to_ascii_lowercase())
        .collect();

    let title_col = find_col(
        &header,
        &[
            "track name",
            "song title",
            "video title",
            "title",
            "track",
            "song",
            "name",
        ],
    );
    let artist_col = find_col(
        &header,
        &[
            "artist name(s)",
            "artist name",
            "artists",
            "artist",
            "channel title",
            "channel name",
            "uploader",
        ],
    );
    let duration_col = find_col(
        &header,
        &[
            "duration (ms)",
            "track duration (ms)",
            "duration_ms",
            "duration",
        ],
    );

    let format = if header
        .iter()
        .any(|h| h == "track name" || h == "spotify uri" || h == "artist name(s)")
    {
        "Spotify CSV".to_owned()
    } else if header
        .iter()
        .any(|h| h == "video title" || h == "video id" || h == "channel title" || h == "song title")
    {
        "YouTube CSV".to_owned()
    } else {
        "CSV".to_owned()
    };

    let Some(t_idx) = title_col else {
        return (format, Vec::new());
    };

    let mut out = Vec::new();
    for row in rows.iter().skip(1) {
        let raw_title = row.get(t_idx).map(|s| s.trim()).unwrap_or("");
        if raw_title.is_empty() {
            continue;
        }
        let mut artist = artist_col
            .and_then(|i| row.get(i))
            .map(|s| s.trim().to_owned())
            .unwrap_or_default();
        let mut title = raw_title.to_owned();

        // YouTube titles often embed "Artist - Title" while the channel is a
        // label or empty; split when artist is missing.
        if artist.is_empty()
            && let Some((a, t)) = title.split_once(" - ")
            && !a.trim().is_empty()
            && !t.trim().is_empty()
        {
            artist = a.trim().to_owned();
            title = t.trim().to_owned();
        }

        let duration_ms = duration_col
            .and_then(|i| row.get(i))
            .and_then(|s| parse_duration_ms(s));

        let label = if artist.is_empty() {
            title.clone()
        } else {
            format!("{artist} - {title}")
        };
        out.push(ParsedEntry {
            path: None,
            title,
            artist,
            duration_ms,
            label,
        });
    }
    (format, out)
}

fn find_col(header: &[String], candidates: &[&str]) -> Option<usize> {
    for want in candidates {
        if let Some(i) = header.iter().position(|h| h == want) {
            return Some(i);
        }
    }
    None
}

fn split_csv_artists(raw: &str) -> Vec<String> {
    raw.split([';', ',', '/'])
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
}

fn parse_duration_ms(raw: &str) -> Option<u64> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    if let Ok(n) = s.parse::<u64>() {
        // Values >= 10_000 are almost certainly milliseconds; smaller values
        // are seconds.
        return Some(if n >= 10_000 { n } else { n * 1000 });
    }
    // Support mm:ss or hh:mm:ss.
    let parts: Vec<u64> = s.split(':').filter_map(|p| p.trim().parse().ok()).collect();
    match parts.as_slice() {
        [m, sec] => Some((m * 60 + sec) * 1000),
        [h, m, sec] => Some((h * 3600 + m * 60 + sec) * 1000),
        _ => None,
    }
}

/// Minimal RFC-4180 CSV parser (handles quoted fields, escaped `""`, and
/// CRLF/LF newlines inside or outside quotes).
fn parse_csv_rows(text: &str) -> Vec<Vec<String>> {
    let mut rows = Vec::new();
    let mut row = Vec::new();
    let mut field = String::new();
    let mut in_quotes = false;
    let mut chars = text.chars().peekable();

    while let Some(ch) = chars.next() {
        if in_quotes {
            if ch == '"' {
                if chars.peek() == Some(&'"') {
                    chars.next();
                    field.push('"');
                } else {
                    in_quotes = false;
                }
            } else {
                field.push(ch);
            }
        } else {
            match ch {
                '"' if field.is_empty() => in_quotes = true,
                ',' => {
                    row.push(std::mem::take(&mut field));
                }
                '\r' => {
                    if chars.peek() == Some(&'\n') {
                        chars.next();
                    }
                    row.push(std::mem::take(&mut field));
                    if row.iter().any(|c| !c.trim().is_empty()) {
                        rows.push(std::mem::take(&mut row));
                    } else {
                        row.clear();
                    }
                }
                '\n' => {
                    row.push(std::mem::take(&mut field));
                    if row.iter().any(|c| !c.trim().is_empty()) {
                        rows.push(std::mem::take(&mut row));
                    } else {
                        row.clear();
                    }
                }
                _ => field.push(ch),
            }
        }
    }
    if !field.is_empty() || !row.is_empty() {
        row.push(field);
        if row.iter().any(|c| !c.trim().is_empty()) {
            rows.push(row);
        }
    }
    rows
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn lib_sample() -> Vec<ImportCandidate> {
        vec![
            ImportCandidate {
                id: 1,
                path: "/music/Buray/Deli Divane.mp3".into(),
                title: "Deli Divane".into(),
                artist: "Buray".into(),
                duration_ms: Some(234_000),
                quality_score: 52,
                hidden: false,
            },
            ImportCandidate {
                id: 2,
                path: "/music/Buray/Deli Divane.flac".into(),
                title: "Deli Divane".into(),
                artist: "Buray".into(),
                duration_ms: Some(234_200),
                quality_score: 92,
                hidden: false,
            },
            ImportCandidate {
                id: 3,
                path: "/music/Weeknd/Starboy.flac".into(),
                title: "Starboy (feat. Daft Punk)".into(),
                artist: "The Weeknd".into(),
                duration_ms: Some(230_000),
                quality_score: 90,
                hidden: false,
            },
        ]
    }

    #[test]
    fn imports_spotify_exportify_csv_and_picks_highest_quality_copy() {
        let csv = "\u{feff}Track URI,Track Name,Artist Name(s),Album Name,Duration (ms)\n\
                   spotify:track:1,Deli Divane,Buray,Sahiden,234000\n\
                   spotify:track:2,\"Starboy\",\"The Weeknd, Daft Punk\",Starboy,230000\n\
                   spotify:track:3,Not In Library,Unknown Artist,None,180000\n";

        let preview = preview_import("My Likes.csv", csv, None, &lib_sample());
        assert_eq!(preview.suggested_name, "My Likes");
        assert_eq!(preview.detected_format, "Spotify CSV");
        assert_eq!(preview.total_entries, 3);
        assert_eq!(preview.matched_count, 2);
        assert_eq!(preview.unmatched_count, 1);
        // Should prefer id=2 (FLAC, score 92) over id=1 (MP3, score 52).
        assert_eq!(preview.matched_track_ids, vec![2, 3]);
        assert_eq!(
            preview.unmatched_samples,
            vec!["Unknown Artist - Not In Library"]
        );
    }

    #[test]
    fn imports_youtube_csv_stripping_topic_and_official_video() {
        let csv = "Video Title,Channel Title\n\
                   Deli Divane (Official Video),Buray - Topic\n\
                   The Weeknd - Starboy (Official Audio),\n";

        let preview = preview_import("YT Liked.csv", csv, None, &lib_sample());
        assert_eq!(preview.detected_format, "YouTube CSV");
        assert_eq!(preview.matched_count, 2);
        assert_eq!(preview.matched_track_ids, vec![2, 3]);
    }

    #[test]
    fn imports_m3u_with_tag_fallback() {
        let m3u = "#EXTM3U\n#EXTINF:234,Buray - Deli Divane\nD:\\OtherPC\\Deli.flac\n";
        let preview = preview_import("Roadtrip.m3u8", m3u, None, &lib_sample());
        assert_eq!(preview.detected_format, "M3U");
        assert_eq!(preview.matched_count, 1);
        assert_eq!(preview.matched_track_ids, vec![2]);
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn csv_parser_never_panics_on_arbitrary_text(
            input in prop::collection::vec(any::<char>(), 0..512)
                .prop_map(|chars| chars.into_iter().collect::<String>())
        ) {
            let _ = parse_csv_rows(&input);
        }
    }
}
