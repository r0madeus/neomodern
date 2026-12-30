//! Podcast subscriptions and per-profile episode state in the replicated
//! record (docs/SYNC.md, schema v25).
//!
//! Feeds and episode files stay local; only the subscription, its
//! auto-download/pinned flags and each episode's progress/completion/selected
//! stream travel. Subscriptions are keyed by feed URL and episode state by
//! `(feed_url, guid_key)` so a show/episode the other device has not fetched
//! yet stays unresolved in `sync_*` and is materialised as soon as a refresh
//! adds it.

use super::ctx::Ctx;
use super::hlc::Hlc;
use super::key::truncate_bytes;
use super::rows;
use super::{CaptureReport, MAX_PODCAST_TEXT_BYTES, PodcastStateRecord, PodcastSubRecord, Result};
use crate::library::ProfileId;
use crate::podcast::{AlternateEnclosure, validate_http_url};
use rusqlite::{Connection, OptionalExtension, params};
use std::collections::HashMap;

fn field(s: &str) -> String {
    truncate_bytes(s, MAX_PODCAST_TEXT_BYTES)
        .trim_end()
        .to_owned()
}

fn opt_url(raw: Option<&str>) -> Option<String> {
    raw.and_then(|u| validate_http_url(u).ok().map(|u| u.to_string()))
}

fn url(raw: &str) -> Option<String> {
    validate_http_url(raw).ok().map(|u| u.to_string())
}

struct LocalSub {
    feed_url: String,
    title: String,
    author: String,
    image_url: Option<String>,
    homepage_url: Option<String>,
    language: Option<String>,
    explicit: bool,
    auto_download: bool,
    pinned: bool,
}

struct LocalState {
    feed_url: String,
    episode_key: String,
    enclosure_url: String,
    position_ms: i64,
    completed: bool,
    last_played_at: Option<i64>,
    played_at: Option<i64>,
    selected_enclosure_url: Option<String>,
}

fn local_subs(conn: &Connection, p: ProfileId) -> Result<Vec<LocalSub>> {
    let mut st = conn.prepare(
        "SELECT f.feed_url, f.title, f.author, f.image_url, f.homepage_url, f.language,
                f.explicit, s.auto_download, s.pinned
         FROM podcast_subscriptions s
         JOIN podcast_feeds f ON f.id = s.feed_id
         WHERE s.profile_id = ?1 ORDER BY f.feed_url",
    )?;
    let rows = st.query_map([p.0], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, Option<String>>(3)?,
            r.get::<_, Option<String>>(4)?,
            r.get::<_, Option<String>>(5)?,
            r.get::<_, i64>(6)? != 0,
            r.get::<_, i64>(7)? != 0,
            r.get::<_, i64>(8)? != 0,
        ))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (feed_url, title, author, image, homepage, language, explicit, auto_download, pinned) =
            row?;
        if validate_http_url(&feed_url).is_err() {
            continue;
        }
        out.push(LocalSub {
            feed_url,
            title: field(&title),
            author: field(&author),
            image_url: opt_url(image.as_deref()),
            homepage_url: opt_url(homepage.as_deref()),
            language: language.map(|l| field(l.trim())).filter(|l| !l.is_empty()),
            explicit,
            auto_download,
            pinned,
        });
    }
    Ok(out)
}

fn local_states(conn: &Connection, p: ProfileId) -> Result<Vec<LocalState>> {
    let mut st = conn.prepare(
        "SELECT f.feed_url, e.guid_key, e.enclosure_url, s.position_ms, s.completed,
                s.last_played_at, s.played_at, s.selected_enclosure_url
         FROM podcast_episode_state s
         JOIN podcast_episodes e ON e.id = s.episode_id
         JOIN podcast_feeds f ON f.id = e.feed_id
         WHERE s.profile_id = ?1 ORDER BY f.feed_url, e.guid_key",
    )?;
    let rows = st.query_map([p.0], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, i64>(3)?,
            r.get::<_, i64>(4)? != 0,
            r.get::<_, Option<i64>>(5)?,
            r.get::<_, Option<i64>>(6)?,
            r.get::<_, Option<String>>(7)?,
        ))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (
            feed_url,
            episode_key,
            enclosure_url,
            position_ms,
            completed,
            last_played_at,
            played_at,
            selected,
        ) = row?;
        if validate_http_url(&feed_url).is_err()
            || episode_key.trim().is_empty()
            || episode_key.len() > MAX_PODCAST_TEXT_BYTES
            || validate_http_url(&enclosure_url).is_err()
        {
            continue;
        }
        out.push(LocalState {
            feed_url,
            episode_key,
            enclosure_url: url(&enclosure_url).unwrap_or(enclosure_url),
            position_ms: position_ms.max(0),
            completed,
            last_played_at: last_played_at.map(|v| v.max(0)),
            played_at: played_at.map(|v| v.max(0)),
            selected_enclosure_url: opt_url(selected.as_deref()),
        });
    }
    Ok(out)
}

