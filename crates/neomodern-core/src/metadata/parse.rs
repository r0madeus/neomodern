//! Title and uploader parsing for downloaded tracks.
//!
//! YouTube titles are messy and the uploader is often a label or compilation
//! channel (`MüzikPlay`, `netd müzik`, `...Records`, `...VEVO`) rather than
//! the artist. Instead of blacklisting channel names, we build two
//! hypotheses for a title that has a separator:
//!
//! * A: `(title left, title right)` — "Pink Floyd - Time" -> ("Pink Floyd", "Time")
//! * B: `(uploader, full title)` — "Another Brick in the Wall - Part 2" by
//!   "Pink Floyd" -> ("Pink Floyd", "Another Brick in the Wall - Part 2")
//!
//! Which one is right is decided by the score a catalog lookup gives each
//! hypothesis ([`choose_best_hypothesis`]). Generic uploader suffixes are
//! only a tie-breaker, never a hard rule, so non-English and independent
//! uploaders work the same way.

use super::scoring::normalize;
use crate::library::tags::clean_online_title;

/// One possible (artist, title) reading of a downloaded track.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TitleHypothesis {
    pub artist: String,
    pub title: String,
    /// True when the uploader/channel is used as the artist (hypothesis B).
    pub from_channel: bool,
    /// True when the channel name contains a generic label/uploader suffix.
    /// Used only to break ties between equally scored hypotheses.
    pub generic_channel: bool,
}

/// Separators between an artist and a song title in upload titles.
const SEPARATORS: &[&str] = &[" - ", " – ", " — ", " | ", " // "];

/// Generic uploader tokens: never used to reject a hypothesis, only as a
/// tie-breaker when two hypotheses score the same.
const GENERIC_TOKENS: &[&str] = &[
    "records",
    "record",
    "music",
    "vevo",
    "tv",
    "official",
    "entertainment",
    "lyrics",
    "lyric",
    "müzik",
    "muzik",
    "prodüksiyon",
    "produksiyon",
    "production",
    "channel",
    "media",
    "label",
    "audio",
    "topic",
    "songs",
    "song",
    "video",
    "videos",
    "netd",
    "klip",
    "klipler",
    "muzikplay",
];

/// Substrings that mark a channel as a generic uploader even when they are
/// glued into one word (`MüzikPlay`, `netdmüzik`, `ArtistVEVO`).
const GENERIC_SUBSTRINGS: &[&str] = &[
    "vevo",
    "topic",
    "prodüksiyon",
    "produksiyon",
    "production",
    "muzikplay",
    "müzikplay",
];

/// True when `channel` looks like a label/compilation/uploader channel.
pub fn is_generic_channel(channel: &str) -> bool {
    let normalized = normalize(channel);
    if normalized.is_empty() {
        return true;
    }
    if normalized
        .split_whitespace()
        .any(|token| GENERIC_TOKENS.contains(&token))
    {
        return true;
    }
    let compact = normalized.replace(' ', "");
    GENERIC_SUBSTRINGS
        .iter()
        .any(|needle| compact.contains(needle))
}

/// Removes the ` - Topic` suffix and surrounding whitespace from an uploader.
pub fn clean_channel(channel: &str) -> String {
    let trimmed = channel.trim();
    trimmed
        .strip_suffix(" - Topic")
        .unwrap_or(trimmed)
        .trim()
        .to_owned()
}

/// Splits a title on the first supported separator into `(left, right)`.
/// Both sides must be non-empty.
pub fn split_artist_title(title: &str) -> Option<(&str, &str)> {
    // Bracketed form: Artist「Song」.
    if let Some(open) = title.find('「')
        && let Some(rel_close) = title[open..].find('」')
    {
        let close = open + rel_close;
        let left = title[..open].trim();
        let right = title[open + '「'.len_utf8()..close].trim();
        if !left.is_empty() && !right.is_empty() {
            return Some((left, right));
        }
    }
    let mut best: Option<(usize, &str)> = None;
    for sep in SEPARATORS {
        if let Some(pos) = title.find(sep)
            && best.is_none_or(|(p, _)| pos < p)
        {
            best = Some((pos, sep));
        }
    }
    let (pos, sep) = best?;
    let left = title[..pos].trim();
    let right = title[pos + sep.len()..].trim();
    (!left.is_empty() && !right.is_empty()).then_some((left, right))
}

