//! Bounded RSS 2.0 podcast feed parser (iTunes + Podcasting 2.0 subset).
//!
//! Security: input size, text capture and episode count are capped; DTDs and
//! external entities are rejected (quick-xml does not resolve external
//! entities, and any `<!DOCTYPE>` event is an error). HTML in descriptions is
//! kept as inert text; the UI must still sanitize before rendering it.

use super::resolve_http_url;
use quick_xml::Reader;
use quick_xml::XmlVersion;
use quick_xml::events::{BytesRef, BytesStart, Event};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

const MAX_FEED_BYTES: usize = super::MAX_FEED_BYTES;
/// Episodes kept from one feed; the rest are ignored.
pub const MAX_EPISODES_PARSED: usize = 20_000;
const MAX_TITLE_BYTES: usize = 2_000;
const MAX_TEXT_BYTES: usize = 16_000;
const MAX_PLAIN_BYTES: usize = 8_000;
const MAX_URL_BYTES: usize = super::MAX_URL_CHARS;
const MAX_GUID_BYTES: usize = 1_024;
/// Maximum XML nesting depth accepted (prevents memory/CPU abuse).
const MAX_XML_DEPTH: usize = 64;
/// Maximum XML events processed from one document.
const MAX_XML_EVENTS: usize = 2_000_000;
/// Maximum Podcasting 2.0 transcripts/alternates kept per episode.
pub const MAX_TRANSCRIPTS_PER_EPISODE: usize = 8;
pub const MAX_ALTERNATES_PER_EPISODE: usize = 8;
/// Anything longer than seven days is treated as a malformed duration.
const MAX_DURATION_SECS: u64 = 7 * 24 * 60 * 60;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum FeedError {
    #[error("feed is larger than {MAX_FEED_BYTES} bytes")]
    TooLarge,
    #[error("DOCTYPE declarations are not allowed")]
    ForbiddenDoctype,
    #[error("unsupported feed format: {0}")]
    Unsupported(String),
    #[error("not a podcast feed: {0}")]
    NotAFeed(String),
    #[error("malformed XML: {0}")]
    Xml(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ParsedFeed {
    pub title: String,
    pub author: String,
    pub description: String,
    pub homepage_url: Option<String>,
    pub language: Option<String>,
    pub explicit: bool,
    pub image_url: Option<String>,
    pub podcast_guid: Option<String>,
    pub categories: Vec<String>,
    pub episodes: Vec<ParsedEpisode>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ParsedEpisode {
    pub guid: Option<String>,
    pub guid_key: String,
    pub title: String,
    pub description_html: Option<String>,
    pub description_text: String,
    pub published_at: Option<i64>,
    pub duration_ms: Option<u64>,
    pub enclosure_url: String,
    pub mime_type: Option<String>,
    pub size_bytes: Option<u64>,
    pub image_url: Option<String>,
    pub season: Option<i64>,
    pub episode_no: Option<i64>,
    pub episode_type: Option<String>,
    pub chapters_url: Option<String>,
    pub transcripts: Vec<TranscriptRef>,
    pub alternates: Vec<AlternateEnclosure>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TranscriptRef {
    pub url: String,
    #[serde(rename = "type", default)]
    pub mime_type: Option<String>,
    #[serde(default)]
    pub language: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AlternateEnclosure {
    pub url: String,
    #[serde(rename = "type", default)]
    pub mime_type: Option<String>,
    #[serde(default)]
    pub bitrate: Option<u32>,
    #[serde(default)]
    pub title: Option<String>,
}

#[derive(Debug, Clone, Copy)]
enum Target {
    FeedTitle,
    FeedDescription,
    FeedAuthor,
    FeedLink,
    FeedLanguage,
    FeedPodcastGuid,
    FeedImageUrl,
    FeedExplicit,
    ItemTitle,
    ItemGuid,
    ItemDescription,
    ItemContent,
    ItemSummary,
    ItemPubDate,
    ItemDuration,
    ItemLink,
    ItemSeason,
    ItemEpisode,
    ItemEpisodeType,
}

impl Target {
    fn cap(self) -> usize {
        match self {
            Target::ItemDescription | Target::ItemContent | Target::ItemSummary => MAX_TEXT_BYTES,
            Target::FeedDescription => MAX_PLAIN_BYTES,
            Target::FeedLink | Target::ItemLink | Target::FeedImageUrl => MAX_URL_BYTES,
            Target::ItemGuid => MAX_GUID_BYTES,
            _ => MAX_TITLE_BYTES,
        }
    }
}

struct Capture {
    target: Target,
    depth: usize,
    buf: String,
}

#[derive(Default)]
struct ItemBuilder {
    title: String,
    guid: String,
    description: String,
    content: String,
    summary: String,
    pub_date: String,
    duration: String,
    link: String,
    enclosure_url: String,
    mime_type: Option<String>,
    size_bytes: Option<u64>,
    image_url: Option<String>,
    season: String,
    episode: String,
    episode_type: String,
    chapters_url: Option<String>,
    transcripts: Vec<TranscriptRef>,
    alternates: Vec<AlternateEnclosure>,
    pending_alternate: Option<PendingAlternate>,
}

struct PendingAlternate {
    url: Option<String>,
    mime_type: Option<String>,
    bitrate: Option<u32>,
    title: Option<String>,
}

/// Parses one RSS feed document. `base_url` resolves relative URLs (usually
/// the final URL after redirects).
pub fn parse_feed(bytes: &[u8], base_url: Option<&str>) -> Result<ParsedFeed, FeedError> {
    if bytes.len() > MAX_FEED_BYTES {
        return Err(FeedError::TooLarge);
    }
    if bytes_contain_ci(bytes, b"<!doctype") {
        return Err(FeedError::ForbiddenDoctype);
    }
    let mut text = String::from_utf8_lossy(bytes).into_owned();
    if let Some(stripped) = text.strip_prefix('\u{feff}') {
        text = stripped.to_owned();
    }

    let mut reader = Reader::from_str(&text);
    reader.config_mut().allow_dangling_amp = true;
    let mut stack: Vec<String> = Vec::new();
    let mut root_checked = false;
    let mut in_item = false;
    let mut feed = ParsedFeed::default();
    let mut current: Option<ItemBuilder> = None;
    let mut capture: Option<Capture> = None;
    let mut episodes = Vec::new();
    let mut seen_keys: HashSet<String> = HashSet::new();
    let mut seen_enclosures: HashSet<String> = HashSet::new();
    let mut event_count = 0usize;

    loop {
        event_count += 1;
        if event_count > MAX_XML_EVENTS {
            return Err(FeedError::Xml("document has too many elements".into()));
        }
        let event = reader
            .read_event()
            .map_err(|e| FeedError::Xml(e.to_string()))?;
        match event {
            Event::Start(e) => {
                let full = norm_name(e.name().as_ref());
                if !root_checked {
                    root_checked = true;
                    if full == "feed" {
                        return Err(FeedError::Unsupported(
                            "Atom feeds are not supported".into(),
                        ));
                    }
                    if full != "rss" && full != "rdf" {
                        return Err(FeedError::NotAFeed(format!(
                            "unexpected root element <{full}>"
                        )));
                    }
                }
                if stack.len() >= MAX_XML_DEPTH {
                    return Err(FeedError::Xml("document is nested too deeply".into()));
                }
                let parent = stack.last().map(String::as_str);
                if full == "item" {
                    if !in_item && parent.is_some_and(|p| p == "channel" || p == "rdf") {
                        in_item = true;
                        current = Some(ItemBuilder::default());
                    }
                } else if !in_item {
                    handle_feed_attrs(&full, &e, &mut feed, parent);
                    if capture.is_none()
                        && let Some(target) = feed_target(&full, parent)
                    {
                        capture = Some(Capture {
                            target,
                            depth: stack.len(),
                            buf: String::new(),
                        });
                    }
                } else if let Some(item) = current.as_mut() {
                    handle_item_attrs(&full, &e, item, parent, false);
                    if capture.is_none()
                        && let Some(target) = item_target(&full, parent)
                    {
                        capture = Some(Capture {
                            target,
                            depth: stack.len(),
                            buf: String::new(),
                        });
                    }
                }
                stack.push(full);
            }
            Event::Empty(e) => {
                let full = norm_name(e.name().as_ref());
                if !root_checked {
                    root_checked = true;
                    if full == "feed" {
                        return Err(FeedError::Unsupported(
                            "Atom feeds are not supported".into(),
                        ));
                    }
                    if full != "rss" && full != "rdf" {
                        return Err(FeedError::NotAFeed(format!(
                            "unexpected root element <{full}>"
                        )));
                    }
                }
                let parent = stack.last().map(String::as_str);
                if full == "item" {
                    continue;
                }
                if !in_item {
                    handle_feed_attrs(&full, &e, &mut feed, parent);
                } else if let Some(item) = current.as_mut() {
                    handle_item_attrs(&full, &e, item, parent, true);
                }
            }
            Event::Text(e) => {
                if let Some(cap) = capture.as_mut() {
                    append_bounded(&mut cap.buf, e.as_ref(), cap.target.cap());
                }
            }
            Event::CData(e) => {
                if let Some(cap) = capture.as_mut() {
                    append_bounded(&mut cap.buf, e.as_ref(), cap.target.cap());
                }
            }
            Event::GeneralRef(e) => {
                if let Some(cap) = capture.as_mut() {
                    let resolved = resolve_ref(&e);
                    let cap_len = cap.target.cap();
                    append_bounded(&mut cap.buf, &resolved, cap_len);
                }
            }
            Event::DocType(_) => return Err(FeedError::ForbiddenDoctype),
            Event::End(e) => {
                let full = norm_name(e.name().as_ref());
                let pop_capture = capture
                    .as_ref()
                    .is_some_and(|c| stack.len() == c.depth + 1 && stack.last() == Some(&full));
                if pop_capture && let Some(cap) = capture.take() {
                    match cap.target {
                        Target::ItemTitle
                        | Target::ItemGuid
                        | Target::ItemDescription
                        | Target::ItemContent
                        | Target::ItemSummary
                        | Target::ItemPubDate
                        | Target::ItemDuration
                        | Target::ItemLink
                        | Target::ItemSeason
                        | Target::ItemEpisode
                        | Target::ItemEpisodeType => {
                            if let Some(item) = current.as_mut() {
                                apply_item_capture(item, cap.target, &cap.buf);
                            }
                        }
                        _ => apply_feed_capture(&mut feed, cap.target, &cap.buf),
                    }
                }
                if full == "podcast:alternateenclosure"
                    && let Some(item) = current.as_mut()
                    && let Some(pending) = item.pending_alternate.take()
                    && let Some(url) = pending.url
                    && item.alternates.len() < MAX_ALTERNATES_PER_EPISODE
                {
                    item.alternates.push(AlternateEnclosure {
                        url,
                        mime_type: pending.mime_type,
                        bitrate: pending.bitrate,
                        title: pending.title,
                    });
                }
                stack.pop();
                if full == "item"
                    && in_item
                    && let Some(builder) = {
                        in_item = false;
                        current.take()
                    }
                    && episodes.len() < MAX_EPISODES_PARSED
                    && let Some(ep) = finalize_episode(builder, base_url)
                    && seen_keys.insert(ep.guid_key.clone())
                    && seen_enclosures.insert(ep.enclosure_url.clone())
                {
                    episodes.push(ep);
                }
            }
            Event::Eof => break,
            Event::Comment(_) | Event::Decl(_) | Event::PI(_) => {}
        }
    }

    if !root_checked {
        return Err(FeedError::NotAFeed("empty document".into()));
    }
    feed.title = trim_chars(&feed.title, 500);
    if feed.title.is_empty() {
        feed.title = "Untitled podcast".to_owned();
    }
    feed.author = trim_chars(&feed.author, 300);
    feed.description = trim_chars(&feed.description, 4_000);
    // Newest first is not assumed in the feed; leave order to the database.
    feed.episodes = episodes;
    Ok(feed)
}

fn norm_name(raw: &str) -> String {
    raw.trim().to_ascii_lowercase()
}

fn feed_target(full: &str, parent: Option<&str>) -> Option<Target> {
    if parent == Some("channel") {
        return match full {
            "title" => Some(Target::FeedTitle),
            "description" => Some(Target::FeedDescription),
            "itunes:author" => Some(Target::FeedAuthor),
            "link" => Some(Target::FeedLink),
            "language" => Some(Target::FeedLanguage),
            "podcast:guid" => Some(Target::FeedPodcastGuid),
            "itunes:explicit" => Some(Target::FeedExplicit),
            _ => None,
        };
    }
    if parent == Some("image") && full == "url" {
        return Some(Target::FeedImageUrl);
    }
    None
}

fn item_target(full: &str, parent: Option<&str>) -> Option<Target> {
    if parent != Some("item") {
        return None;
    }
    match full {
        "title" => Some(Target::ItemTitle),
        "guid" => Some(Target::ItemGuid),
        "description" => Some(Target::ItemDescription),
        "content:encoded" => Some(Target::ItemContent),
        "itunes:summary" => Some(Target::ItemSummary),
        "pubdate" | "published" => Some(Target::ItemPubDate),
        "itunes:duration" => Some(Target::ItemDuration),
        "link" => Some(Target::ItemLink),
        "itunes:season" => Some(Target::ItemSeason),
        "itunes:episode" => Some(Target::ItemEpisode),
        "itunes:episodetype" => Some(Target::ItemEpisodeType),
        _ => None,
    }
}

fn apply_feed_capture(feed: &mut ParsedFeed, target: Target, raw: &str) {
    let value = raw.trim();
    match target {
        Target::FeedTitle => feed.title = value.to_owned(),
        Target::FeedDescription => feed.description = html_to_text(value, MAX_PLAIN_BYTES),
        Target::FeedAuthor => {
            if feed.author.is_empty() {
                feed.author = value.to_owned();
            }
        }
        Target::FeedLink => {
            if feed.homepage_url.is_none() {
                feed.homepage_url = super::resolve_http_url(None, value);
            }
        }
        Target::FeedLanguage => {
            if feed.language.is_none() && !value.is_empty() {
                feed.language = Some(trim_chars(value, 32));
            }
        }
        Target::FeedPodcastGuid => {
            if feed.podcast_guid.is_none() && !value.is_empty() {
                feed.podcast_guid = Some(trim_chars(value, 128));
            }
        }
        Target::FeedImageUrl => {
            if feed.image_url.is_none() {
                feed.image_url = super::resolve_http_url(None, value);
            }
        }
        Target::FeedExplicit => {
            feed.explicit = matches!(
                value.to_ascii_lowercase().as_str(),
                "yes" | "true" | "explicit"
            );
        }
        _ => {}
    }
}

fn apply_item_capture(item: &mut ItemBuilder, target: Target, raw: &str) {
    match target {
        Target::ItemTitle => item.title = raw.trim().to_owned(),
        Target::ItemGuid => item.guid = raw.trim().to_owned(),
        Target::ItemDescription => item.description = raw.trim().to_owned(),
        Target::ItemContent => item.content = raw.trim().to_owned(),
        Target::ItemSummary => item.summary = raw.trim().to_owned(),
        Target::ItemPubDate => item.pub_date = raw.trim().to_owned(),
        Target::ItemDuration => item.duration = raw.trim().to_owned(),
        Target::ItemLink => item.link = raw.trim().to_owned(),
        Target::ItemSeason => item.season = raw.trim().to_owned(),
        Target::ItemEpisode => item.episode = raw.trim().to_owned(),
        Target::ItemEpisodeType => item.episode_type = raw.trim().to_owned(),
        _ => {}
    }
}

fn attr_value(e: &BytesStart<'_>, wanted: &str) -> Option<String> {
    for attr in e.attributes() {
        let Ok(attr) = attr else { continue };
        let key = attr.key.as_ref().trim().to_ascii_lowercase();
        let local = key.rsplit_once(':').map_or(key.as_str(), |(_, l)| l);
        if key == wanted || local == wanted {
            let value = attr
                .normalized_value(XmlVersion::Explicit1_0)
                .map(|c| c.into_owned())
                .unwrap_or_else(|_| attr.value.to_string());
            return Some(value);
        }
    }
    None
}

fn handle_feed_attrs(full: &str, e: &BytesStart<'_>, feed: &mut ParsedFeed, parent: Option<&str>) {
    match full {
        "itunes:image" => {
            if feed.image_url.is_none()
                && let Some(href) = attr_value(e, "href")
                && let Some(url) = super::resolve_http_url(None, &href)
            {
                feed.image_url = Some(url);
            }
        }
        "itunes:category" => {
            if let Some(text) = attr_value(e, "text") {
                let text = trim_chars(text.trim(), 80);
                if !text.is_empty() && !feed.categories.iter().any(|c| c == &text) {
                    feed.categories.push(text);
                }
            }
        }
        "itunes:explicit" if parent == Some("channel") => {
            if let Some(text) = attr_value(e, "href") {
                let _ = text;
            }
        }
        _ => {}
    }
}

fn handle_item_attrs(
    full: &str,
    e: &BytesStart<'_>,
    item: &mut ItemBuilder,
    parent: Option<&str>,
    is_empty: bool,
) {
    match full {
        "enclosure" => {
            if item.enclosure_url.is_empty()
                && let Some(url) = attr_value(e, "url")
            {
                item.enclosure_url = url;
            }
            if item.mime_type.is_none() {
                item.mime_type = attr_value(e, "type").map(|s| s.trim().to_ascii_lowercase());
            }
            if item.size_bytes.is_none() {
                item.size_bytes =
                    attr_value(e, "length").and_then(|v| v.trim().parse::<u64>().ok());
            }
        }
        "itunes:image" => {
            if item.image_url.is_none()
                && let Some(href) = attr_value(e, "href")
            {
                item.image_url = Some(href);
            }
        }
        "podcast:chapters" => {
            if item.chapters_url.is_none() {
                item.chapters_url = attr_value(e, "url");
            }
        }
        "podcast:transcript" => {
            if item.transcripts.len() < MAX_TRANSCRIPTS_PER_EPISODE
                && let Some(url) = attr_value(e, "url")
            {
                item.transcripts.push(TranscriptRef {
                    url,
                    mime_type: attr_value(e, "type").map(|s| s.trim().to_ascii_lowercase()),
                    language: attr_value(e, "language").map(|s| trim_chars(s.trim(), 24)),
                });
            }
        }
        "podcast:alternateenclosure" => {
            if !is_empty
                && item.alternates.len() < MAX_ALTERNATES_PER_EPISODE
                && item.pending_alternate.is_none()
                && parent == Some("item")
            {
                let bitrate = attr_value(e, "bitrate")
                    .and_then(|v| v.trim().parse::<u32>().ok())
                    .filter(|v| *v > 0 && *v <= 10_000_000);
                item.pending_alternate = Some(PendingAlternate {
                    url: None,
                    mime_type: attr_value(e, "type")
                        .map(|s| trim_chars(s.trim().to_ascii_lowercase().as_str(), 64)),
                    bitrate,
                    title: attr_value(e, "title").map(|s| trim_chars(s.trim(), 100)),
                });
            }
        }
        "podcast:source" => {
            if let Some(pending) = item.pending_alternate.as_mut()
                && pending.url.is_none()
                && let Some(uri) = attr_value(e, "uri")
            {
                let uri = trim_chars(uri.trim(), MAX_URL_BYTES);
                if !uri.is_empty() {
                    pending.url = Some(uri);
                }
            }
        }
        "itunes:explicit" if parent == Some("item") => {
            // Some hosts put the flag in an attribute instead of text; the
            // episode-level explicit value is not persisted separately.
        }
        _ => {}
    }
}

fn finalize_episode(builder: ItemBuilder, base_url: Option<&str>) -> Option<ParsedEpisode> {
    let raw_enclosure = builder.enclosure_url.trim();
    let enclosure_url = resolve_http_url(base_url, raw_enclosure)?;
    let guid = {
        let g = trim_chars(builder.guid.trim(), 512);
        (!g.is_empty()).then_some(g)
    };
    let guid_key = match &guid {
        Some(g) => g.clone(),
        None => format!("enclosure:{enclosure_url}"),
    };
    let title = {
        let t = trim_chars(builder.title.trim(), 500);
        if t.is_empty() {
            "Untitled episode".to_owned()
        } else {
            t
        }
    };
    let html_raw = if !builder.content.trim().is_empty() {
        builder.content.trim()
    } else if !builder.description.trim().is_empty() {
        builder.description.trim()
    } else {
        builder.summary.trim()
    };
    let description_html = if html_raw.is_empty() {
        None
    } else {
        Some(trim_chars(html_raw, MAX_TEXT_BYTES))
    };
    let description_text = description_html
        .as_deref()
        .map(|h| html_to_text(h, MAX_PLAIN_BYTES))
        .unwrap_or_default();
    let published_at = parse_pub_date(&builder.pub_date);
    let duration_ms = parse_duration_ms(&builder.duration);
    let image_url = builder
        .image_url
        .as_deref()
        .and_then(|u| resolve_http_url(base_url, u));
    let season = builder.season.trim().parse::<i64>().ok();
    let episode_no = builder.episode.trim().parse::<i64>().ok();
    let episode_type = {
        let s = builder.episode_type.trim().to_ascii_lowercase();
        (!s.is_empty()).then_some(trim_chars(&s, 24))
    };
    let chapters_url = builder
        .chapters_url
        .as_deref()
        .and_then(|u| resolve_http_url(base_url, u));
    let mut transcripts: Vec<TranscriptRef> = Vec::new();
    for t in builder.transcripts {
        if let Some(url) = resolve_http_url(base_url, &t.url)
            && !transcripts.iter().any(|x| x.url == url)
        {
            transcripts.push(TranscriptRef {
                url,
                mime_type: t.mime_type,
                language: t.language,
            });
        }
    }
    let mut alternates: Vec<AlternateEnclosure> = Vec::new();
    for a in builder.alternates {
        if let Some(url) = resolve_http_url(base_url, &a.url)
            && url != enclosure_url
            && !alternates.iter().any(|x| x.url == url)
        {
            alternates.push(AlternateEnclosure { url, ..a });
        }
    }
    let _ = builder.link;
    Some(ParsedEpisode {
        guid,
        guid_key,
        title,
        description_html,
        description_text,
        published_at,
        duration_ms,
        enclosure_url,
        mime_type: builder.mime_type.filter(|m| !m.is_empty()),
        size_bytes: builder.size_bytes,
        image_url,
        season,
        episode_no,
        episode_type,
        chapters_url,
        transcripts,
        alternates,
    })
}

pub(crate) fn bytes_contain_ci(haystack: &[u8], needle: &[u8]) -> bool {
    if needle.is_empty() || haystack.len() < needle.len() {
        return false;
    }
    let first = needle[0].to_ascii_lowercase();
    for start in 0..=haystack.len() - needle.len() {
        if haystack[start].to_ascii_lowercase() != first {
            continue;
        }
        if haystack[start..start + needle.len()]
            .iter()
            .zip(needle)
            .all(|(a, b)| a.eq_ignore_ascii_case(b))
        {
            return true;
        }
    }
    false
}

fn append_bounded(buf: &mut String, piece: &str, max_bytes: usize) {
    if buf.len() >= max_bytes || piece.is_empty() {
        return;
    }
    let remaining = max_bytes - buf.len();
    if piece.len() <= remaining {
        buf.push_str(piece);
        return;
    }
    let mut cut = 0;
    for (idx, ch) in piece.char_indices() {
        let next = idx + ch.len_utf8();
        if next > remaining {
            break;
        }
        cut = next;
    }
    buf.push_str(&piece[..cut]);
}

fn resolve_ref(r: &BytesRef<'_>) -> String {
    if let Ok(Some(ch)) = r.resolve_char_ref() {
        return ch.to_string();
    }
    match r.as_ref() {
        "amp" => "&".to_owned(),
        "lt" => "<".to_owned(),
        "gt" => ">".to_owned(),
        "quot" => "\"".to_owned(),
        "apos" => "'".to_owned(),
        other => format!("&{other};"),
    }
}

fn trim_chars(s: &str, max_chars: usize) -> String {
    if s.chars().count() <= max_chars {
        return s.to_owned();
    }
    s.chars()
        .take(max_chars)
        .collect::<String>()
        .trim_end()
        .to_owned()
}

/// Strips tags and decodes the common HTML entities, collapsing whitespace.
pub fn html_to_text(html: &str, max_bytes: usize) -> String {
    let mut without_tags = String::with_capacity(html.len().min(4096));
    let mut in_tag = false;
    for ch in html.chars() {
        match ch {
            '<' => {
                in_tag = true;
                without_tags.push(' ');
            }
            '>' => in_tag = false,
            _ if !in_tag => without_tags.push(ch),
            _ => {}
        }
    }
    let decoded = decode_html_entities(&without_tags);
    let mut out = String::new();
    for word in decoded.split_whitespace() {
        if !out.is_empty() {
            out.push(' ');
        }
        out.push_str(word);
    }
    trim_chars(&out, max_bytes.max(256))
}

pub(crate) fn decode_html_entities(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(start) = rest.find('&') {
        out.push_str(&rest[..start]);
        let tail = &rest[start..];
        let Some(end) = tail.find(';').filter(|&e| e <= 12) else {
            out.push('&');
            rest = &tail[1..];
            continue;
        };
        let entity = &tail[1..end];
        let decoded = match entity {
            "amp" => Some('&'),
            "lt" => Some('<'),
            "gt" => Some('>'),
            "quot" => Some('"'),
            "apos" | "#39" => Some('\''),
            "nbsp" => Some(' '),
            "ndash" | "#8211" => Some('–'),
            "mdash" | "#8212" => Some('—'),
            _ => {
                if let Some(num) = entity
                    .strip_prefix("#x")
                    .or_else(|| entity.strip_prefix("#X"))
                    .and_then(|h| u32::from_str_radix(h, 16).ok())
                    .or_else(|| entity.strip_prefix('#').and_then(|d| d.parse::<u32>().ok()))
                {
                    char::from_u32(num)
                } else {
                    None
                }
            }
        };
        if let Some(ch) = decoded {
            out.push(ch);
            rest = &tail[end + 1..];
        } else {
            out.push_str(&tail[..=end]);
            rest = &tail[end + 1..];
        }
    }
    out.push_str(rest);
    out
}

/// Parses `HH:MM:SS`, `MM:SS` or a plain number of seconds into milliseconds.
pub fn parse_duration_ms(raw: &str) -> Option<u64> {
    let raw = raw.trim();
    if raw.is_empty() {
        return None;
    }
    let secs: u64 = if raw.contains(':') {
        let parts: Vec<&str> = raw.split(':').collect();
        if parts.len() > 3 {
            return None;
        }
        let nums: Option<Vec<u64>> = parts
            .iter()
            .map(|p| p.trim().split('.').next().unwrap_or("").parse::<u64>().ok())
            .collect();
        let nums = nums?;
        match nums.as_slice() {
            [s] => *s,
            [m, s] => m.checked_mul(60)?.checked_add(*s)?,
            [h, m, s] => h
                .checked_mul(3600)?
                .checked_add(m.checked_mul(60)?)?
                .checked_add(*s)?,
            _ => return None,
        }
    } else {
        raw.split('.').next()?.parse::<u64>().ok()?
    };
    if secs == 0 || secs > MAX_DURATION_SECS {
        return None;
    }
    Some(secs.saturating_mul(1000))
}

/// RFC 2822 or ISO 8601 date to Unix seconds (UTC).
pub fn parse_pub_date(raw: &str) -> Option<i64> {
    let raw = raw.trim();
    if raw.is_empty() {
        return None;
    }
    parse_iso_date(raw).or_else(|| parse_rfc2822(raw))
}

fn parse_iso_date(raw: &str) -> Option<i64> {
    let bytes = raw.as_bytes();
    if bytes.len() < 10 || bytes[4] != b'-' || bytes[7] != b'-' {
        return None;
    }
    let year: i64 = raw.get(0..4)?.parse().ok()?;
    let month: u32 = raw.get(5..7)?.parse().ok()?;
    let day: u32 = raw.get(8..10)?.parse().ok()?;
    let mut hour = 0i64;
    let mut minute = 0i64;
    let mut second = 0i64;
    if raw.len() >= 16 && (bytes[10] == b'T' || bytes[10] == b' ') && bytes[13] == b':' {
        hour = raw.get(11..13)?.parse().ok()?;
        minute = raw.get(14..16)?.parse().ok()?;
        if raw.len() >= 19 && bytes[16] == b':' {
            second = raw.get(17..19)?.parse().ok()?;
        }
    }
    let rest = raw.get(10..).unwrap_or("");
    let offset = parse_iso_offset(rest.rsplit_once(['Z', 'z']).map_or(rest, |(_, _)| "Z"))
        .or_else(|| {
            let tail = rest
                .find(['+', '-'])
                .map(|i| &rest[i..])
                .filter(|t| t.len() >= 6 || t.len() == 3);
            tail.and_then(parse_tz_offset)
        })
        .unwrap_or(0);
    let days = days_from_civil(year, month, day)?;
    Some(days * 86_400 + hour * 3600 + minute * 60 + second - offset)
}

fn parse_iso_offset(tail: &str) -> Option<i64> {
    // Used only for a trailing Z; a real numeric offset is handled above.
    let trimmed = tail.trim();
    if trimmed.starts_with('Z') || trimmed.starts_with('z') {
        Some(0)
    } else {
        None
    }
}

fn parse_rfc2822(raw: &str) -> Option<i64> {
    let tokens: Vec<&str> = raw.split_whitespace().collect();
    let month_idx = tokens
        .iter()
        .position(|t| month_number(t.trim_end_matches(',')).is_some())?;
    if month_idx == 0 || month_idx + 2 >= tokens.len() {
        return None;
    }
    let day: u32 = tokens[month_idx - 1].trim_end_matches(',').parse().ok()?;
    let month = month_number(tokens[month_idx].trim_end_matches(','))?;
    let year_token = tokens[month_idx + 1].trim_end_matches(',');
    let mut year: i64 = year_token.parse().ok()?;
    if year < 100 {
        year += if year < 70 { 2000 } else { 1900 };
    }
    let time = tokens[month_idx + 2];
    let mut time_parts = time.split(':');
    let hour: i64 = time_parts.next()?.parse().ok()?;
    let minute: i64 = time_parts.next()?.parse().ok()?;
    let second: i64 = time_parts
        .next()
        .and_then(|s| s.trim_end_matches(',').parse().ok())
        .unwrap_or(0);
    let offset = tokens
        .get(month_idx + 3)
        .map(|t| parse_tz_offset(t.trim_end_matches(',')))
        .unwrap_or(Some(0))
        .unwrap_or(0);
    let days = days_from_civil(year, month, day)?;
    Some(days * 86_400 + hour * 3600 + minute * 60 + second - offset)
}

fn parse_tz_offset(token: &str) -> Option<i64> {
    let t = token.trim();
    if t.is_empty() {
        return Some(0);
    }
    if t.eq_ignore_ascii_case("gmt")
        || t.eq_ignore_ascii_case("utc")
        || t.eq_ignore_ascii_case("ut")
        || t == "Z"
        || t == "z"
    {
        return Some(0);
    }
    if let Some(rest) = t.strip_prefix('+').or_else(|| t.strip_prefix('-')) {
        let sign = if t.starts_with('-') { -1 } else { 1 };
        let digits: String = rest.chars().filter(|c| *c != ':').collect();
        if !digits.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        if digits.len() == 4 {
            let h: i64 = digits[0..2].parse().ok()?;
            let m: i64 = digits[2..4].parse().ok()?;
            return Some(sign * (h * 3600 + m * 60));
        }
        if digits.len() == 2 {
            let h: i64 = digits.parse().ok()?;
            return Some(sign * h * 3600);
        }
        return None;
    }
    Some(match t.to_ascii_uppercase().as_str() {
        "EST" => -5 * 3600,
        "EDT" => -4 * 3600,
        "CST" => -6 * 3600,
        "CDT" => -5 * 3600,
        "MST" => -7 * 3600,
        "MDT" => -6 * 3600,
        "PST" => -8 * 3600,
        "PDT" => -7 * 3600,
        "CET" => 3600,
        "CEST" => 2 * 3600,
        "EET" => 2 * 3600,
        "EEST" => 3 * 3600,
        "BST" => 3600,
        "JST" => 9 * 3600,
        "IST" => 5 * 3600 + 1800,
        "TRT" => 3 * 3600,
        _ => 0,
    })
}

fn month_number(token: &str) -> Option<u32> {
    let m = match token.to_ascii_lowercase().as_str() {
        "jan" | "january" => 1,
        "feb" | "february" => 2,
        "mar" | "march" => 3,
        "apr" | "april" => 4,
        "may" => 5,
        "jun" | "june" => 6,
        "jul" | "july" => 7,
        "aug" | "august" => 8,
        "sep" | "sept" | "september" => 9,
        "oct" | "october" => 10,
        "nov" | "november" => 11,
        "dec" | "december" => 12,
        _ => return None,
    };
    Some(m)
}

/// Days since 1970-01-01 from a proleptic Gregorian date (Howard Hinnant).
fn days_from_civil(year: i64, month: u32, day: u32) -> Option<i64> {
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return None;
    }
    let y = year - i64::from(month <= 2);
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = i64::from(month) + if month > 2 { -3 } else { 9 };
    let doy = (153 * mp + 2) / 5 + i64::from(day) - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    Some(era * 146_097 + doe - 719_468)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn feed(extra_channel: &str, item_extra: &str) -> String {
        format!(
            r##"<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
     xmlns:podcast="https://podcastindex.org/namespace/1.0"
     xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel>
    <title>Deneme &amp; Podcast</title>
    <link>https://example.com/show</link>
    <description><![CDATA[<p>A <b>show</b> about things.</p>]]></description>
    <language>tr</language>
    <itunes:author>Melih</itunes:author>
    <itunes:image href="https://example.com/cover.jpg" />
    <itunes:category text="Society &amp; Culture"><itunes:category text="Documentary" /></itunes:category>
    <podcast:guid>podcast-guid-1</podcast:guid>
    {extra_channel}
    <item>
      <title>Bölüm 1</title>
      <guid isPermaLink="false">ep-1</guid>
      <pubDate>Wed, 02 Oct 2024 08:00:00 +0300</pubDate>
      <itunes:duration>01:02:03</itunes:duration>
      <description><![CDATA[<p>Notlar &amp; açıklama</p>]]></description>
      <enclosure url="https://cdn.example.com/ep1.mp3" type="audio/mpeg" length="12345" />
      <itunes:image href="https://example.com/ep1.jpg" />
      <itunes:season>2</itunes:season>
      <itunes:episode>7</itunes:episode>
      <itunes:episodeType>full</itunes:episodeType>
      <podcast:chapters url="https://example.com/chapters.json" type="application/json+chapters" />
      <podcast:transcript url="https://example.com/ep1.vtt" type="text/vtt" language="tr" />
      {item_extra}
    </item>
  </channel>
</rss>"##
        )
    }

    #[test]
    fn parses_channel_and_episode_fields() {
        let xml = feed("", "");
        let parsed = parse_feed(xml.as_bytes(), None).unwrap();
        assert_eq!(parsed.title, "Deneme & Podcast");
        assert_eq!(parsed.author, "Melih");
        assert_eq!(parsed.description, "A show about things.");
        assert!(!parsed.explicit);
        assert_eq!(
            parsed.image_url.as_deref(),
            Some("https://example.com/cover.jpg")
        );
        assert_eq!(parsed.podcast_guid.as_deref(), Some("podcast-guid-1"));
        assert_eq!(parsed.categories, vec!["Society & Culture", "Documentary"]);
        assert_eq!(parsed.episodes.len(), 1);
        let ep = &parsed.episodes[0];
        assert_eq!(ep.title, "Bölüm 1");
        assert_eq!(ep.guid.as_deref(), Some("ep-1"));
        assert_eq!(ep.guid_key, "ep-1");
        assert_eq!(ep.published_at, Some(1_727_845_200));
        assert_eq!(ep.duration_ms, Some(3_723_000));
        assert_eq!(ep.enclosure_url, "https://cdn.example.com/ep1.mp3");
        assert_eq!(ep.mime_type.as_deref(), Some("audio/mpeg"));
        assert_eq!(ep.size_bytes, Some(12345));
        assert_eq!(ep.description_text, "Notlar & açıklama");
        assert_eq!(ep.image_url.as_deref(), Some("https://example.com/ep1.jpg"));
        assert_eq!(ep.season, Some(2));
        assert_eq!(ep.episode_no, Some(7));
        assert_eq!(ep.episode_type.as_deref(), Some("full"));
        assert_eq!(
            ep.chapters_url.as_deref(),
            Some("https://example.com/chapters.json")
        );
    }

    #[test]
    fn parses_podcasting2_transcripts_and_alternate_enclosures() {
        let xml = r#"<rss xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel>
          <title>Show</title><item><title>E</title><guid>g</guid>
            <enclosure url="https://cdn.example/main.mp3" type="audio/mpeg" />
            <podcast:alternateEnclosure type="audio/opus" bitrate="64000" title="Low">
              <podcast:source uri="https://cdn.example/low.opus" />
            </podcast:alternateEnclosure>
            <podcast:alternateEnclosure type="audio/mp4" bitrate="128000">
              <podcast:source uri="/alt.m4a" />
            </podcast:alternateEnclosure>
            <podcast:transcript url="/ep.vtt" type="text/vtt" language="tr" />
            <podcast:transcript url="https://cdn.example/ep.json" type="application/json" language="en" />
          </item></channel></rss>"#;
        let parsed = parse_feed(xml.as_bytes(), Some("https://example.com/feed.xml")).unwrap();
        let ep = &parsed.episodes[0];
        assert_eq!(ep.transcripts.len(), 2);
        assert_eq!(ep.transcripts[0].url, "https://example.com/ep.vtt");
        assert_eq!(ep.transcripts[0].language.as_deref(), Some("tr"));
        assert_eq!(ep.transcripts[1].url, "https://cdn.example/ep.json");
        assert_eq!(ep.alternates.len(), 2);
        assert_eq!(ep.alternates[0].url, "https://cdn.example/low.opus");
        assert_eq!(ep.alternates[0].bitrate, Some(64000));
        assert_eq!(ep.alternates[0].title.as_deref(), Some("Low"));
        assert_eq!(ep.alternates[1].url, "https://example.com/alt.m4a");
    }

    #[test]
    fn deeply_nested_xml_is_rejected() {
        let mut xml = String::from("<rss><channel><title>X</title><item><title>E</title>");
        for _ in 0..100 {
            xml.push_str("<a>");
        }
        xml.push('x');
        for _ in 0..100 {
            xml.push_str("</a>");
        }
        xml.push_str("</item></channel></rss>");
        assert!(matches!(
            parse_feed(xml.as_bytes(), None),
            Err(FeedError::Xml(_))
        ));
    }

    #[test]
    fn rejects_doctype_and_oversized_input() {
        let xml = "<!DOCTYPE rss [<!ENTITY x \"boom\">]><rss><channel></channel></rss>";
        assert_eq!(
            parse_feed(xml.as_bytes(), None),
            Err(FeedError::ForbiddenDoctype)
        );
        let huge = vec![b' '; MAX_FEED_BYTES + 1];
        assert_eq!(parse_feed(&huge, None), Err(FeedError::TooLarge));
    }

    #[test]
    fn xml_entities_and_dangling_ampersands_are_safe() {
        let xml = r#"<rss><channel><title>A &amp; B &unknown; C</title>
        <item><title>T &amp; T</title><guid>g</guid>
        <enclosure url="https://cdn.example/x.mp3" type="audio/mpeg" /></item>
        </channel></rss>"#;
        let parsed = parse_feed(xml.as_bytes(), None).unwrap();
        assert_eq!(parsed.title, "A & B &unknown; C");
        assert_eq!(parsed.episodes[0].title, "T & T");
    }

    #[test]
    fn relative_urls_resolve_against_base() {
        let xml = r#"<rss><channel><title>X</title>
        <item><title>E</title><enclosure url="/audio/e.mp3" type="audio/mpeg" /></item>
        </channel></rss>"#;
        let parsed = parse_feed(xml.as_bytes(), Some("https://example.com/feed.xml")).unwrap();
        assert_eq!(
            parsed.episodes[0].enclosure_url,
            "https://example.com/audio/e.mp3"
        );
        let parsed = parse_feed(xml.as_bytes(), None).unwrap();
        assert!(
            parsed.episodes.is_empty(),
            "relative enclosure without base is skipped"
        );
    }

    #[test]
    fn rejects_non_http_schemes_and_duplicates() {
        let xml = r#"<rss><channel><title>X</title>
        <item><title>Bad</title><enclosure url="file:///etc/passwd" type="audio/mpeg" /></item>
        <item><title>One</title><guid>same</guid><enclosure url="https://cdn.example/1.mp3" /></item>
        <item><title>Two</title><guid>same</guid><enclosure url="https://cdn.example/2.mp3" /></item>
        </channel></rss>"#;
        let parsed = parse_feed(xml.as_bytes(), None).unwrap();
        assert_eq!(parsed.episodes.len(), 1);
        assert_eq!(parsed.episodes[0].title, "One");
    }

    #[test]
    fn atom_is_unsupported() {
        let xml = r#"<feed xmlns="http://www.w3.org/2005/Atom"><title>X</title></feed>"#;
        assert!(matches!(
            parse_feed(xml.as_bytes(), None),
            Err(FeedError::Unsupported(_))
        ));
    }

    #[test]
    fn durations_and_dates() {
        assert_eq!(parse_duration_ms("1800"), Some(1_800_000));
        assert_eq!(parse_duration_ms("45:10"), Some(2_710_000));
        assert_eq!(parse_duration_ms("1:02:03"), Some(3_723_000));
        assert_eq!(parse_duration_ms("0"), None);
        assert_eq!(parse_duration_ms("not-a-number"), None);
        assert_eq!(
            parse_pub_date("Wed, 02 Oct 2024 08:00:00 +0300"),
            Some(1_727_845_200)
        );
        assert_eq!(parse_pub_date("2024-10-02T05:00:00Z"), Some(1_727_845_200));
        assert_eq!(parse_tz_offset("+😀"), None);
        assert_eq!(parse_tz_offset("+€0"), None);
        assert_eq!(
            parse_pub_date("2024-10-02T05:00:00+😀"),
            Some(1_727_845_200)
        );
        assert_eq!(parse_pub_date("garbage"), None);
    }

    #[test]
    fn item_limit_caps_episodes() {
        let mut xml = String::from("<rss><channel><title>X</title>");
        for i in 0..(MAX_EPISODES_PARSED + 50) {
            xml.push_str(&format!(
                "<item><title>E{i}</title><guid>g{i}</guid><enclosure url=\"https://cdn.example/{i}.mp3\"/></item>"
            ));
        }
        xml.push_str("</channel></rss>");
        let parsed = parse_feed(xml.as_bytes(), None).unwrap();
        assert_eq!(parsed.episodes.len(), MAX_EPISODES_PARSED);
    }
}