fn same_meta(a: &PodcastSubRecord, b: &LocalSub) -> bool {
    a.title == b.title
        && a.author == b.author
        && a.image_url == b.image_url
        && a.homepage_url == b.homepage_url
        && a.language == b.language
        && a.explicit == b.explicit
}

fn same_state(a: &PodcastStateRecord, b: &LocalState) -> bool {
    a.enclosure_url == b.enclosure_url
        && a.position_ms == b.position_ms
        && a.completed == b.completed
        && a.last_played_at == b.last_played_at
        && a.played_at == b.played_at
        && a.selected_enclosure_url == b.selected_enclosure_url
}

/// Captures local subscriptions and episode state into the sync tables.
/// Tombstones are written when a local subscription disappeared; episode
/// state rows are never tombstoned (the episode may just not be fetched on
/// the other device yet).
pub(super) fn capture(ctx: &mut Ctx<'_>, report: &mut CaptureReport) -> Result<()> {
    let subs = local_subs(ctx.conn, ctx.profile)?;
    let existing = rows::all_podcast_subs(ctx.conn, ctx.profile)?;
    let mut by_url: HashMap<String, PodcastSubRecord> = existing
        .into_iter()
        .map(|r| (r.feed_url.clone(), r))
        .collect();
    for local in &subs {
        if let Some(mut rec) = by_url.remove(&local.feed_url) {
            let mut touched = false;
            if !same_meta(&rec, local) {
                rec.title = local.title.clone();
                rec.author = local.author.clone();
                rec.image_url = local.image_url.clone();
                rec.homepage_url = local.homepage_url.clone();
                rec.language = local.language.clone();
                rec.explicit = local.explicit;
                rec.meta_hlc = ctx.stamp();
                touched = true;
            }
            if !rec.subscribed {
                rec.subscribed = true;
                rec.subscribed_hlc = ctx.stamp();
                touched = true;
            }
            if rec.auto_download != local.auto_download {
                rec.auto_download = local.auto_download;
                rec.auto_download_hlc = ctx.stamp();
                touched = true;
            }
            if rec.pinned != local.pinned {
                rec.pinned = local.pinned;
                rec.pinned_hlc = ctx.stamp();
                touched = true;
            }
            if touched {
                let seq = ctx.next_seq();
                rows::put_podcast_sub(ctx.conn, ctx.profile, &rec, seq)?;
                report.stamped += 1;
            }
        } else {
            let hlc = ctx.stamp();
            let rec = PodcastSubRecord {
                feed_url: local.feed_url.clone(),
                title: local.title.clone(),
                author: local.author.clone(),
                image_url: local.image_url.clone(),
                homepage_url: local.homepage_url.clone(),
                language: local.language.clone(),
                explicit: local.explicit,
                meta_hlc: hlc.clone(),
                subscribed: true,
                subscribed_hlc: hlc.clone(),
                auto_download: local.auto_download,
                auto_download_hlc: hlc.clone(),
                pinned: local.pinned,
                pinned_hlc: hlc,
            };
            let seq = ctx.next_seq();
            rows::put_podcast_sub(ctx.conn, ctx.profile, &rec, seq)?;
            report.stamped += 1;
        }
    }
    // Anything still active in the sync table but not locally subscribed was
    // unsubscribed on this device (or deleted with its feed): write the
    // tombstone so the other device unsubscribes too.
    let mut gone: Vec<PodcastSubRecord> = by_url.into_values().filter(|r| r.subscribed).collect();
    gone.sort_by(|a, b| a.feed_url.cmp(&b.feed_url));
    for mut rec in gone {
        rec.subscribed = false;
        rec.subscribed_hlc = ctx.stamp();
        let seq = ctx.next_seq();
        rows::put_podcast_sub(ctx.conn, ctx.profile, &rec, seq)?;
        report.stamped += 1;
    }

    let states = local_states(ctx.conn, ctx.profile)?;
    let existing = rows::all_podcast_states(ctx.conn, ctx.profile)?;
    let by_key: HashMap<(String, String), PodcastStateRecord> = existing
        .into_iter()
        .map(|r| ((r.feed_url.clone(), r.episode_key.clone()), r))
        .collect();
    for local in &states {
        let key = (local.feed_url.clone(), local.episode_key.clone());
        if let Some(rec) = by_key.get(&key)
            && same_state(rec, local)
        {
            continue;
        }
        let rec = PodcastStateRecord {
            feed_url: local.feed_url.clone(),
            episode_key: local.episode_key.clone(),
            enclosure_url: local.enclosure_url.clone(),
            position_ms: local.position_ms,
            completed: local.completed,
            last_played_at: local.last_played_at,
            played_at: local.played_at,
            selected_enclosure_url: local.selected_enclosure_url.clone(),
            hlc: ctx.stamp(),
        };
        let seq = ctx.next_seq();
        rows::put_podcast_state(ctx.conn, ctx.profile, &rec, seq)?;
        report.stamped += 1;
    }
    Ok(())
}

