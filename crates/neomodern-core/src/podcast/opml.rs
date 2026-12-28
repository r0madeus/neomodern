//! OPML 2.0 subscription list import/export (podcast apps use `type="rss"`
//! outlines with `xmlUrl`).

use super::feed::bytes_contain_ci;
use super::{FeedError, MAX_FEED_BYTES};
use quick_xml::Reader;
use quick_xml::XmlVersion;
use quick_xml::events::{BytesStart, Event};
use serde::{Deserialize, Serialize};

const MAX_OPML_ENTRIES: usize = 5_000;
const MAX_OPML_DEPTH: usize = 64;
const MAX_OPML_EVENTS: usize = 500_000;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OpmlSubscription {
    pub title: String,
    pub feed_url: String,
    #[serde(default)]
    pub html_url: Option<String>,
    #[serde(default)]
    pub category: Option<String>,
}

/// Parses an OPML document and returns valid http(s) feed outlines (deduped).
pub fn parse_opml(bytes: &[u8]) -> Result<Vec<OpmlSubscription>, FeedError> {
    if bytes.len() > MAX_FEED_BYTES {
        return Err(FeedError::TooLarge);
    }
    if bytes_contain_ci(bytes, b"<!doctype") {
        return Err(FeedError::ForbiddenDoctype);
    }
    let text = String::from_utf8_lossy(bytes);
    let text = text.strip_prefix('\u{feff}').unwrap_or(&text);
    let mut reader = Reader::from_str(text);
    reader.config_mut().allow_dangling_amp = true;
    let mut out: Vec<OpmlSubscription> = Vec::new();
    let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
    let mut root_checked = false;
    let mut depth = 0usize;
    // Category title for each open outline level that had no xmlUrl.
    let mut category_stack: Vec<Option<String>> = Vec::new();
    let mut event_count = 0usize;

    loop {
        event_count += 1;
        if event_count > MAX_OPML_EVENTS {
            return Err(FeedError::Xml("document has too many elements".into()));
        }
        let event = reader
            .read_event()
            .map_err(|e| FeedError::Xml(e.to_string()))?;
        match event {
            Event::Start(e) => {
                let name = norm_name(e.name().as_ref());
                if !root_checked {
                    root_checked = true;
                    if name != "opml" {
                        return Err(FeedError::NotAFeed(format!(
                            "unexpected root element <{name}>"
                        )));
                    }
                }
                if depth >= MAX_OPML_DEPTH {
                    return Err(FeedError::Xml("document is nested too deeply".into()));
                }
                if name == "outline" {
                    let attrs = attrs_map(&e);
                    if let Some(sub) = outline_entry(&attrs, &category_stack) {
                        push_unique(&mut out, &mut seen, sub);
                        category_stack.push(None);
                    } else {
                        category_stack.push(
                            attrs
                                .get("text")
                                .cloned()
                                .or_else(|| attrs.get("title").cloned()),
                        );
                    }
                }
                depth += 1;
            }
            Event::Empty(e) => {
                let name = norm_name(e.name().as_ref());
                if !root_checked {
                    root_checked = true;
                    if name != "opml" {
                        return Err(FeedError::NotAFeed(format!(
                            "unexpected root element <{name}>"
                        )));
                    }
                }
                if name == "outline" {
                    let attrs = attrs_map(&e);
                    if let Some(sub) = outline_entry(&attrs, &category_stack) {
                        push_unique(&mut out, &mut seen, sub);
                    }
                }
            }
            Event::End(e) => {
                let name = norm_name(e.name().as_ref());
                if name == "outline" && depth > 0 {
                    category_stack.pop();
                }
                depth = depth.saturating_sub(1);
            }
            Event::DocType(_) => return Err(FeedError::ForbiddenDoctype),
            Event::Eof => break,
            _ => {}
        }
        if out.len() >= MAX_OPML_ENTRIES {
            break;
        }
    }
    if !root_checked {
        return Err(FeedError::NotAFeed("empty document".into()));
    }
    Ok(out)
}

