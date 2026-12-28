//! Feed discovery helpers: Apple Podcasts links and HTML `<link rel=alternate>`.

use super::{resolve_http_url, validate_http_url};
use reqwest::Url;

/// Extracts the numeric Apple Podcasts collection id from a show URL such as
/// `https://podcasts.apple.com/us/podcast/name/id1291579828`.
pub fn apple_podcast_id(raw: &str) -> Option<String> {
    let url = Url::parse(raw.trim()).ok()?;
    let host = url.host_str()?.to_ascii_lowercase();
    if host != "podcasts.apple.com" && !host.ends_with(".podcasts.apple.com") {
        return None;
    }
    for segment in url.path_segments()? {
        if let Some(rest) = segment.strip_prefix("id")
            && !rest.is_empty()
            && rest.len() <= 20
            && rest.chars().all(|c| c.is_ascii_digit())
        {
            return Some(rest.to_owned());
        }
    }
    None
}

/// True when the response looks like HTML rather than an XML feed.
pub fn looks_like_html(content_type: Option<&str>, body: &[u8]) -> bool {
    if let Some(ct) = content_type {
        let ct = ct.to_ascii_lowercase();
        if ct.contains("text/html") || ct.contains("application/xhtml") {
            return true;
        }
        if ct.contains("rss") || ct.contains("atom") || ct.contains("xml") {
            return false;
        }
    }
    let head = String::from_utf8_lossy(&body[..body.len().min(512)])
        .trim_start_matches('\u{feff}')
        .trim_start()
        .to_ascii_lowercase();
    head.starts_with("<!doctype html")
        || head.starts_with("<html")
        || head.starts_with("<head")
        || head.starts_with("<body")
}

/// Finds RSS/Atom `<link rel="alternate">` targets in an HTML page, resolved
/// against `base_url`. Bounded scanner; HTML is not parsed as XML.
pub fn discover_feed_urls(html: &str, base_url: &str) -> Vec<String> {
    let mut out = Vec::new();
    let lower = html.to_ascii_lowercase();
    let bytes = lower.as_bytes();
    let mut i = 0usize;
    let max_links = 5;
    while i + 5 < bytes.len() && out.len() < max_links {
        let Some(rel_pos) = lower[i..].find("<link") else {
            break;
        };
        let start = i + rel_pos;
        let Some(end_rel) = lower[start..].find('>') else {
            break;
        };
        let end = start + end_rel;
        let tag = &html[start + 5..end];
        i = end + 1;
        let attrs = scan_attrs(tag);
        let rel = attrs
            .iter()
            .find(|(k, _)| k == "rel")
            .map(|(_, v)| v.to_ascii_lowercase())
            .unwrap_or_default();
        if !rel.split_whitespace().any(|r| r == "alternate") {
            continue;
        }
        let ty = attrs
            .iter()
            .find(|(k, _)| k == "type")
            .map(|(_, v)| v.to_ascii_lowercase())
            .unwrap_or_default();
        if !(ty.contains("rss") || ty.contains("atom") || ty.contains("feed+xml")) {
            continue;
        }
        let Some(href) = attrs.iter().find(|(k, _)| k == "href").map(|(_, v)| v) else {
            continue;
        };
        if let Some(url) = resolve_http_url(Some(base_url), href)
            && !out.contains(&url)
        {
            out.push(url);
        }
    }
    out
}

/// Validates a direct feed URL (http/https only).
pub fn normalize_feed_url(raw: &str) -> Result<String, super::PodcastError> {
    validate_http_url(raw).map(|u| u.to_string())
}

fn scan_attrs(tag: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    let chars: Vec<char> = tag.chars().collect();
    let mut i = 0usize;
    while i < chars.len() {
        while i < chars.len() && (chars[i].is_whitespace() || chars[i] == '/') {
            i += 1;
        }
        let key_start = i;
        while i < chars.len() && !chars[i].is_whitespace() && chars[i] != '=' {
            i += 1;
        }
        if key_start == i {
            break;
        }
        let key: String = chars[key_start..i]
            .iter()
            .collect::<String>()
            .to_ascii_lowercase();
        while i < chars.len() && chars[i].is_whitespace() {
            i += 1;
        }
        if i >= chars.len() || chars[i] != '=' {
            continue;
        }
        i += 1;
        while i < chars.len() && chars[i].is_whitespace() {
            i += 1;
        }
        if i >= chars.len() {
            break;
        }
        let quote = chars[i];
        let value = if quote == '"' || quote == '\'' {
            i += 1;
            let val_start = i;
            while i < chars.len() && chars[i] != quote {
                i += 1;
            }
            let val: String = chars[val_start..i].iter().collect();
            i += 1;
            val
        } else {
            let val_start = i;
            while i < chars.len() && !chars[i].is_whitespace() {
                i += 1;
            }
            chars[val_start..i].iter().collect()
        };
        out.push((key, decode_attr_entities(&value)));
    }
    out
}

fn decode_attr_entities(s: &str) -> String {
    s.replace("&amp;", "&")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn apple_links_resolve_to_ids() {
        assert_eq!(
            apple_podcast_id("https://podcasts.apple.com/us/podcast/history/id1291579828?uo=4"),
            Some("1291579828".to_owned())
        );
        assert_eq!(
            apple_podcast_id("https://podcasts.apple.com/tr/podcast/id123/"),
            Some("123".to_owned())
        );
        assert_eq!(apple_podcast_id("https://example.com/id123"), None);
        assert_eq!(apple_podcast_id("not a url"), None);
        assert_eq!(
            apple_podcast_id("https://podcasts.apple.com/us/podcast/name/id123abc"),
            None
        );
    }

    #[test]
    fn finds_rss_link_with_relative_url_and_entities() {
        let html = r#"<html><head>
        <link rel="stylesheet" href="/style.css">
        <link rel="alternate" type="application/rss+xml" title="Feed &amp; More" href="/feed.xml?x=1&amp;y=2">
        <LINK REL="alternate" TYPE="application/atom+xml" HREF="https://other.example/atom">
        </head></html>"#;
        let urls = discover_feed_urls(html, "https://example.com/show/page");
        assert_eq!(
            urls,
            vec![
                "https://example.com/feed.xml?x=1&y=2".to_owned(),
                "https://other.example/atom".to_owned()
            ]
        );
    }

    #[test]
    fn ignores_non_feed_links() {
        let html = r#"<link rel="icon" href="/favicon.ico"><link rel="alternate" type="application/json" href="/feed">"#;
        assert!(discover_feed_urls(html, "https://example.com").is_empty());
    }

    #[test]
    fn html_sniffing() {
        assert!(looks_like_html(Some("text/html; charset=utf-8"), b""));
        assert!(looks_like_html(None, b"<!DOCTYPE html><html>"));
        assert!(!looks_like_html(Some("application/rss+xml"), b"<rss>"));
        assert!(!looks_like_html(None, b"<?xml version=\"1.0\"?><rss>"));
    }
}