fn hlc_secs(stamp: &str, fallback: i64) -> i64 {
    Hlc::parse(stamp)
        .and_then(|h| i64::try_from(h.wall_ms / 1000).ok())
        .unwrap_or(fallback)
}

fn allowed_selected(
    enclosure_url: &str,
    alternates_json: Option<&str>,
    selected: Option<String>,
) -> Option<String> {
    let selected = selected?;
    if selected == enclosure_url {
        return Some(selected);
    }
    let alternates: Vec<AlternateEnclosure> = alternates_json
        .and_then(|j| serde_json::from_str(j).ok())
        .unwrap_or_default();
    if alternates.iter().any(|a| a.url == selected) {
        Some(selected)
    } else {
        None
    }
}

struct ExistingState {
    position_ms: i64,
    completed: bool,
    last_played_at: Option<i64>,
    played_at: Option<i64>,
    selected_enclosure_url: Option<String>,
}

/// Materialises synced podcast subscriptions and episode state into the
/// local tables for `ctx.profile`. Returns whether anything local changed.
/// Never deletes feed/episode rows or files: an unsubscribe only removes the
/// local subscription row.
pub(super) fn materialize(ctx: &Ctx<'_>) -> Result<bool> {
    let now = ctx.now_ms.div_euclid(1000);
    let mut changed = false;
    for rec in rows::all_podcast_subs(ctx.conn, ctx.profile)? {
        let existing_feed: Option<i64> = ctx
            .conn
            .query_row(
                "SELECT id FROM podcast_feeds WHERE feed_url = ?1",
                [&rec.feed_url],
                |r| r.get(0),
            )
            .optional()?;
        let feed_id = match existing_feed {
            Some(id) => id,
            None if rec.subscribed => {
                if validate_http_url(&rec.feed_url).is_err() {
                    continue;
                }
                let title = if rec.title.trim().is_empty() {
                    "Podcast".to_owned()
                } else {
                    rec.title.clone()
                };
                ctx.conn.execute(
                    "INSERT INTO podcast_feeds(
                         feed_url, canonical_url, title, author, description, homepage_url,
                         language, explicit, image_url, podcast_guid, itunes_id, categories_json,
                         last_checked_at, last_success_at, etag, last_modified, next_refresh_at,
                         error_count, last_error, created_at, updated_at)
                     VALUES (?1, ?1, ?2, ?3, '', ?4, ?5, ?6, ?7, NULL, NULL, '[]',
                             NULL, NULL, NULL, NULL, 0, 0, NULL, ?8, ?8)",
                    params![
                        rec.feed_url,
                        title,
                        rec.author,
                        rec.homepage_url,
                        rec.language,
                        rec.explicit,
                        rec.image_url,
                        now
                    ],
                )?;
                changed = true;
                ctx.conn.last_insert_rowid()
            }
            None => continue,
        };
        if rec.subscribed {
            let current: Option<(bool, bool)> = ctx
                .conn
                .query_row(
                    "SELECT auto_download, pinned FROM podcast_subscriptions
                     WHERE profile_id = ?1 AND feed_id = ?2",
                    params![ctx.profile.0, feed_id],
                    |r| Ok((r.get::<_, i64>(0)? != 0, r.get::<_, i64>(1)? != 0)),
                )
                .optional()?;
            match current {
                Some((auto, pinned)) => {
                    if auto != rec.auto_download || pinned != rec.pinned {
                        ctx.conn.execute(
                            "UPDATE podcast_subscriptions SET auto_download = ?1, pinned = ?2
                             WHERE profile_id = ?3 AND feed_id = ?4",
                            params![rec.auto_download, rec.pinned, ctx.profile.0, feed_id],
                        )?;
                        changed = true;
                    }
                }
                None => {
                    let subscribed_at = hlc_secs(&rec.subscribed_hlc, now);
                    ctx.conn.execute(
                        "INSERT INTO podcast_subscriptions(
                             profile_id, feed_id, subscribed_at, auto_download, pinned)
                         VALUES (?1, ?2, ?3, ?4, ?5)",
                        params![
                            ctx.profile.0,
                            feed_id,
                            subscribed_at,
                            rec.auto_download,
                            rec.pinned
                        ],
                    )?;
                    changed = true;
                }
            }
        } else {
            let n = ctx.conn.execute(
                "DELETE FROM podcast_subscriptions WHERE profile_id = ?1 AND feed_id = ?2",
                params![ctx.profile.0, feed_id],
            )?;
            changed |= n > 0;
        }
    }

    for rec in rows::all_podcast_states(ctx.conn, ctx.profile)? {
        let episode: Option<(i64, String, Option<String>, Option<i64>)> = ctx
            .conn
            .query_row(
                "SELECT e.id, e.enclosure_url, e.alternates_json, e.duration_ms
                 FROM podcast_episodes e
                 JOIN podcast_feeds f ON f.id = e.feed_id
                 WHERE f.feed_url = ?1 AND (e.guid_key = ?2 OR e.enclosure_url = ?3)
                 ORDER BY CASE WHEN e.guid_key = ?2 THEN 0 ELSE 1 END, e.id
                 LIMIT 1",
                params![rec.feed_url, rec.episode_key, rec.enclosure_url],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .optional()?;
        let Some((episode_id, enclosure_url, alternates_json, duration_ms)) = episode else {
            continue;
        };
        let position = match duration_ms {
            Some(d) if d > 0 => rec.position_ms.min(d),
            _ => rec.position_ms,
        };
        let selected = allowed_selected(
            &enclosure_url,
            alternates_json.as_deref(),
            rec.selected_enclosure_url.clone(),
        );
        let current: Option<ExistingState> = ctx
            .conn
            .query_row(
                "SELECT position_ms, completed, last_played_at, played_at, selected_enclosure_url
                 FROM podcast_episode_state WHERE profile_id = ?1 AND episode_id = ?2",
                params![ctx.profile.0, episode_id],
                |r| {
                    Ok(ExistingState {
                        position_ms: r.get(0)?,
                        completed: r.get::<_, i64>(1)? != 0,
                        last_played_at: r.get(2)?,
                        played_at: r.get(3)?,
                        selected_enclosure_url: r.get(4)?,
                    })
                },
            )
            .optional()?;
        let same = current.as_ref().is_some_and(|cur| {
            cur.position_ms == position
                && cur.completed == rec.completed
                && cur.last_played_at == rec.last_played_at
                && cur.played_at == rec.played_at
                && cur.selected_enclosure_url == selected
        });
        if same {
            continue;
        }
        ctx.conn.execute(
            "INSERT INTO podcast_episode_state(
                 profile_id, episode_id, position_ms, completed, last_played_at, played_at,
                 selected_enclosure_url)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
             ON CONFLICT(profile_id, episode_id) DO UPDATE SET
                 position_ms = excluded.position_ms,
                 completed = excluded.completed,
                 last_played_at = excluded.last_played_at,
                 played_at = excluded.played_at,
                 selected_enclosure_url = excluded.selected_enclosure_url",
            params![
                ctx.profile.0,
                episode_id,
                position,
                rec.completed,
                rec.last_played_at,
                rec.played_at,
                selected
            ],
        )?;
        changed = true;
    }
    Ok(changed)
}