fn outline_entry(
    attrs: &std::collections::HashMap<String, String>,
    category_stack: &[Option<String>],
) -> Option<OpmlSubscription> {
    let feed_url = attrs.get("xmlurl")?;
    let feed_url = super::resolve_http_url(None, feed_url)?;
    let title = attrs
        .get("title")
        .or_else(|| attrs.get("text"))
        .map(|s| s.trim().chars().take(200).collect::<String>())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "Untitled podcast".to_owned());
    let html_url = attrs
        .get("htmlurl")
        .and_then(|u| super::resolve_http_url(None, u));
    let category = category_stack
        .iter()
        .rev()
        .flatten()
        .next()
        .cloned()
        .or_else(|| attrs.get("category").cloned());
    Some(OpmlSubscription {
        title,
        feed_url,
        html_url,
        category,
    })
}

fn push_unique(
    out: &mut Vec<OpmlSubscription>,
    seen: &mut std::collections::HashSet<String>,
    sub: OpmlSubscription,
) {
    if seen.insert(sub.feed_url.clone()) {
        out.push(sub);
    }
}

fn attrs_map(e: &BytesStart<'_>) -> std::collections::HashMap<String, String> {
    let mut out = std::collections::HashMap::new();
    for attr in e.attributes() {
        let Ok(attr) = attr else { continue };
        let key = attr.key.as_ref().trim().to_ascii_lowercase();
        let value = attr
            .normalized_value(XmlVersion::Explicit1_0)
            .map(|c| c.into_owned())
            .unwrap_or_else(|_| attr.value.to_string());
        out.entry(key).or_insert(value);
    }
    out
}

fn norm_name(raw: &str) -> String {
    raw.trim().to_ascii_lowercase()
}

fn escape_xml(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            _ => out.push(ch),
        }
    }
    out
}

/// Renders an OPML 2.0 subscription list.
pub fn write_opml(subscriptions: &[OpmlSubscription]) -> String {
    let mut out = String::from(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"2.0\">\n  <head><title>NeoModern Podcasts</title></head>\n  <body>\n",
    );
    for sub in subscriptions {
        out.push_str("    <outline type=\"rss\"");
        out.push_str(&format!(" text=\"{}\"", escape_xml(&sub.title)));
        out.push_str(&format!(" title=\"{}\"", escape_xml(&sub.title)));
        out.push_str(&format!(" xmlUrl=\"{}\"", escape_xml(&sub.feed_url)));
        if let Some(html) = &sub.html_url {
            out.push_str(&format!(" htmlUrl=\"{}\"", escape_xml(html)));
        }
        out.push_str(" />\n");
    }
    out.push_str("  </body>\n</opml>\n");
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_nested_outlines_and_dedupes() {
        let opml = br#"<?xml version="1.0"?>
<opml version="2.0"><head><title>Podcasts</title></head><body>
  <outline text="Tech">
    <outline type="rss" text="Show A" title="Show A" xmlUrl="https://example.com/a.xml" htmlUrl="https://example.com/a" />
    <outline type="rss" text="Show A again" xmlUrl="https://example.com/a.xml" />
  </outline>
  <outline type="rss" text="Bad" xmlUrl="javascript:alert(1)" />
  <outline type="rss" text="Show B" xmlUrl="http://example.org/b/rss" />
</body></opml>"#;
        let list = parse_opml(opml).unwrap();
        assert_eq!(list.len(), 2);
        assert_eq!(list[0].title, "Show A");
        assert_eq!(list[0].category.as_deref(), Some("Tech"));
        assert_eq!(list[1].feed_url, "http://example.org/b/rss");
    }

    #[test]
    fn rejects_deep_nesting() {
        let mut opml = String::from("<opml><body>");
        for _ in 0..100 {
            opml.push_str("<outline text=\"x\">");
        }
        for _ in 0..100 {
            opml.push_str("</outline>");
        }
        opml.push_str("</body></opml>");
        assert!(parse_opml(opml.as_bytes()).is_err());
    }

    #[test]
    fn round_trip_and_rejects_doctype() {
        let subs = vec![OpmlSubscription {
            title: "A & B <3".into(),
            feed_url: "https://example.com/feed.xml?a=1&b=2".into(),
            html_url: None,
            category: None,
        }];
        let xml = write_opml(&subs);
        assert_eq!(parse_opml(xml.as_bytes()).unwrap(), subs);
        assert_eq!(
            parse_opml(b"<!DOCTYPE opml><opml/>"),
            Err(FeedError::ForbiddenDoctype)
        );
    }
}