/// Builds the candidate (artist, title) readings for a downloaded track.
///
/// The result is ordered: separator split (A) first, channel reading (B)
/// second, deduplicated by normalised artist/title. A title without a
/// separator has a single reading.
pub fn title_hypotheses(raw_title: &str, raw_channel: &str) -> Vec<TitleHypothesis> {
    let cleaned_title = clean_online_title(raw_title);
    let cleaned_title = if cleaned_title.trim().is_empty() {
        raw_title.trim().to_owned()
    } else {
        cleaned_title
    };
    let channel = clean_channel(raw_channel);
    let generic = is_generic_channel(&channel);

    let split = split_artist_title(&cleaned_title).map(|(l, r)| (l.to_owned(), r.to_owned()));
    let has_split = split.is_some();
    let mut out: Vec<TitleHypothesis> = Vec::new();
    let mut seen: Vec<(String, String)> = Vec::new();
    let mut push = |artist: String, title: String, from_channel: bool| {
        let artist = artist.trim().to_owned();
        let title = title.trim().to_owned();
        if artist.is_empty() && title.is_empty() {
            return;
        }
        let key = (normalize(&artist), normalize(&title));
        if seen.contains(&key) {
            return;
        }
        seen.push(key);
        out.push(TitleHypothesis {
            artist,
            title,
            from_channel,
            generic_channel: generic,
        });
    };

    // Hypothesis A: "Artist - Title".
    if let Some((left, right)) = split {
        push(clean_online_title(&left), clean_online_title(&right), false);
    }
    // Hypothesis B: uploader is the artist, the whole title is the song.
    if !channel.is_empty() {
        push(channel, cleaned_title.clone(), true);
    } else if !has_split {
        // No channel and no separator: keep the cleaned title only.
        push(String::new(), cleaned_title, false);
    }
    out
}

/// Picks the hypothesis with the highest catalog score. Ties prefer:
/// 1. a non-generic channel, 2. the separator split (A) over the raw channel.
pub fn choose_best_hypothesis(hypotheses: &[TitleHypothesis], scores: &[u8]) -> usize {
    let mut best = 0usize;
    let mut best_key = (0u8, false, false);
    for (i, h) in hypotheses.iter().enumerate() {
        let score = scores.get(i).copied().unwrap_or(0);
        // Higher is better: score, then non-generic channel, then A.
        let key = (score, !h.generic_channel, !h.from_channel);
        if i == 0 || key > best_key {
            best = i;
            best_key = key;
        }
    }
    best
}

