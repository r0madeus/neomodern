//! Podcasting 2.0 chapters and transcripts.
//!
//! Every parser here treats its input as hostile: byte size, item count,
//! string lengths and URLs are bounded; malformed entries are skipped or
//! rejected without panicking. Nothing is ever executed or rendered as HTML.

use super::feed::{decode_html_entities, html_to_text};
use super::{PodcastError, validate_http_url};
use serde::de::{self, Deserializer, SeqAccess, Visitor};
use serde::{Deserialize, Serialize};
use std::fmt;

pub const MAX_CHAPTERS_JSON_BYTES: usize = 2 * 1024 * 1024;
pub const MAX_TRANSCRIPT_BYTES: usize = 2 * 1024 * 1024;
pub const MAX_CHAPTERS: usize = 500;
pub const MAX_TRANSCRIPT_CUES: usize = 20_000;
const MAX_CHAPTER_TITLE_CHARS: usize = 300;
const MAX_CUE_TEXT_CHARS: usize = 4_000;
const MAX_SPEAKER_CHARS: usize = 80;
const MAX_PLAIN_TRANSCRIPT_CHARS: usize = 200_000;
/// Largest timestamp accepted (100 days); guards against absurd numbers.
const MAX_TIME_SECS: f64 = 100.0 * 24.0 * 60.0 * 60.0;

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Chapter {
    pub start_time: f64,
    pub end_time: Option<f64>,
    pub title: String,
    pub img: Option<String>,
    pub url: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TranscriptCue {
    pub start_time: f64,
    pub end_time: Option<f64>,
    pub text: String,
    pub speaker: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ParsedTranscript {
    pub format: String,
    pub language: Option<String>,
    pub cues: Vec<TranscriptCue>,
}

fn invalid(what: &str, detail: impl fmt::Display) -> PodcastError {
    PodcastError::Other(format!("invalid {what}: {detail}"))
}

fn trim_chars(s: &str, max: usize) -> String {
    let trimmed = s.trim();
    if trimmed.chars().count() <= max {
        trimmed.to_owned()
    } else {
        trimmed
            .chars()
            .take(max)
            .collect::<String>()
            .trim_end()
            .to_owned()
    }
}

fn clean_http_url(raw: &str) -> Option<String> {
    let value = raw.trim();
    if value.is_empty() {
        return None;
    }
    validate_http_url(value).ok().map(|u| u.to_string())
}

// ---------------------------------------------------------------------------
// Chapters (Podcasting 2.0 JSON chapters v1.2)
// ---------------------------------------------------------------------------

#[derive(Debug, Default)]
struct ChapterList(Vec<RawChapter>);

impl<'de> Deserialize<'de> for ChapterList {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = ChapterList;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("an array of chapters")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
                let mut out = Vec::new();
                while let Some(item) = seq.next_element::<RawChapter>()? {
                    if out.len() >= MAX_CHAPTERS {
                        return Err(de::Error::custom("too many chapters"));
                    }
                    out.push(item);
                }
                Ok(ChapterList(out))
            }
        }
        deserializer.deserialize_seq(V)
    }
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct ChaptersDoc {
    #[serde(default)]
    chapters: ChapterList,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawChapter {
    #[serde(default)]
    start_time: Option<f64>,
    #[serde(default)]
    end_time: Option<f64>,
    #[serde(default)]
    title: Option<String>,
    #[serde(default)]
    img: Option<String>,
    #[serde(default)]
    url: Option<String>,
}

pub fn parse_chapters_json(bytes: &[u8]) -> Result<Vec<Chapter>, PodcastError> {
    if bytes.len() > MAX_CHAPTERS_JSON_BYTES {
        return Err(PodcastError::TooLarge {
            limit: MAX_CHAPTERS_JSON_BYTES,
        });
    }
    let doc: ChaptersDoc =
        serde_json::from_slice(bytes).map_err(|e| invalid("chapters JSON", e))?;
    let mut chapters: Vec<Chapter> = Vec::new();
    for raw in doc.chapters.0 {
        let Some(start) = raw.start_time else {
            continue;
        };
        if !start.is_finite() || !(0.0..=MAX_TIME_SECS).contains(&start) {
            continue;
        }
        let end = raw
            .end_time
            .filter(|e| e.is_finite() && *e >= start && *e <= MAX_TIME_SECS);
        chapters.push(Chapter {
            start_time: start,
            end_time: end,
            title: raw
                .title
                .map(|t| trim_chars(&t, MAX_CHAPTER_TITLE_CHARS))
                .unwrap_or_default(),
            img: raw.img.as_deref().and_then(clean_http_url),
            url: raw.url.as_deref().and_then(clean_http_url),
        });
    }
    chapters.sort_by(|a, b| {
        a.start_time
            .partial_cmp(&b.start_time)
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    let len = chapters.len();
    for i in 0..len {
        if chapters[i].end_time.is_none() && i + 1 < len {
            let next = chapters[i + 1].start_time;
            if next >= chapters[i].start_time {
                chapters[i].end_time = Some(next);
            }
        }
    }
    Ok(chapters)
}

// ---------------------------------------------------------------------------
// Transcripts
// ---------------------------------------------------------------------------

#[derive(Debug, Default)]
struct SegmentList(Vec<RawSegment>);

impl<'de> Deserialize<'de> for SegmentList {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = SegmentList;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("an array of transcript segments")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
                let mut out = Vec::new();
                while let Some(item) = seq.next_element::<RawSegment>()? {
                    if out.len() >= MAX_TRANSCRIPT_CUES {
                        return Err(de::Error::custom("too many transcript segments"));
                    }
                    out.push(item);
                }
                Ok(SegmentList(out))
            }
        }
        deserializer.deserialize_seq(V)
    }
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct TranscriptDoc {
    #[serde(default)]
    segments: SegmentList,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawSegment {
    #[serde(default, alias = "start_time", alias = "start")]
    start_time: Option<f64>,
    #[serde(default, alias = "end_time", alias = "end")]
    end_time: Option<f64>,
    #[serde(default, alias = "text")]
    body: Option<String>,
    #[serde(default)]
    speaker: Option<String>,
}

pub fn parse_transcript(
    bytes: &[u8],
    mime_type: Option<&str>,
    url: &str,
    language: Option<&str>,
) -> Result<ParsedTranscript, PodcastError> {
    if bytes.len() > MAX_TRANSCRIPT_BYTES {
        return Err(PodcastError::TooLarge {
            limit: MAX_TRANSCRIPT_BYTES,
        });
    }
    let mime = mime_type
        .unwrap_or("")
        .split(';')
        .next()
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    let path_ext = url
        .split(['?', '#'])
        .next()
        .unwrap_or("")
        .rsplit('.')
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    let text = String::from_utf8_lossy(bytes);
    let text = text.strip_prefix('\u{feff}').unwrap_or(&text);
    let kind = if mime.contains("json") || path_ext == "json" {
        "json"
    } else if mime.contains("vtt") || path_ext == "vtt" {
        "vtt"
    } else if mime.contains("subrip") || mime.contains("srt") || path_ext == "srt" {
        "srt"
    } else if mime == "text/html" || mime == "application/xhtml+xml" {
        "html"
    } else if mime.starts_with("text/plain") {
        "text"
    } else {
        let trimmed = text.trim_start();
        if trimmed.starts_with('{') {
            "json"
        } else if trimmed.starts_with("WEBVTT") {
            "vtt"
        } else if looks_like_srt(trimmed) {
            "srt"
        } else {
            return Err(invalid(
                "transcript",
                format!("unsupported format {mime:?}"),
            ));
        }
    };
    let cues = match kind {
        "json" => parse_json_transcript(bytes)?,
        "vtt" => parse_vtt(text),
        "srt" => parse_srt(text),
        "html" => vec![TranscriptCue {
            start_time: 0.0,
            end_time: None,
            text: trim_chars(&html_to_text(text, 64_000), MAX_PLAIN_TRANSCRIPT_CHARS),
            speaker: None,
        }],
        _ => vec![TranscriptCue {
            start_time: 0.0,
            end_time: None,
            text: trim_chars(text, MAX_PLAIN_TRANSCRIPT_CHARS),
            speaker: None,
        }],
    };
    let cues: Vec<TranscriptCue> = cues
        .into_iter()
        .filter(|c| !c.text.trim().is_empty())
        .take(MAX_TRANSCRIPT_CUES)
        .collect();
    if cues.is_empty() {
        return Err(invalid("transcript", "no readable cues"));
    }
    Ok(ParsedTranscript {
        format: kind.to_owned(),
        language: language
            .map(|l| trim_chars(l, 24))
            .filter(|l| !l.is_empty()),
        cues,
    })
}

fn looks_like_srt(trimmed: &str) -> bool {
    let mut lines = trimmed.lines().take(6);
    lines.any(|l| l.contains("-->") && l.contains(':'))
}

fn parse_json_transcript(bytes: &[u8]) -> Result<Vec<TranscriptCue>, PodcastError> {
    let doc: TranscriptDoc =
        serde_json::from_slice(bytes).map_err(|e| invalid("transcript JSON", e))?;
    let mut cues = Vec::new();
    for seg in doc.segments.0 {
        let start = seg.start_time.unwrap_or(0.0);
        if !start.is_finite() || !(0.0..=MAX_TIME_SECS).contains(&start) {
            continue;
        }
        let end = seg
            .end_time
            .filter(|e| e.is_finite() && *e >= start && *e <= MAX_TIME_SECS);
        let Some(body) = seg.body else {
            continue;
        };
        let text = clean_cue_text(&body, None).0;
        if text.is_empty() {
            continue;
        }
        cues.push(TranscriptCue {
            start_time: start,
            end_time: end,
            text,
            speaker: seg
                .speaker
                .map(|s| trim_chars(&s, MAX_SPEAKER_CHARS))
                .filter(|s| !s.is_empty()),
        });
    }
    cues.sort_by(|a, b| {
        a.start_time
            .partial_cmp(&b.start_time)
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    Ok(cues)
}

fn parse_vtt(text: &str) -> Vec<TranscriptCue> {
    let mut cues = Vec::new();
    let mut lines = text.lines().peekable();
    let mut block: Vec<&str> = Vec::new();
    while let Some(line) = lines.next() {
        if line.trim().is_empty() {
            if !block.is_empty() {
                push_timing_block(&block, &mut cues);
                block.clear();
            }
            continue;
        }
        let upper = line.trim_start().to_ascii_uppercase();
        if upper.starts_with("NOTE") || upper.starts_with("STYLE") || upper.starts_with("REGION") {
            while let Some(next) = lines.peek() {
                if next.trim().is_empty() {
                    break;
                }
                lines.next();
            }
            block.clear();
            continue;
        }
        if block.is_empty() && upper.starts_with("WEBVTT") {
            continue;
        }
        block.push(line);
    }
    if !block.is_empty() {
        push_timing_block(&block, &mut cues);
    }
    cues
}

fn parse_srt(text: &str) -> Vec<TranscriptCue> {
    let mut cues = Vec::new();
    let mut block: Vec<&str> = Vec::new();
    for line in text.lines() {
        if line.trim().is_empty() {
            if !block.is_empty() {
                push_timing_block(&block, &mut cues);
                block.clear();
            }
        } else {
            block.push(line);
        }
    }
    if !block.is_empty() {
        push_timing_block(&block, &mut cues);
    }
    cues
}

fn push_timing_block(block: &[&str], cues: &mut Vec<TranscriptCue>) {
    if cues.len() >= MAX_TRANSCRIPT_CUES {
        return;
    }
    let Some((idx, timing)) = block
        .iter()
        .enumerate()
        .find(|(_, line)| line.contains("-->"))
    else {
        return;
    };
    let Some((left, right)) = timing.split_once("-->") else {
        return;
    };
    let start = parse_timestamp(left.trim());
    let end = right.split_whitespace().next().and_then(parse_timestamp);
    let (Some(start), Some(end)) = (start, end) else {
        return;
    };
    if !(0.0..=MAX_TIME_SECS).contains(&start) || end < start || end > MAX_TIME_SECS {
        return;
    }
    let raw_text = block[idx + 1..].join("\n");
    let (text, speaker) = clean_cue_text(&raw_text, None);
    if text.is_empty() {
        return;
    }
    cues.push(TranscriptCue {
        start_time: start,
        end_time: Some(end),
        text,
        speaker,
    });
}

fn parse_timestamp(raw: &str) -> Option<f64> {
    let token = raw.split_whitespace().next()?;
    let normalized = token.replace(',', ".");
    let parts: Vec<&str> = normalized.split(':').collect();
    if parts.len() < 2 || parts.len() > 3 {
        return None;
    }
    let sec_part = parts[parts.len() - 1];
    let (secs, frac) = match sec_part.split_once('.') {
        Some((s, f)) => (s, f),
        None => (sec_part, ""),
    };
    let seconds: u64 = secs.parse().ok()?;
    if seconds >= 60 {
        return None;
    }
    let minutes: u64 = parts[parts.len() - 2].parse().ok()?;
    if parts.len() == 3 && minutes >= 60 {
        return None;
    }
    let hours: u64 = if parts.len() == 3 {
        parts[0].parse().ok()?
    } else {
        0
    };
    if !frac.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    let fraction = if frac.is_empty() {
        0.0
    } else {
        let digits: String = frac.chars().take(3).collect();
        let scale = 10f64.powi(digits.len() as i32);
        digits.parse::<f64>().ok()? / scale
    };
    let total = hours as f64 * 3600.0 + minutes as f64 * 60.0 + seconds as f64 + fraction;
    (total.is_finite() && (0.0..=MAX_TIME_SECS).contains(&total)).then_some(total)
}

/// Strips VTT/SRT tags, extracts a `<v Speaker>` name if present, decodes
/// basic entities and collapses whitespace.
fn clean_cue_text(raw: &str, speak_override: Option<String>) -> (String, Option<String>) {
    let mut speaker = speak_override;
    let mut out = String::new();
    let mut chars = raw.chars().peekable();
    while let Some(ch) = chars.next() {
        if ch == '<' {
            let mut tag = String::new();
            let mut closed = false;
            for c in chars.by_ref() {
                if c == '>' {
                    closed = true;
                    break;
                }
                if tag.len() < 200 {
                    tag.push(c);
                }
            }
            if closed {
                let lower = tag.trim().to_ascii_lowercase();
                if speaker.is_none() && lower.starts_with('v') {
                    let rest = tag.trim().trim_start_matches(['v', 'V']).trim();
                    if !rest.is_empty() {
                        speaker = Some(trim_chars(rest.trim_start_matches('.'), MAX_SPEAKER_CHARS));
                    }
                }
                out.push(' ');
            }
        } else {
            out.push(ch);
        }
    }
    let decoded = decode_html_entities(&out);
    let collapsed = decoded.split_whitespace().collect::<Vec<_>>().join(" ");
    (trim_chars(&collapsed, MAX_CUE_TEXT_CHARS), speaker)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chapters_are_sorted_bounded_and_urls_checked() {
        let json = br#"{
          "version": "1.2",
          "chapters": [
            {"startTime": 120, "title": "Part 2", "img": "https://example.com/2.jpg"},
            {"startTime": 0, "endTime": 100, "title": "Intro", "url": "javascript:alert(1)"},
            {"startTime": -5, "title": "Bad"},
            {"startTime": 500, "title": "Part 3", "img": "file:///etc/passwd"},
            {"title": "No start"}
          ]
        }"#;
        let chapters = parse_chapters_json(json).unwrap();
        assert_eq!(chapters.len(), 3);
        assert_eq!(chapters[0].title, "Intro");
        assert_eq!(chapters[0].url, None);
        assert_eq!(chapters[1].start_time, 120.0);
        assert_eq!(chapters[1].end_time, Some(500.0));
        assert_eq!(chapters[2].img, None);
        assert_eq!(
            chapters[1].img.as_deref(),
            Some("https://example.com/2.jpg")
        );
    }

    #[test]
    fn chapters_cap_is_enforced_before_building_values() {
        let mut json = String::from("{\"chapters\":[");
        for i in 0..(MAX_CHAPTERS + 5) {
            if i > 0 {
                json.push(',');
            }
            json.push_str("{\"startTime\":1}");
        }
        json.push_str("]}");
        assert!(parse_chapters_json(json.as_bytes()).is_err());
        assert!(matches!(
            parse_chapters_json(&vec![b' '; MAX_CHAPTERS_JSON_BYTES + 1]),
            Err(PodcastError::TooLarge { .. })
        ));
    }

    #[test]
    fn parses_vtt_with_voice_speaker_and_tags() {
        let vtt = "WEBVTT\n\nNOTE hidden\nshould be ignored\n\ncue-1\n00:00:01.500 --> 00:00:04.000 align:start\n<v Ali>Merhaba <b>dünya</b> &amp; selam</v>\n\n00:01:05.000 --> 00:01:07.000\nİkinci cümle\n";
        let transcript = parse_transcript(
            vtt.as_bytes(),
            Some("text/vtt"),
            "https://e/x.vtt",
            Some("tr"),
        )
        .unwrap();
        assert_eq!(transcript.format, "vtt");
        assert_eq!(transcript.cues.len(), 2);
        assert_eq!(transcript.cues[0].start_time, 1.5);
        assert_eq!(transcript.cues[0].end_time, Some(4.0));
        assert_eq!(transcript.cues[0].speaker.as_deref(), Some("Ali"));
        assert_eq!(transcript.cues[0].text, "Merhaba dünya & selam");
        assert_eq!(transcript.cues[1].start_time, 65.0);
    }

    #[test]
    fn parses_srt_and_json_transcripts() {
        let srt = "1\n00:00:00,000 --> 00:00:02,250\nHello\nworld\n\n2\n00:01:00,000 --> 00:01:02,000\nSecond\n";
        let t = parse_transcript(srt.as_bytes(), None, "https://e/a.srt", None).unwrap();
        assert_eq!(t.format, "srt");
        assert_eq!(t.cues.len(), 2);
        assert_eq!(t.cues[0].end_time, Some(2.25));
        assert_eq!(t.cues[0].text, "Hello world");

        let json = br#"{"version":"1.0.0","segments":[
          {"startTime": 5, "endTime": 9, "speaker": "Ayse", "body": "Selam"},
          {"startTime": 1, "endTime": 2, "body": "Once"}
        ]}"#;
        let t = parse_transcript(
            json,
            Some("application/json"),
            "https://e/a.json",
            Some("tr"),
        )
        .unwrap();
        assert_eq!(t.format, "json");
        assert_eq!(t.cues[0].text, "Once");
        assert_eq!(t.cues[1].speaker.as_deref(), Some("Ayse"));
    }

    #[test]
    fn plain_text_and_html_are_single_safe_cues_and_bad_input_fails() {
        let t = parse_transcript(
            b"<p>Hello <b>world</b></p>",
            Some("text/html"),
            "https://e/a",
            None,
        )
        .unwrap();
        assert_eq!(t.cues.len(), 1);
        assert_eq!(t.cues[0].text, "Hello world");
        assert!(parse_transcript(b"", Some("text/vtt"), "https://e/a.vtt", None).is_err());
        assert!(
            parse_transcript(
                b"not a transcript",
                Some("application/octet-stream"),
                "https://e/a",
                None
            )
            .is_err()
        );
        assert!(matches!(
            parse_transcript(
                &vec![b'a'; MAX_TRANSCRIPT_BYTES + 1],
                Some("text/vtt"),
                "https://e/a.vtt",
                None
            ),
            Err(PodcastError::TooLarge { .. })
        ));
    }
}
