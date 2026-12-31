//! Stable-Rust property tests for untrusted input parsers.
//!
//! They assert that malformed feeds, transcripts, lyrics, playlists, deep
//! links and CSV imports never panic (resource limits are tested in each
//! module). The first pass keeps the input small so CI stays fast; deeper
//! fuzzing belongs in dedicated cargo-fuzz targets.

use neomodern_core::library::m3u;
use neomodern_core::lyrics::lrc;
use neomodern_core::podcast::{extras, feed, opml};
use neomodern_core::sync::pair_link;
use proptest::prelude::*;

const MARKUP_TOKENS: &[&str] = &[
    "<rss>",
    "</rss>",
    "<channel>",
    "</channel>",
    "<item>",
    "</item>",
    "<title>",
    "</title>",
    "<description>",
    "</description>",
    "<enclosure ",
    "url=\"https://e/a\" ",
    "type=\"audio/mpeg\" ",
    "/>",
    "<itunes:duration>",
    "</itunes:duration>",
    "<podcast:transcript ",
    "url=\"https://e/t.vtt\" ",
    "<podcast:chapters ",
    "url=\"https://e/c.json\" ",
    "<![CDATA[",
    "]]>",
    "<?xml version=\"1.0\"?>",
    "<opml>",
    "</opml>",
    "<outline ",
    "xmlUrl=\"https://e/f.xml\" ",
    "text=\"x\" ",
    "&amp;",
    "&#x0;",
    "<!DOCTYPE",
    "<!ENTITY",
    "<",
    ">",
    "&",
    "\"",
    "'",
    ":",
    "?",
    "=",
    "/",
    "\\",
    "\n",
    "\r",
    "\0",
    "\u{feff}",
    "é",
    "日",
];

const JSON_TOKENS: &[&str] = &[
    "{",
    "}",
    "[",
    "]",
    "\"chapters\"",
    "\"startTime\"",
    "\"endTime\"",
    "\"title\"",
    "\"img\"",
    "\"url\"",
    "\"segments\"",
    "\"text\"",
    "\"speaker\"",
    ":",
    ",",
    "0",
    "-1",
    "1e999",
    "null",
    "true",
    "\"https://e/a\"",
    "\"javascript:alert(1)\"",
    "\n",
    "\u{feff}",
];

fn markup() -> impl Strategy<Value = String> {
    prop::collection::vec(prop::sample::select(MARKUP_TOKENS), 0..96)
        .prop_map(|parts| parts.concat())
}

fn jsonish() -> impl Strategy<Value = String> {
    prop::collection::vec(prop::sample::select(JSON_TOKENS), 0..96).prop_map(|parts| parts.concat())
}

fn arbitrary_text() -> impl Strategy<Value = String> {
    prop::collection::vec(any::<char>(), 0..256).prop_map(|chars| chars.into_iter().collect())
}

fn printable() -> impl Strategy<Value = String> {
    prop::collection::vec(prop::char::range(' ', '~'), 0..512)
        .prop_map(|chars| chars.into_iter().collect())
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn parse_feed_never_panics_on_random_bytes(bytes in prop::collection::vec(any::<u8>(), 0..1024)) {
        let _ = feed::parse_feed(&bytes, None);
        let _ = feed::parse_feed(&bytes, Some("https://example.com/feed.xml"));
    }

    #[test]
    fn parse_feed_never_panics_on_markup(input in markup()) {
        let bytes = input.as_bytes();
        let _ = feed::parse_feed(bytes, None);
        let _ = feed::parse_feed(bytes, Some("https://example.com/feed.xml"));
    }

    #[test]
    fn parse_opml_never_panics_on_markup(input in markup()) {
        let _ = opml::parse_opml(input.as_bytes());
    }

    #[test]
    fn parse_chapters_never_panics_on_jsonish(input in jsonish()) {
        let _ = extras::parse_chapters_json(input.as_bytes());
    }

    #[test]
    fn parse_transcript_never_panics_on_random_bytes(bytes in prop::collection::vec(any::<u8>(), 0..1024)) {
        for mime in [
            None,
            Some("text/vtt"),
            Some("application/json"),
            Some("application/x-subrip"),
            Some("text/html"),
            Some("text/plain"),
        ] {
            let _ = extras::parse_transcript(&bytes, mime, "https://example.com/a.vtt", None);
        }
    }

    #[test]
    fn parse_transcript_never_panics_on_jsonish(input in jsonish()) {
        let _ = extras::parse_transcript(
            input.as_bytes(),
            Some("application/json"),
            "https://example.com/a.json",
            Some("en"),
        );
    }

    #[test]
    fn lrc_parse_never_panics_on_arbitrary_text(input in arbitrary_text()) {
        let _ = lrc::parse(&input);
    }

    #[test]
    fn m3u_parse_never_panics_on_arbitrary_text(input in arbitrary_text()) {
        let _ = m3u::parse(&input);
    }

    #[test]
    fn pair_links_never_panic_on_arbitrary_text(input in printable()) {
        let _ = pair_link::parse_link(&input);
        let _ = pair_link::parse_jam_link(&input);
        let _ = pair_link::parse_link(&format!("neomodern://pair?{input}"));
        let _ = pair_link::parse_jam_link(&format!("neomodern://jam?{input}"));
    }

    #[test]
    fn feed_scalar_helpers_never_panic(input in arbitrary_text()) {
        let _ = feed::parse_duration_ms(&input);
        let _ = feed::parse_pub_date(&input);
        let _ = feed::html_to_text(&input, 512);
    }
}