/// The primary artist of a credit: `"A feat. B"` / `"A ft. B"` / `"A featuring B"`
/// become `"A"`. Used for `album_artist` on collaborations.
pub fn album_artist_for(artist: &str) -> String {
    let lower = artist.to_lowercase();
    let mut cut: Option<usize> = None;
    for marker in [" feat. ", " feat ", " ft. ", " ft ", " featuring "] {
        if let Some(pos) = lower.find(marker)
            && cut.is_none_or(|c| pos < c)
        {
            cut = Some(pos);
        }
    }
    match cut {
        Some(pos) => {
            let primary = artist[..pos].trim();
            if primary.is_empty() {
                artist.trim().to_owned()
            } else {
                primary.to_owned()
            }
        }
        None => artist.trim().to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pairs(hs: &[TitleHypothesis]) -> Vec<(&str, &str)> {
        hs.iter()
            .map(|h| (h.artist.as_str(), h.title.as_str()))
            .collect()
    }

    #[test]
    fn splits_artist_and_title_with_global_separators() {
        for (raw, left, right) in [
            ("Pink Floyd - Time", "Pink Floyd", "Time"),
            ("Pink Floyd – Time", "Pink Floyd", "Time"),
            ("Pink Floyd — Time", "Pink Floyd", "Time"),
            ("Pink Floyd | Time", "Pink Floyd", "Time"),
            ("Pink Floyd // Time", "Pink Floyd", "Time"),
        ] {
            let hs = title_hypotheses(raw, "SomeChannel");
            assert!(
                hs.iter()
                    .any(|h| h.artist == left && h.title == right && !h.from_channel),
                "{raw}: {:?}",
                pairs(&hs)
            );
        }
        let hs = title_hypotheses("Sezen Aksu「Gidiyorum」", "Kanal");
        assert!(
            hs.iter()
                .any(|h| h.artist == "Sezen Aksu" && h.title == "Gidiyorum" && !h.from_channel),
            "{:?}",
            pairs(&hs)
        );
    }

    #[test]
    fn builds_both_hypotheses_for_a_dash_title() {
        let hs = title_hypotheses("Müzik - Parça", "MüzikPlay");
        assert_eq!(
            pairs(&hs),
            vec![("Müzik", "Parça"), ("MüzikPlay", "Müzik - Parça")]
        );
        assert!(!hs[0].from_channel && hs[0].generic_channel);
        assert!(hs[1].from_channel && hs[1].generic_channel);

        // A song whose own title contains " - Part 2": both readings exist.
        let hs = title_hypotheses("Another Brick in the Wall - Part 2", "Pink Floyd");
        assert_eq!(
            pairs(&hs),
            vec![
                ("Another Brick in the Wall", "Part 2"),
                ("Pink Floyd", "Another Brick in the Wall - Part 2")
            ]
        );
        assert!(!hs[1].generic_channel);
    }

    #[test]
    fn topic_channels_are_cleaned_and_video_noise_removed() {
        let hs = title_hypotheses("Midnight City (Official Video)", "M83 - Topic");
        assert_eq!(pairs(&hs), vec![("M83", "Midnight City")]);
        assert!(!hs[0].generic_channel);
    }

    #[test]
    fn generic_channels_are_detected_without_a_channel_blacklist() {
        for generic in [
            "MüzikPlay",
            "netd müzik",
            "Sony Music Entertainment",
            "SomeArtistVEVO",
            "Lyrics Channel",
            "Global Records",
            "Prodüksiyon TV",
        ] {
            assert!(is_generic_channel(generic), "{generic}");
        }
        for real in ["Pink Floyd", "Sezen Aksu", "M83", "Tyler, The Creator"] {
            assert!(!is_generic_channel(real), "{real}");
        }
    }

    #[test]
    fn catalog_score_decides_between_hypotheses_with_generic_only_as_tie_breaker() {
        let a = TitleHypothesis {
            artist: "Another Brick in the Wall".into(),
            title: "Part 2".into(),
            from_channel: false,
            generic_channel: false,
        };
        let b = TitleHypothesis {
            artist: "Pink Floyd".into(),
            title: "Another Brick in the Wall - Part 2".into(),
            from_channel: true,
            generic_channel: false,
        };
        assert_eq!(
            choose_best_hypothesis(&[a.clone(), b.clone()], &[60, 92]),
            1
        );
        assert_eq!(
            choose_best_hypothesis(&[a.clone(), b.clone()], &[90, 40]),
            0
        );

        // Equal scores: non-generic channel wins over a generic one, and A
        // wins over raw channel when both channels look fine.
        let generic_b = TitleHypothesis {
            generic_channel: true,
            ..b.clone()
        };
        assert_eq!(
            choose_best_hypothesis(&[a.clone(), generic_b], &[70, 70]),
            0
        );
        assert_eq!(choose_best_hypothesis(&[a, b.clone()], &[80, 80]), 0);
        assert_eq!(choose_best_hypothesis(&[b], &[50]), 0);
        assert_eq!(choose_best_hypothesis(&[], &[]), 0);
    }

    #[test]
    fn album_artist_uses_the_primary_artist_for_collaborations() {
        assert_eq!(
            album_artist_for("Daft Punk feat. Pharrell Williams"),
            "Daft Punk"
        );
        assert_eq!(album_artist_for("Artist A ft. Artist B"), "Artist A");
        assert_eq!(album_artist_for("Artist A featuring Artist B"), "Artist A");
        assert_eq!(album_artist_for("Tyler, The Creator"), "Tyler, The Creator");
        assert_eq!(album_artist_for("Pink Floyd"), "Pink Floyd");
    }
}
