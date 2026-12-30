//! Podcast storage (schema v24) and `Library` methods.
//!
//! Global data: feeds, episodes and downloaded files. Per-profile data:
//! subscriptions and episode progress/completed state.

use super::{Library, LibraryError, Page, Result};
use crate::podcast::{AlternateEnclosure, ParsedFeed, TranscriptRef};
use crate::queue::Track;
use rusqlite::{Connection, OptionalExtension, Row, params};
use serde::Serialize;
use std::path::{Path, PathBuf};

const FEED_SELECT: &str = "SELECT f.id, f.feed_url, f.canonical_url, f.title, f.author,
        f.description, f.homepage_url, f.language, f.explicit, f.image_url, f.image_path,
        f.podcast_guid, f.itunes_id, f.categories_json, f.last_checked_at,
        f.last_success_at, f.etag, f.last_modified, f.next_refresh_at,
        f.error_count, f.last_error, f.created_at, f.updated_at,
        CASE WHEN s.feed_id IS NULL THEN 0 ELSE 1 END,
        COALESCE(s.auto_download, 0), COALESCE(s.pinned, 0),
        (SELECT COUNT(*) FROM podcast_episodes e WHERE e.feed_id = f.id),
        (SELECT MAX(e.published_at) FROM podcast_episodes e WHERE e.feed_id = f.id)
 FROM podcast_feeds f
 LEFT JOIN podcast_subscriptions s ON s.feed_id = f.id AND s.profile_id = ?1";

const EPISODE_SELECT: &str = "SELECT e.id, e.feed_id, f.title, f.author, f.image_path,
        e.title, e.description_text, e.description_html, e.published_at, e.duration_ms,
        e.enclosure_url, e.mime_type, e.size_bytes, e.image_url, e.season, e.episode_no,
        e.episode_type, e.chapters_url, e.guid,
        COALESCE(st.position_ms, 0), COALESCE(st.completed, 0), st.last_played_at, st.played_at,
        e.download_state, e.downloaded_path, e.download_error,
        e.transcripts_json, e.alternates_json, st.selected_enclosure_url
 FROM podcast_episodes e
 JOIN podcast_feeds f ON f.id = e.feed_id
 LEFT JOIN podcast_episode_state st ON st.episode_id = e.id AND st.profile_id = ?1";

#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PodcastFeedRow {
    pub id: i64,
    pub feed_url: String,
    pub canonical_url: String,
    pub title: String,
    pub author: String,
    pub description: String,
    pub homepage_url: Option<String>,
    pub language: Option<String>,
    pub explicit: bool,
    pub image_url: Option<String>,
    pub image_path: Option<String>,
    pub podcast_guid: Option<String>,
    pub itunes_id: Option<String>,
    pub categories: Vec<String>,
    pub last_checked_at: Option<i64>,
    pub last_success_at: Option<i64>,
    pub etag: Option<String>,
    pub last_modified: Option<String>,
    pub next_refresh_at: i64,
    pub error_count: i64,
    pub last_error: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
    pub subscribed: bool,
    pub auto_download: bool,
    pub pinned: bool,
    pub episode_count: u32,
    pub latest_episode_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PodcastEpisodeRow {
    pub id: i64,
    pub feed_id: i64,
    pub feed_title: String,
    pub feed_author: String,
    pub feed_image_path: Option<String>,
    pub title: String,
    pub description_text: String,
    pub description_html: Option<String>,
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
    pub guid: Option<String>,
    pub position_ms: i64,
    pub completed: bool,
    pub last_played_at: Option<i64>,
    pub played_at: Option<i64>,
    pub download_state: String,
    pub downloaded_path: Option<String>,
    pub download_error: Option<String>,
    pub transcripts: Vec<TranscriptRef>,
    pub alternates: Vec<AlternateEnclosure>,
    pub selected_enclosure_url: Option<String>,
}

#[derive(Debug, Clone, Copy, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PodcastEpisodeState {
    pub episode_id: i64,
    pub position_ms: i64,
    pub completed: bool,
    pub last_played_at: Option<i64>,
    pub played_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PodcastPlayback {
    pub episode_id: i64,
    pub feed_id: i64,
    pub title: String,
    pub show_title: String,
    pub path: String,
    pub enclosure_url: String,
    pub downloaded_path: Option<String>,
    pub duration_ms: Option<u64>,
    pub image_path: Option<String>,
    pub start_position_ms: i64,
    pub completed: bool,
    pub selected_enclosure_url: Option<String>,
}

impl PodcastPlayback {
    /// Queue entry for this episode; remote podium URLs stay across restarts.
    pub fn track(&self) -> Track {
        Track {
            path: PathBuf::from(&self.path),
            title: Some(self.title.clone()),
            artist: Some(self.show_title.clone()),
            keep_on_restore: true,
        }
    }
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PodcastDownloadInfo {
    pub episode_id: i64,
    pub feed_id: i64,
    pub feed_title: String,
    pub title: String,
    pub enclosure_url: String,
    pub mime_type: Option<String>,
    pub downloaded_path: Option<String>,
    pub download_state: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PodcastUpsertOutcome {
    pub feed_id: i64,
    pub feed_created: bool,
    pub added_episodes: u32,
    pub updated_episodes: u32,
}

fn now_secs() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

fn row_to_feed(r: &Row<'_>) -> rusqlite::Result<PodcastFeedRow> {
    let categories_json: String = r.get(13)?;
    let categories: Vec<String> = serde_json::from_str(&categories_json).unwrap_or_default();
    Ok(PodcastFeedRow {
        id: r.get(0)?,
        feed_url: r.get(1)?,
        canonical_url: r.get(2)?,
        title: r.get(3)?,
        author: r.get(4)?,
        description: r.get(5)?,
        homepage_url: r.get(6)?,
        language: r.get(7)?,
        explicit: r.get::<_, i64>(8)? != 0,
        image_url: r.get(9)?,
        image_path: r.get(10)?,
        podcast_guid: r.get(11)?,
        itunes_id: r.get(12)?,
        categories,
        last_checked_at: r.get(14)?,
        last_success_at: r.get(15)?,
        etag: r.get(16)?,
        last_modified: r.get(17)?,
        next_refresh_at: r.get(18)?,
        error_count: r.get(19)?,
        last_error: r.get(20)?,
        created_at: r.get(21)?,
        updated_at: r.get(22)?,
        subscribed: r.get::<_, i64>(23)? != 0,
        auto_download: r.get::<_, i64>(24)? != 0,
        pinned: r.get::<_, i64>(25)? != 0,
        episode_count: r.get::<_, i64>(26)? as u32,
        latest_episode_at: r.get(27)?,
    })
}

fn row_to_episode(r: &Row<'_>) -> rusqlite::Result<PodcastEpisodeRow> {
    Ok(PodcastEpisodeRow {
        id: r.get(0)?,
        feed_id: r.get(1)?,
        feed_title: r.get(2)?,
        feed_author: r.get(3)?,
        feed_image_path: r.get(4)?,
        title: r.get(5)?,
        description_text: r.get(6)?,
        description_html: r.get(7)?,
        published_at: r.get(8)?,
        duration_ms: r
            .get::<_, Option<i64>>(9)?
            .and_then(|v| u64::try_from(v).ok()),
        enclosure_url: r.get(10)?,
        mime_type: r.get(11)?,
        size_bytes: r
            .get::<_, Option<i64>>(12)?
            .and_then(|v| u64::try_from(v).ok()),
        image_url: r.get(13)?,
        season: r.get(14)?,
        episode_no: r.get(15)?,
        episode_type: r.get(16)?,
        chapters_url: r.get(17)?,
        guid: r.get(18)?,
        position_ms: r.get(19)?,
        completed: r.get::<_, i64>(20)? != 0,
        last_played_at: r.get(21)?,
        played_at: r.get(22)?,
        download_state: r.get(23)?,
        downloaded_path: r.get(24)?,
        download_error: r.get(25)?,
        transcripts: r
            .get::<_, Option<String>>(26)?
            .and_then(|j| serde_json::from_str(&j).ok())
            .unwrap_or_default(),
        alternates: r
            .get::<_, Option<String>>(27)?
            .and_then(|j| serde_json::from_str(&j).ok())
            .unwrap_or_default(),
        selected_enclosure_url: r.get(28)?,
    })
}

fn filter_sql(filter: &str) -> &'static str {
    match filter {
        "unplayed" => " AND COALESCE(st.completed, 0) = 0",
        "inProgress" | "in_progress" | "inprogress" => {
            " AND COALESCE(st.completed, 0) = 0 AND COALESCE(st.position_ms, 0) > 0"
        }
        "downloaded" => " AND e.download_state = 'downloaded'",
        "played" | "completed" => " AND COALESCE(st.completed, 0) = 1",
        _ => "",
    }
}

/// Everything needed to insert or update one feed and its episodes.
pub struct PodcastFeedInput<'a> {
    pub feed_url: &'a str,
    pub canonical_url: &'a str,
    pub parsed: &'a ParsedFeed,
    pub etag: Option<&'a str>,
    pub last_modified: Option<&'a str>,
    pub itunes_id: Option<&'a str>,
    pub next_refresh_at: i64,
    pub subscribe: bool,
}

impl Library {
    /// Inserts or updates a feed and its episodes, never touching user state
    /// or download columns of existing episodes. Returns added/updated counts.
    pub fn podcast_upsert_feed(&self, input: PodcastFeedInput<'_>) -> Result<PodcastUpsertOutcome> {
        let PodcastFeedInput {
            feed_url,
            canonical_url,
            parsed,
            etag,
            last_modified,
            itunes_id,
            next_refresh_at,
            subscribe,
        } = input;
        let profile = self.active_profile();
        let now = now_secs();
        let categories_json =
            serde_json::to_string(&parsed.categories).unwrap_or_else(|_| "[]".into());
        let mut conn = self.conn();
        let tx = conn.transaction()?;
        let existing_id: Option<i64> = tx
            .query_row(
                "SELECT id FROM podcast_feeds WHERE feed_url = ?1",
                [feed_url],
                |r| r.get(0),
            )
            .optional()?;
        let feed_created = existing_id.is_none();
        let feed_id = if let Some(id) = existing_id {
            tx.execute(
                "UPDATE podcast_feeds SET
                    canonical_url = ?1, title = ?2, author = ?3, description = ?4,
                    homepage_url = ?5, language = ?6, explicit = ?7,
                    image_path = CASE WHEN image_url IS ?8 THEN image_path ELSE NULL END,
                    image_url = ?8, podcast_guid = COALESCE(?9, podcast_guid),
                    itunes_id = COALESCE(?10, itunes_id), categories_json = ?11,
                    last_checked_at = ?12, last_success_at = ?12, etag = ?13,
                    last_modified = ?14, next_refresh_at = ?15, error_count = 0,
                    last_error = NULL, updated_at = ?12
                 WHERE id = ?16",
                params![
                    canonical_url,
                    parsed.title,
                    parsed.author,
                    parsed.description,
                    parsed.homepage_url,
                    parsed.language,
                    i64::from(parsed.explicit),
                    parsed.image_url,
                    parsed.podcast_guid,
                    itunes_id,
                    categories_json,
                    now,
                    etag,
                    last_modified,
                    next_refresh_at,
                    id
                ],
            )?;
            id
        } else {
            tx.execute(
                "INSERT INTO podcast_feeds(
                    feed_url, canonical_url, title, author, description, homepage_url,
                    language, explicit, image_url, podcast_guid, itunes_id,
                    categories_json, last_checked_at, last_success_at, etag,
                    last_modified, next_refresh_at, error_count, last_error,
                    created_at, updated_at
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?13, ?14, ?15, ?16, 0, NULL, ?13, ?13)",
                params![
                    feed_url,
                    canonical_url,
                    parsed.title,
                    parsed.author,
                    parsed.description,
                    parsed.homepage_url,
                    parsed.language,
                    i64::from(parsed.explicit),
                    parsed.image_url,
                    parsed.podcast_guid,
                    itunes_id,
                    categories_json,
                    now,
                    etag,
                    last_modified,
                    next_refresh_at,
                ],
            )?;
            tx.last_insert_rowid()
        };

        if subscribe {
            tx.execute(
                "INSERT OR IGNORE INTO podcast_subscriptions(profile_id, feed_id, subscribed_at)
                 VALUES (?1, ?2, ?3)",
                params![profile.0, feed_id, now],
            )?;
        }

        let mut added = 0u32;
        let mut updated = 0u32;
        {
            let mut find_by_key = tx.prepare_cached(
                "SELECT id FROM podcast_episodes WHERE feed_id = ?1 AND guid_key = ?2",
            )?;
            let mut find_by_url = tx.prepare_cached(
                "SELECT id FROM podcast_episodes WHERE feed_id = ?1 AND enclosure_url = ?2 LIMIT 1",
            )?;
            let mut update_ep = tx.prepare_cached(
                "UPDATE podcast_episodes SET
                    guid_key = ?1, guid = ?2, title = ?3, description_html = ?4,
                    description_text = ?5, published_at = COALESCE(?6, published_at),
                    duration_ms = COALESCE(?7, duration_ms), enclosure_url = ?8,
                    mime_type = ?9, size_bytes = ?10, image_url = ?11, season = ?12,
                    episode_no = ?13, episode_type = ?14, chapters_url = ?15,
                    transcripts_json = ?16, alternates_json = ?17, updated_at = ?18
                 WHERE id = ?19",
            )?;
            let mut insert_ep = tx.prepare_cached(
                "INSERT INTO podcast_episodes(
                    feed_id, guid_key, guid, title, description_html, description_text,
                    published_at, duration_ms, enclosure_url, mime_type, size_bytes,
                    image_url, season, episode_no, episode_type, chapters_url,
                    transcripts_json, alternates_json,
                    download_state, first_seen_at, updated_at
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, 'none', ?19, ?19)",
            )?;
            for ep in &parsed.episodes {
                let transcripts_json =
                    serde_json::to_string(&ep.transcripts).unwrap_or_else(|_| "[]".to_owned());
                let alternates_json =
                    serde_json::to_string(&ep.alternates).unwrap_or_else(|_| "[]".to_owned());
                let existing = find_by_key
                    .query_row(params![feed_id, ep.guid_key], |r| r.get::<_, i64>(0))
                    .optional()?
                    .or_else(|| {
                        find_by_url
                            .query_row(params![feed_id, ep.enclosure_url], |r| r.get::<_, i64>(0))
                            .optional()
                            .ok()
                            .flatten()
                    });
                if let Some(id) = existing {
                    update_ep.execute(params![
                        ep.guid_key,
                        ep.guid,
                        ep.title,
                        ep.description_html,
                        ep.description_text,
                        ep.published_at,
                        ep.duration_ms.map(|v| v as i64),
                        ep.enclosure_url,
                        ep.mime_type,
                        ep.size_bytes.map(|v| v as i64),
                        ep.image_url,
                        ep.season,
                        ep.episode_no,
                        ep.episode_type,
                        ep.chapters_url,
                        transcripts_json,
                        alternates_json,
                        now,
                        id
                    ])?;
                    updated += 1;
                } else {
                    insert_ep.execute(params![
                        feed_id,
                        ep.guid_key,
                        ep.guid,
                        ep.title,
                        ep.description_html,
                        ep.description_text,
                        ep.published_at,
                        ep.duration_ms.map(|v| v as i64),
                        ep.enclosure_url,
                        ep.mime_type,
                        ep.size_bytes.map(|v| v as i64),
                        ep.image_url,
                        ep.season,
                        ep.episode_no,
                        ep.episode_type,
                        ep.chapters_url,
                        transcripts_json,
                        alternates_json,
                        now
                    ])?;
                    added += 1;
                }
            }
        }
        tx.commit()?;
        drop(conn);
        if feed_created || added > 0 {
            self.bump();
        }
        Ok(PodcastUpsertOutcome {
            feed_id,
            feed_created,
            added_episodes: added,
            updated_episodes: updated,
        })
    }

    pub fn podcast_feed(&self, feed_id: i64) -> Result<Option<PodcastFeedRow>> {
        let conn = self.conn();
        let sql = format!("{FEED_SELECT} WHERE f.id = ?2");
        conn.query_row(&sql, params![self.active_profile().0, feed_id], row_to_feed)
            .optional()
            .map_err(LibraryError::from)
    }

    pub fn podcast_feed_by_url(&self, feed_url: &str) -> Result<Option<PodcastFeedRow>> {
        let conn = self.conn();
        let sql = format!("{FEED_SELECT} WHERE f.feed_url = ?2");
        conn.query_row(
            &sql,
            params![self.active_profile().0, feed_url],
            row_to_feed,
        )
        .optional()
        .map_err(LibraryError::from)
    }

    pub fn podcast_subscriptions(&self) -> Result<Vec<PodcastFeedRow>> {
        let conn = self.conn();
        let sql =
            format!("{FEED_SELECT} WHERE s.feed_id IS NOT NULL ORDER BY f.title COLLATE NOCASE");
        let mut st = conn.prepare(&sql)?;
        let mut rows = st
            .query_map([self.active_profile().0], row_to_feed)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        rows.sort_by(|a, b| {
            (
                a.latest_episode_at.is_none(),
                std::cmp::Reverse(a.latest_episode_at.unwrap_or(0)),
                a.title.to_lowercase(),
            )
                .cmp(&(
                    b.latest_episode_at.is_none(),
                    std::cmp::Reverse(b.latest_episode_at.unwrap_or(0)),
                    b.title.to_lowercase(),
                ))
        });
        Ok(rows)
    }

    pub fn podcast_add_subscription(&self, feed_id: i64) -> Result<bool> {
        let profile = self.active_profile();
        let conn = self.conn();
        let exists: bool = conn.query_row(
            "SELECT COUNT(*) > 0 FROM podcast_feeds WHERE id = ?1",
            [feed_id],
            |r| r.get(0),
        )?;
        if !exists {
            return Err(LibraryError::NotFound(format!("podcast feed {feed_id}")));
        }
        let added = conn.execute(
            "INSERT OR IGNORE INTO podcast_subscriptions(profile_id, feed_id, subscribed_at)
             VALUES (?1, ?2, ?3)",
            params![profile.0, feed_id, now_secs()],
        )?;
        drop(conn);
        if added > 0 {
            self.bump();
        }
        Ok(added > 0)
    }

    /// Unsubscribes the active profile. When no profile follows the show any
    /// more, the feed row, episodes and local files are removed.
    pub fn podcast_remove_subscription(&self, feed_id: i64) -> Result<bool> {
        let profile = self.active_profile();
        let mut removed_files: Vec<PathBuf> = Vec::new();
        let feed_removed;
        {
            let conn = self.conn();
            let tx = conn.unchecked_transaction()?;
            tx.execute(
                "DELETE FROM podcast_subscriptions WHERE profile_id = ?1 AND feed_id = ?2",
                params![profile.0, feed_id],
            )?;
            let remaining: i64 = tx.query_row(
                "SELECT COUNT(*) FROM podcast_subscriptions WHERE feed_id = ?1",
                [feed_id],
                |r| r.get(0),
            )?;
            feed_removed = remaining == 0;
            if feed_removed {
                let mut st = tx.prepare(
                    "SELECT downloaded_path FROM podcast_episodes
                     WHERE feed_id = ?1 AND downloaded_path IS NOT NULL",
                )?;
                removed_files = st
                    .query_map([feed_id], |r| r.get::<_, String>(0))?
                    .filter_map(|r| r.ok())
                    .map(PathBuf::from)
                    .filter(|p| p.starts_with(&self.podcasts_dir))
                    .collect();
                if let Some(image) = tx
                    .query_row(
                        "SELECT image_path FROM podcast_feeds WHERE id = ?1",
                        [feed_id],
                        |r| r.get::<_, Option<String>>(0),
                    )
                    .optional()?
                    .flatten()
                {
                    let path = PathBuf::from(image);
                    if path.starts_with(self.podcast_artwork_dir()) {
                        removed_files.push(path);
                    }
                }
                tx.execute("DELETE FROM podcast_feeds WHERE id = ?1", [feed_id])?;
            }
            tx.commit()?;
        }
        for file in removed_files {
            if let Err(e) = std::fs::remove_file(&file) {
                log::debug!("could not remove podcast file {}: {e}", file.display());
            }
        }
        self.bump();
        Ok(feed_removed)
    }

    pub fn podcast_set_auto_download(&self, feed_id: i64, enabled: bool) -> Result<()> {
        let conn = self.conn();
        conn.execute(
            "UPDATE podcast_subscriptions SET auto_download = ?1
             WHERE profile_id = ?2 AND feed_id = ?3",
            params![i64::from(enabled), self.active_profile().0, feed_id],
        )?;
        Ok(())
    }

    pub fn podcast_set_pinned(&self, feed_id: i64, pinned: bool) -> Result<()> {
        let conn = self.conn();
        conn.execute(
            "UPDATE podcast_subscriptions SET pinned = ?1
             WHERE profile_id = ?2 AND feed_id = ?3",
            params![i64::from(pinned), self.active_profile().0, feed_id],
        )?;
        Ok(())
    }

    pub fn podcast_due_feeds(&self, now: i64, limit: u32) -> Result<Vec<PodcastFeedRow>> {
        let conn = self.conn();
        let sql = format!(
            "{FEED_SELECT}
             WHERE f.next_refresh_at <= ?2
               AND EXISTS (SELECT 1 FROM podcast_subscriptions s2 WHERE s2.feed_id = f.id)
             ORDER BY f.next_refresh_at ASC, f.id ASC
             LIMIT ?3"
        );
        let mut st = conn.prepare(&sql)?;
        let rows = st
            .query_map(
                params![self.active_profile().0, now, i64::from(limit)],
                row_to_feed,
            )?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    }

    pub fn podcast_record_not_modified(
        &self,
        feed_id: i64,
        etag: Option<&str>,
        last_modified: Option<&str>,
        next_refresh_at: i64,
    ) -> Result<()> {
        let now = now_secs();
        let conn = self.conn();
        conn.execute(
            "UPDATE podcast_feeds SET
                last_checked_at = ?1, next_refresh_at = ?2, error_count = 0,
                last_error = NULL, etag = COALESCE(?3, etag),
                last_modified = COALESCE(?4, last_modified)
             WHERE id = ?5",
            params![now, next_refresh_at, etag, last_modified, feed_id],
        )?;
        Ok(())
    }

    pub fn podcast_record_refresh_failure(
        &self,
        feed_id: i64,
        error: &str,
        next_refresh_at: i64,
    ) -> Result<()> {
        let now = now_secs();
        let message: String = error.chars().take(500).collect();
        let conn = self.conn();
        conn.execute(
            "UPDATE podcast_feeds SET
                last_checked_at = ?1, next_refresh_at = ?2,
                error_count = error_count + 1, last_error = ?3
             WHERE id = ?4",
            params![now, next_refresh_at, message, feed_id],
        )?;
        Ok(())
    }

    pub fn podcast_set_artwork(
        &self,
        feed_id: i64,
        expected_image_url: &str,
        image_path: &str,
    ) -> Result<bool> {
        let conn = self.conn();
        let changed = conn.execute(
            "UPDATE podcast_feeds SET image_path = ?1
             WHERE id = ?2 AND image_url = ?3",
            params![image_path, feed_id, expected_image_url],
        )?;
        drop(conn);
        if changed > 0 {
            self.bump();
        }
        Ok(changed > 0)
    }

    pub fn podcast_episodes_page(
        &self,
        feed_id: i64,
        offset: u32,
        limit: u32,
        filter: &str,
    ) -> Result<Page<PodcastEpisodeRow>> {
        let profile = self.active_profile();
        let filter = filter_sql(filter);
        let limit = limit.clamp(1, 200) as i64;
        let offset = i64::from(offset);
        let conn = self.conn();
        let total: i64 = conn.query_row(
            &format!(
                "SELECT COUNT(*) FROM podcast_episodes e
                 LEFT JOIN podcast_episode_state st
                   ON st.episode_id = e.id AND st.profile_id = ?1
                 WHERE e.feed_id = ?2{filter}"
            ),
            params![profile.0, feed_id],
            |r| r.get(0),
        )?;
        let sql = format!(
            "{EPISODE_SELECT} WHERE e.feed_id = ?2{filter}
             ORDER BY (e.published_at IS NULL), e.published_at DESC, e.id DESC
             LIMIT ?3 OFFSET ?4"
        );
        let mut st = conn.prepare(&sql)?;
        let items = st
            .query_map(params![profile.0, feed_id, limit, offset], row_to_episode)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(Page {
            total: u64::try_from(total).unwrap_or(0),
            items,
        })
    }

    /// Latest episodes across the active profile's subscriptions.
    pub fn podcast_latest_episodes(
        &self,
        offset: u32,
        limit: u32,
        filter: &str,
    ) -> Result<Page<PodcastEpisodeRow>> {
        let profile = self.active_profile();
        let filter = filter_sql(filter);
        let limit = limit.clamp(1, 200) as i64;
        let offset = i64::from(offset);
        let conn = self.conn();
        let total: i64 = conn.query_row(
            &format!(
                "SELECT COUNT(*) FROM podcast_episodes e
                 JOIN podcast_subscriptions sub
                   ON sub.feed_id = e.feed_id AND sub.profile_id = ?1
                 LEFT JOIN podcast_episode_state st
                   ON st.episode_id = e.id AND st.profile_id = ?1
                 WHERE 1=1{filter}"
            ),
            params![profile.0],
            |r| r.get(0),
        )?;
        let sql = format!(
            "{EPISODE_SELECT}
             JOIN podcast_subscriptions sub
               ON sub.feed_id = e.feed_id AND sub.profile_id = ?1
             WHERE 1=1{filter}
             ORDER BY (e.published_at IS NULL), e.published_at DESC, e.id DESC
             LIMIT ?2 OFFSET ?3"
        );
        let mut st = conn.prepare(&sql)?;
        let items = st
            .query_map(params![profile.0, limit, offset], row_to_episode)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(Page {
            total: u64::try_from(total).unwrap_or(0),
            items,
        })
    }

    /// Searches episode titles and show notes (Turkish-aware `neofold`),
    /// scoped to one feed or to all subscribed shows of the active profile.
    pub fn podcast_search_episodes(
        &self,
        feed_id: Option<i64>,
        query: &str,
        filter: &str,
        offset: u32,
        limit: u32,
    ) -> Result<Page<PodcastEpisodeRow>> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return match feed_id {
                Some(id) => self.podcast_episodes_page(id, offset, limit, filter),
                None => self.podcast_latest_episodes(offset, limit, filter),
            };
        }
        let profile = self.active_profile();
        let filter = filter_sql(filter);
        let limit = limit.clamp(1, 200) as i64;
        let offset = i64::from(offset);
        let conn = self.conn();
        if let Some(feed_id) = feed_id {
            let total: i64 = conn.query_row(
                &format!(
                    "SELECT COUNT(*) FROM podcast_episodes e
                     LEFT JOIN podcast_episode_state st
                       ON st.episode_id = e.id AND st.profile_id = ?1
                     WHERE e.feed_id = ?2
                       AND (neofold(e.title) LIKE '%' || neofold(?3) || '%'
                            OR neofold(e.description_text) LIKE '%' || neofold(?3) || '%'){filter}"
                ),
                params![profile.0, feed_id, trimmed],
                |r| r.get(0),
            )?;
            let sql = format!(
                "{EPISODE_SELECT}
                 WHERE e.feed_id = ?2
                   AND (neofold(e.title) LIKE '%' || neofold(?3) || '%'
                        OR neofold(e.description_text) LIKE '%' || neofold(?3) || '%'){filter}
                 ORDER BY (e.published_at IS NULL), e.published_at DESC, e.id DESC
                 LIMIT ?4 OFFSET ?5"
            );
            let mut st = conn.prepare(&sql)?;
            let items = st
                .query_map(
                    params![profile.0, feed_id, trimmed, limit, offset],
                    row_to_episode,
                )?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(Page {
                total: u64::try_from(total).unwrap_or(0),
                items,
            })
        } else {
            let total: i64 = conn.query_row(
                &format!(
                    "SELECT COUNT(*) FROM podcast_episodes e
                     JOIN podcast_subscriptions sub
                       ON sub.feed_id = e.feed_id AND sub.profile_id = ?1
                     LEFT JOIN podcast_episode_state st
                       ON st.episode_id = e.id AND st.profile_id = ?1
                     WHERE (neofold(e.title) LIKE '%' || neofold(?2) || '%'
                            OR neofold(e.description_text) LIKE '%' || neofold(?2) || '%'){filter}"
                ),
                params![profile.0, trimmed],
                |r| r.get(0),
            )?;
            let sql = format!(
                "{EPISODE_SELECT}
                 JOIN podcast_subscriptions sub
                   ON sub.feed_id = e.feed_id AND sub.profile_id = ?1
                 WHERE (neofold(e.title) LIKE '%' || neofold(?2) || '%'
                        OR neofold(e.description_text) LIKE '%' || neofold(?2) || '%'){filter}
                 ORDER BY (e.published_at IS NULL), e.published_at DESC, e.id DESC
                 LIMIT ?3 OFFSET ?4"
            );
            let mut st = conn.prepare(&sql)?;
            let items = st
                .query_map(params![profile.0, trimmed, limit, offset], row_to_episode)?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(Page {
                total: u64::try_from(total).unwrap_or(0),
                items,
            })
        }
    }

    /// Episodes that have a download state (downloading, downloaded or error).
    pub fn podcast_downloads(&self) -> Result<Vec<PodcastEpisodeRow>> {
        let conn = self.conn();
        let sql = format!(
            "{EPISODE_SELECT}
             WHERE (e.download_state NOT IN ('none', 'removed') OR e.downloaded_path IS NOT NULL)
             ORDER BY (e.downloaded_at IS NULL), e.downloaded_at DESC, e.id DESC"
        );
        let mut st = conn.prepare(&sql)?;
        let rows = st
            .query_map([self.active_profile().0], row_to_episode)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    }

    /// Newest unplayed, not-yet-downloaded episodes for auto-download.
    pub fn podcast_auto_download_candidates(&self, feed_id: i64, limit: u32) -> Result<Vec<i64>> {
        let profile = self.active_profile();
        let conn = self.conn();
        let mut st = conn.prepare(
            "SELECT e.id FROM podcast_episodes e
             LEFT JOIN podcast_episode_state st
               ON st.episode_id = e.id AND st.profile_id = ?1
             WHERE e.feed_id = ?2 AND e.download_state = 'none'
               AND COALESCE(st.completed, 0) = 0
             ORDER BY (e.published_at IS NULL), e.published_at DESC, e.id DESC
             LIMIT ?3",
        )?;
        let ids = st
            .query_map(
                params![profile.0, feed_id, i64::from(limit.clamp(1, 10))],
                |r| r.get::<_, i64>(0),
            )?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(ids)
    }

    pub fn podcast_episode(&self, episode_id: i64) -> Result<Option<PodcastEpisodeRow>> {
        let conn = self.conn();
        let sql = format!("{EPISODE_SELECT} WHERE e.id = ?2");
        conn.query_row(
            &sql,
            params![self.active_profile().0, episode_id],
            row_to_episode,
        )
        .optional()
        .map_err(LibraryError::from)
    }

    fn playback_from_episode(
        &self,
        conn: &Connection,
        episode_id: i64,
    ) -> Result<Option<PodcastPlayback>> {
        let profile = self.active_profile();
        let sql = format!("{EPISODE_SELECT} WHERE e.id = ?2");
        let row = conn
            .query_row(&sql, params![profile.0, episode_id], row_to_episode)
            .optional()?;
        Ok(row.map(|ep| {
            let downloaded = ep
                .downloaded_path
                .as_deref()
                .filter(|p| Path::new(p).is_file())
                .map(str::to_owned);
            let selected = ep
                .selected_enclosure_url
                .as_deref()
                .filter(|u| !u.is_empty())
                .filter(|u| *u == ep.enclosure_url || ep.alternates.iter().any(|a| a.url == **u))
                .map(str::to_owned);
            // A downloaded file always wins: it is the offline copy of the
            // episode and must play even when a remote alternate was selected.
            let path = downloaded
                .clone()
                .or_else(|| selected.clone())
                .unwrap_or_else(|| ep.enclosure_url.clone());
            let start_position_ms = if ep.completed {
                0
            } else {
                match ep.duration_ms {
                    Some(d) if d > 0 => ep.position_ms.clamp(0, d as i64),
                    _ => ep.position_ms.max(0),
                }
            };
            PodcastPlayback {
                episode_id: ep.id,
                feed_id: ep.feed_id,
                title: ep.title,
                show_title: ep.feed_title,
                path,
                enclosure_url: ep.enclosure_url,
                downloaded_path: downloaded,
                duration_ms: ep.duration_ms,
                image_path: ep.feed_image_path,
                start_position_ms,
                completed: ep.completed,
                selected_enclosure_url: selected,
            }
        }))
    }

    pub fn podcast_playback(&self, episode_id: i64) -> Result<Option<PodcastPlayback>> {
        let conn = self.conn();
        self.playback_from_episode(&conn, episode_id)
    }

    /// Finds an episode by its enclosure URL or downloaded file path.
    pub fn podcast_playback_by_path(&self, path: &str) -> Result<Option<PodcastPlayback>> {
        let conn = self.conn();
        let id: Option<i64> = conn
            .query_row(
                "SELECT e.id FROM podcast_episodes e
                 LEFT JOIN podcast_episode_state s
                   ON s.episode_id = e.id AND s.profile_id = ?1
                 WHERE e.enclosure_url = ?2 OR e.downloaded_path = ?2
                    OR s.selected_enclosure_url = ?2
                 LIMIT 1",
                params![self.active_profile().0, path],
                |r| r.get(0),
            )
            .optional()?;
        match id {
            Some(id) => self.playback_from_episode(&conn, id),
            None => Ok(None),
        }
    }

    /// Gate for the player: saves episode progress for a path if it belongs
    /// to a podcast episode. Returns `true` when the path is a podcast.
    pub fn podcast_save_progress_for_path(
        &self,
        path: &str,
        position_ms: i64,
    ) -> Result<Option<PodcastEpisodeState>> {
        let conn = self.conn();
        let id: Option<i64> = conn
            .query_row(
                "SELECT e.id FROM podcast_episodes e
                 LEFT JOIN podcast_episode_state s
                   ON s.episode_id = e.id AND s.profile_id = ?1
                 WHERE e.enclosure_url = ?2 OR e.downloaded_path = ?2
                    OR s.selected_enclosure_url = ?2
                 LIMIT 1",
                params![self.active_profile().0, path],
                |r| r.get(0),
            )
            .optional()?;
        drop(conn);
        match id {
            Some(id) => self.podcast_save_progress(id, position_ms),
            None => Ok(None),
        }
    }

    pub fn podcast_save_progress(
        &self,
        episode_id: i64,
        position_ms: i64,
    ) -> Result<Option<PodcastEpisodeState>> {
        let profile = self.active_profile();
        let now = now_secs();
        let conn = self.conn();
        let duration_ms: Option<i64> = conn
            .query_row(
                "SELECT duration_ms FROM podcast_episodes WHERE id = ?1",
                [episode_id],
                |r| r.get(0),
            )
            .optional()?
            .ok_or_else(|| LibraryError::NotFound(format!("podcast episode {episode_id}")))?;
        let existing: Option<(i64, i64, Option<i64>)> = conn
            .query_row(
                "SELECT position_ms, completed, played_at FROM podcast_episode_state
                 WHERE profile_id = ?1 AND episode_id = ?2",
                params![profile.0, episode_id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?;
        let mut position = position_ms.max(0);
        let completed = match duration_ms {
            Some(d) if d > 0 => {
                position = position.min(d);
                let threshold = if d > 180_000 {
                    (d * 9 / 10).min(d - 30_000)
                } else {
                    d * 9 / 10
                };
                position >= threshold
            }
            _ => existing.map(|(_, c, _)| c != 0).unwrap_or(false),
        };
        let played_at = existing.and_then(|(_, _, p)| p);
        let played_at = if completed && played_at.is_none() {
            Some(now)
        } else {
            played_at
        };
        conn.execute(
            "INSERT INTO podcast_episode_state(
                 profile_id, episode_id, position_ms, completed, last_played_at, played_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(profile_id, episode_id) DO UPDATE SET
                 position_ms = excluded.position_ms,
                 completed = excluded.completed,
                 last_played_at = excluded.last_played_at,
                 played_at = excluded.played_at",
            params![
                profile.0,
                episode_id,
                position,
                i64::from(completed),
                now,
                played_at
            ],
        )?;
        Ok(Some(PodcastEpisodeState {
            episode_id,
            position_ms: position,
            completed,
            last_played_at: Some(now),
            played_at,
        }))
    }

    pub fn podcast_mark_completed(&self, episode_id: i64, completed: bool) -> Result<()> {
        let profile = self.active_profile();
        let now = now_secs();
        let conn = self.conn();
        let exists: bool = conn.query_row(
            "SELECT COUNT(*) > 0 FROM podcast_episodes WHERE id = ?1",
            [episode_id],
            |r| r.get(0),
        )?;
        if !exists {
            return Err(LibraryError::NotFound(format!(
                "podcast episode {episode_id}"
            )));
        }
        conn.execute(
            "INSERT INTO podcast_episode_state(
                 profile_id, episode_id, position_ms, completed, last_played_at, played_at)
             VALUES (?1, ?2, 0, ?3, ?4, ?5)
             ON CONFLICT(profile_id, episode_id) DO UPDATE SET
                 position_ms = 0,
                 completed = excluded.completed,
                 last_played_at = excluded.last_played_at,
                 played_at = excluded.played_at",
            params![
                profile.0,
                episode_id,
                i64::from(completed),
                now,
                if completed { Some(now) } else { None }
            ],
        )?;
        drop(conn);
        self.bump();
        Ok(())
    }

    /// Called from the player's listen-event hook. Podcast listens never go
    /// into the music `listen_events` table; they update episode state and
    /// return `true` so the caller skips the music stats insert.
    pub fn podcast_record_listen(&self, path: &str, completed: bool) -> Result<bool> {
        let profile = self.active_profile();
        let conn = self.conn();
        let id: Option<i64> = conn
            .query_row(
                "SELECT e.id FROM podcast_episodes e
                 LEFT JOIN podcast_episode_state s
                   ON s.episode_id = e.id AND s.profile_id = ?1
                 WHERE e.enclosure_url = ?2 OR e.downloaded_path = ?2
                    OR s.selected_enclosure_url = ?2
                 LIMIT 1",
                params![profile.0, path],
                |r| r.get(0),
            )
            .optional()?;
        drop(conn);
        let Some(id) = id else {
            return Ok(false);
        };
        let now = now_secs();
        let conn = self.conn();
        conn.execute(
            "INSERT INTO podcast_episode_state(
                 profile_id, episode_id, position_ms, completed, last_played_at, played_at)
             VALUES (?1, ?2, 0, ?3, ?4, ?5)
             ON CONFLICT(profile_id, episode_id) DO UPDATE SET
                 position_ms = CASE WHEN ?3 = 1 THEN 0 ELSE podcast_episode_state.position_ms END,
                 completed = CASE WHEN ?3 = 1 THEN 1 ELSE podcast_episode_state.completed END,
                 last_played_at = excluded.last_played_at,
                 played_at = CASE WHEN ?3 = 1 THEN COALESCE(podcast_episode_state.played_at, excluded.played_at)
                                  ELSE podcast_episode_state.played_at END",
            params![
                profile.0,
                id,
                i64::from(completed),
                now,
                if completed { Some(now) } else { None }
            ],
        )?;
        Ok(true)
    }

    pub fn podcast_download_info(&self, episode_id: i64) -> Result<Option<PodcastDownloadInfo>> {
        let profile = self.active_profile();
        let conn = self.conn();
        conn.query_row(
            "SELECT e.id, e.feed_id, f.title, e.title, e.enclosure_url, e.mime_type,
                    e.downloaded_path, e.download_state, e.alternates_json,
                    st.selected_enclosure_url
             FROM podcast_episodes e
             JOIN podcast_feeds f ON f.id = e.feed_id
             LEFT JOIN podcast_episode_state st
               ON st.episode_id = e.id AND st.profile_id = ?2
             WHERE e.id = ?1",
            params![episode_id, profile.0],
            |r| {
                let episode_id: i64 = r.get(0)?;
                let feed_id: i64 = r.get(1)?;
                let feed_title: String = r.get(2)?;
                let title: String = r.get(3)?;
                let enclosure_url: String = r.get(4)?;
                let mime_type: Option<String> = r.get(5)?;
                let downloaded_path: Option<String> = r.get(6)?;
                let download_state: String = r.get(7)?;
                let alternates_json: Option<String> = r.get(8)?;
                let selected: Option<String> = r.get(9)?;
                // Downloads use the same active stream the user selected for
                // playback (the main enclosure or one of its alternates).
                let alternates: Vec<AlternateEnclosure> = alternates_json
                    .as_deref()
                    .and_then(|j| serde_json::from_str(j).ok())
                    .unwrap_or_default();
                let selected_alt = selected
                    .as_deref()
                    .filter(|u| *u == enclosure_url)
                    .map(|u| (u.to_owned(), mime_type.clone()))
                    .or_else(|| {
                        selected.as_deref().and_then(|u| {
                            alternates.iter().find(|a| a.url == u).map(|a| {
                                (
                                    a.url.clone(),
                                    a.mime_type.clone().or_else(|| mime_type.clone()),
                                )
                            })
                        })
                    });
                let (source_url, source_mime) = selected_alt.unwrap_or((enclosure_url, mime_type));
                Ok(PodcastDownloadInfo {
                    episode_id,
                    feed_id,
                    feed_title,
                    title,
                    enclosure_url: source_url,
                    mime_type: source_mime,
                    downloaded_path,
                    download_state,
                })
            },
        )
        .optional()
        .map_err(LibraryError::from)
    }

    pub fn podcast_download_started(&self, episode_id: i64) -> Result<()> {
        let conn = self.conn();
        let changed = conn.execute(
            "UPDATE podcast_episodes SET
                download_state = 'downloading', download_error = NULL,
                downloaded_path = NULL, downloaded_at = NULL
             WHERE id = ?1",
            [episode_id],
        )?;
        drop(conn);
        if changed > 0 {
            self.bump();
        }
        Ok(())
    }

    pub fn podcast_download_failed(&self, episode_id: i64, error: &str) -> Result<()> {
        let message: String = error.chars().take(500).collect();
        let conn = self.conn();
        let changed = conn.execute(
            "UPDATE podcast_episodes SET download_state = 'error', download_error = ?1
             WHERE id = ?2",
            params![message, episode_id],
        )?;
        drop(conn);
        if changed > 0 {
            self.bump();
        }
        Ok(())
    }

    /// Cancels an in-flight download without leaving an error badge; the
    /// episode is marked `removed` so auto-download does not retry it.
    pub fn podcast_download_cancelled(&self, episode_id: i64) -> Result<()> {
        let conn = self.conn();
        let changed = conn.execute(
            "UPDATE podcast_episodes SET
                download_state = 'removed', download_error = NULL,
                downloaded_path = NULL, downloaded_at = NULL
             WHERE id = ?1",
            [episode_id],
        )?;
        drop(conn);
        if changed > 0 {
            self.bump();
        }
        Ok(())
    }

    pub fn podcast_download_completed(&self, episode_id: i64, path: &str) -> Result<()> {
        let conn = self.conn();
        conn.execute(
            "UPDATE podcast_episodes SET
                download_state = 'downloaded', downloaded_path = ?1,
                downloaded_at = ?2, download_error = NULL
             WHERE id = ?3",
            params![path, now_secs(), episode_id],
        )?;
        self.bump();
        Ok(())
    }

    /// Clears the download record and returns the old file path (if any) so
    /// the caller can remove it.
    pub fn podcast_clear_download(&self, episode_id: i64) -> Result<Option<PathBuf>> {
        let conn = self.conn();
        let old: Option<String> = conn
            .query_row(
                "SELECT downloaded_path FROM podcast_episodes WHERE id = ?1",
                [episode_id],
                |r| r.get(0),
            )
            .optional()?
            .flatten();
        let changed = conn.execute(
            "UPDATE podcast_episodes SET
                download_state = 'removed', downloaded_path = NULL,
                downloaded_at = NULL, download_error = NULL
             WHERE id = ?1",
            [episode_id],
        )?;
        drop(conn);
        if changed > 0 {
            self.bump();
        }
        Ok(old.map(PathBuf::from))
    }

    /// Selects the stream URL used when playing this episode (the main
    /// enclosure or one of its `podcast:alternateEnclosure` sources).
    pub fn podcast_set_selected_enclosure(
        &self,
        episode_id: i64,
        enclosure_url: Option<&str>,
    ) -> Result<()> {
        let profile = self.active_profile();
        let row = self
            .podcast_episode(episode_id)?
            .ok_or_else(|| LibraryError::NotFound(format!("podcast episode {episode_id}")))?;
        if let Some(url) = enclosure_url {
            let allowed = url == row.enclosure_url || row.alternates.iter().any(|a| a.url == url);
            if !allowed {
                return Err(LibraryError::Other(
                    "enclosure URL does not belong to this episode".into(),
                ));
            }
        }
        let conn = self.conn();
        conn.execute(
            "INSERT INTO podcast_episode_state(
                 profile_id, episode_id, selected_enclosure_url, last_played_at)
             VALUES (?1, ?2, ?3, NULL)
             ON CONFLICT(profile_id, episode_id) DO UPDATE SET
                 selected_enclosure_url = excluded.selected_enclosure_url",
            params![profile.0, episode_id, enclosure_url],
        )?;
        drop(conn);
        self.bump();
        Ok(())
    }

    /// Resolves the program artwork for a player path (enclosure URL or
    /// downloaded file) when the cached cover file exists.
    pub fn podcast_cover_for_path(&self, path: &str) -> Result<Option<String>> {
        let conn = self.conn();
        let cover: Option<String> = conn
            .query_row(
                "SELECT f.image_path FROM podcast_episodes e
                 JOIN podcast_feeds f ON f.id = e.feed_id
                 LEFT JOIN podcast_episode_state s
                   ON s.episode_id = e.id AND s.profile_id = ?1
                 WHERE (e.enclosure_url = ?2 OR e.downloaded_path = ?2
                        OR s.selected_enclosure_url = ?2)
                   AND f.image_path IS NOT NULL AND f.image_path != ''
                 LIMIT 1",
                params![self.active_profile().0, path],
                |r| r.get(0),
            )
            .optional()?
            .flatten();
        Ok(cover.filter(|p| Path::new(p).is_file()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::library::Hooks;
    use crate::podcast::parse_feed;
    use rusqlite::Connection;
    use tempfile::TempDir;

    fn lib(dir: &TempDir) -> Library {
        Library::open(
            &dir.path().join("library.sqlite3"),
            &dir.path().join("covers"),
            Hooks::none(),
        )
        .unwrap()
        .with_podcasts_dir(dir.path().join("podcasts"))
    }

    fn parsed(guid: &str, title: &str, enclosure: &str, pub_date: Option<i64>) -> ParsedFeed {
        let date = pub_date.unwrap_or(0);
        let xml = format!(
            r#"<rss><channel><title>Show</title><itunes:author xmlns:itunes="x">Author</itunes:author>
            <item><title>{title}</title><guid>{guid}</guid>
            <enclosure url="{enclosure}" type="audio/mpeg" length="100" />
            <pubDate>{date}</pubDate></item></channel></rss>"#
        );
        let mut f = parse_feed(xml.as_bytes(), None).unwrap();
        f.episodes[0].published_at = pub_date;
        f
    }

    #[test]
    fn upsert_is_idempotent_and_keeps_ids_and_state() {
        let dir = TempDir::new().unwrap();
        let lib = lib(&dir);
        let f = parsed("g1", "Episode 1", "https://cdn.example/1.mp3", Some(100));
        let out = lib
            .podcast_upsert_feed(PodcastFeedInput {
                feed_url: "https://example.com/feed.xml",
                canonical_url: "https://example.com/feed.xml",
                parsed: &f,
                etag: Some("\"etag1\""),
                last_modified: None,
                itunes_id: None,
                next_refresh_at: 500,
                subscribe: true,
            })
            .unwrap();
        assert!(out.feed_created);
        assert_eq!(out.added_episodes, 1);
        let subs = lib.podcast_subscriptions().unwrap();
        assert_eq!(subs.len(), 1);
        assert_eq!(subs[0].episode_count, 1);
        assert_eq!(subs[0].latest_episode_at, Some(100));
        let page = lib
            .podcast_episodes_page(out.feed_id, 0, 20, "all")
            .unwrap();
        let ep_id = page.items[0].id;
        lib.podcast_save_progress(ep_id, 30_000).unwrap();
        lib.podcast_add_subscription(out.feed_id).unwrap();

        // Same feed again: same feed id, same episode id, state survives.
        let f2 = parsed(
            "g1",
            "Episode 1 (fixed)",
            "https://cdn.example/1.mp3",
            Some(100),
        );
        let out2 = lib
            .podcast_upsert_feed(PodcastFeedInput {
                feed_url: "https://example.com/feed.xml",
                canonical_url: "https://example.com/feed.xml",
                parsed: &f2,
                etag: None,
                last_modified: None,
                itunes_id: Some("123"),
                next_refresh_at: 600,
                subscribe: true,
            })
            .unwrap();
        assert_eq!(out2.feed_id, out.feed_id);
        assert!(!out2.feed_created);
        assert_eq!(out2.added_episodes, 0);
        let ep = lib.podcast_episode(ep_id).unwrap().unwrap();
        assert_eq!(ep.title, "Episode 1 (fixed)");
        assert_eq!(ep.position_ms, 30_000);
        let feed = lib.podcast_feed(out.feed_id).unwrap().unwrap();
        assert_eq!(feed.itunes_id.as_deref(), Some("123"));
        assert_eq!(feed.episode_count, 1);
    }

    #[test]
    fn guid_change_on_same_enclosure_updates_existing_row() {
        let dir = TempDir::new().unwrap();
        let lib = lib(&dir);
        let f = parsed("old-guid", "E", "https://cdn.example/e.mp3", None);
        let out = lib
            .podcast_upsert_feed(PodcastFeedInput {
                feed_url: "https://example.com/f.xml",
                canonical_url: "https://example.com/f.xml",
                parsed: &f,
                etag: None,
                last_modified: None,
                itunes_id: None,
                next_refresh_at: 0,
                subscribe: true,
            })
            .unwrap();
        let id = lib
            .podcast_episodes_page(out.feed_id, 0, 10, "all")
            .unwrap()
            .items[0]
            .id;
        let f2 = parsed("new-guid", "E updated", "https://cdn.example/e.mp3", None);
        lib.podcast_upsert_feed(PodcastFeedInput {
            feed_url: "https://example.com/f.xml",
            canonical_url: "https://example.com/f.xml",
            parsed: &f2,
            etag: None,
            last_modified: None,
            itunes_id: None,
            next_refresh_at: 0,
            subscribe: true,
        })
        .unwrap();
        let page = lib
            .podcast_episodes_page(out.feed_id, 0, 10, "all")
            .unwrap();
        assert_eq!(page.items.len(), 1);
        assert_eq!(page.items[0].id, id);
        assert_eq!(page.items[0].guid.as_deref(), Some("new-guid"));
    }

    #[test]
    fn progress_completion_and_music_stats_stay_clean() {
        let dir = TempDir::new().unwrap();
        let lib = lib(&dir);
        let mut f = parsed(
            "g",
            "Long episode",
            "https://cdn.example/long.mp3",
            Some(10),
        );
        f.episodes[0].duration_ms = Some(600_000);
        let out = lib
            .podcast_upsert_feed(PodcastFeedInput {
                feed_url: "https://example.com/f.xml",
                canonical_url: "https://example.com/f.xml",
                parsed: &f,
                etag: None,
                last_modified: None,
                itunes_id: None,
                next_refresh_at: 0,
                subscribe: true,
            })
            .unwrap();
        let id = lib
            .podcast_episodes_page(out.feed_id, 0, 10, "all")
            .unwrap()
            .items[0]
            .id;
        let st = lib.podcast_save_progress(id, 60_000).unwrap().unwrap();
        assert_eq!(st.position_ms, 60_000);
        assert!(!st.completed);
        let playback = lib.podcast_playback(id).unwrap().unwrap();
        assert_eq!(playback.start_position_ms, 60_000);

        let st = lib.podcast_save_progress(id, 560_000).unwrap().unwrap();
        assert!(st.completed);
        let playback = lib.podcast_playback(id).unwrap().unwrap();
        assert_eq!(playback.start_position_ms, 0);

        assert!(
            lib.podcast_record_listen("https://cdn.example/long.mp3", true)
                .unwrap()
        );
        assert!(
            !lib.podcast_record_listen("https://cdn.example/other.mp3", true)
                .unwrap()
        );
        let conn = lib.conn();
        let listens: i64 = conn
            .query_row("SELECT COUNT(*) FROM listen_events", [], |r| r.get(0))
            .unwrap();
        assert_eq!(listens, 0);
        drop(conn);
        lib.podcast_mark_completed(id, false).unwrap();
        let ep = lib.podcast_episode(id).unwrap().unwrap();
        assert!(!ep.completed && ep.position_ms == 0);
    }

    #[test]
    fn playback_prefers_downloaded_file_and_cover_lookup_works() {
        let dir = TempDir::new().unwrap();
        let lib = lib(&dir);
        let f = parsed("g", "E", "https://cdn.example/e.mp3", Some(5));
        let out = lib
            .podcast_upsert_feed(PodcastFeedInput {
                feed_url: "https://example.com/f.xml",
                canonical_url: "https://example.com/f.xml",
                parsed: &f,
                etag: None,
                last_modified: None,
                itunes_id: None,
                next_refresh_at: 0,
                subscribe: true,
            })
            .unwrap();
        let id = lib
            .podcast_episodes_page(out.feed_id, 0, 10, "all")
            .unwrap()
            .items[0]
            .id;
        let art = dir.path().join("covers/podcasts/cover.jpg");
        std::fs::create_dir_all(art.parent().unwrap()).unwrap();
        std::fs::write(&art, b"jpg").unwrap();
        let f2 = {
            let xml = r#"<rss><channel><title>Show</title>
                <itunes:image xmlns:itunes="x" href="https://example.com/art.jpg" />
                <item><title>E</title><guid>g</guid>
                <enclosure url="https://cdn.example/e.mp3" type="audio/mpeg" /></item></channel></rss>"#;
            parse_feed(xml.as_bytes(), None).unwrap()
        };
        lib.podcast_upsert_feed(PodcastFeedInput {
            feed_url: "https://example.com/f.xml",
            canonical_url: "https://example.com/f.xml",
            parsed: &f2,
            etag: None,
            last_modified: None,
            itunes_id: None,
            next_refresh_at: 0,
            subscribe: true,
        })
        .unwrap();
        assert!(
            lib.podcast_set_artwork(
                out.feed_id,
                "https://example.com/art.jpg",
                art.to_str().unwrap()
            )
            .unwrap()
        );
        assert_eq!(
            lib.podcast_cover_for_path("https://cdn.example/e.mp3")
                .unwrap(),
            Some(art.to_string_lossy().into_owned())
        );
        let file = dir.path().join("podcasts/ep1.mp3");
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        std::fs::write(&file, b"audio").unwrap();
        lib.podcast_download_completed(id, file.to_str().unwrap())
            .unwrap();
        let playback = lib.podcast_playback(id).unwrap().unwrap();
        assert_eq!(playback.path, file.to_string_lossy());
        assert_eq!(playback.enclosure_url, "https://cdn.example/e.mp3");
        let track = playback.track();
        assert!(track.keep_on_restore);
        assert_eq!(track.title.as_deref(), Some("E"));
    }

    #[test]
    fn unsubscribe_deletes_orphan_feed_and_files_but_keeps_other_profiles() {
        let dir = TempDir::new().unwrap();
        let lib = lib(&dir);
        let f = parsed("g", "E", "https://cdn.example/e.mp3", None);
        let out = lib
            .podcast_upsert_feed(PodcastFeedInput {
                feed_url: "https://example.com/f.xml",
                canonical_url: "https://example.com/f.xml",
                parsed: &f,
                etag: None,
                last_modified: None,
                itunes_id: None,
                next_refresh_at: 0,
                subscribe: true,
            })
            .unwrap();
        let id = lib
            .podcast_episodes_page(out.feed_id, 0, 10, "all")
            .unwrap()
            .items[0]
            .id;
        let file = dir.path().join("podcasts/ep.mp3");
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        std::fs::write(&file, b"audio").unwrap();
        lib.podcast_download_completed(id, file.to_str().unwrap())
            .unwrap();

        // Second profile subscribes too; removing profile 1 keeps the feed.
        let second = lib.create_profile("Second").unwrap();
        lib.set_active_profile(second.id).unwrap();
        lib.podcast_add_subscription(out.feed_id).unwrap();
        lib.set_active_profile(crate::library::ProfileId::FIRST)
            .unwrap();
        let removed = lib.podcast_remove_subscription(out.feed_id).unwrap();
        assert!(!removed);
        assert!(lib.podcast_feed(out.feed_id).unwrap().is_some());

        lib.set_active_profile(second.id).unwrap();
        let removed = lib.podcast_remove_subscription(out.feed_id).unwrap();
        assert!(removed);
        assert!(lib.podcast_feed(out.feed_id).unwrap().is_none());
        assert!(!file.exists());
    }

    #[test]
    fn episode_search_folding_downloads_list_and_auto_candidates() {
        let dir = TempDir::new().unwrap();
        let lib = lib(&dir);
        let xml = r#"<rss><channel><title>Show</title>
            <item><title>İstanbul'da Gece</title><guid>a</guid>
              <pubDate>Wed, 02 Oct 2024 08:00:00 +0000</pubDate>
              <enclosure url="https://cdn.example/a.mp3" type="audio/mpeg" /></item>
            <item><title>Ankara Sabahı</title><guid>b</guid>
              <pubDate>Thu, 03 Oct 2024 08:00:00 +0000</pubDate>
              <enclosure url="https://cdn.example/b.mp3" type="audio/mpeg" /></item>
        </channel></rss>"#;
        let f = parse_feed(xml.as_bytes(), None).unwrap();
        let out = lib
            .podcast_upsert_feed(PodcastFeedInput {
                feed_url: "https://example.com/f.xml",
                canonical_url: "https://example.com/f.xml",
                parsed: &f,
                etag: None,
                last_modified: None,
                itunes_id: None,
                next_refresh_at: 0,
                subscribe: true,
            })
            .unwrap();
        let page = lib
            .podcast_episodes_page(out.feed_id, 0, 10, "all")
            .unwrap();
        let istanbul = page
            .items
            .iter()
            .find(|e| e.title.contains("İstanbul"))
            .unwrap()
            .id;
        let ankara = page
            .items
            .iter()
            .find(|e| e.title.contains("Ankara"))
            .unwrap()
            .id;
        let found = lib
            .podcast_search_episodes(Some(out.feed_id), "istanbul", "all", 0, 20)
            .unwrap();
        assert_eq!(found.total, 1);
        assert_eq!(found.items[0].id, istanbul);
        let found_all = lib
            .podcast_search_episodes(None, "gece", "all", 0, 20)
            .unwrap();
        assert_eq!(found_all.total, 1);
        assert_eq!(found_all.items[0].id, istanbul);
        let none = lib
            .podcast_search_episodes(None, "olmayan", "all", 0, 20)
            .unwrap();
        assert_eq!(none.total, 0);

        lib.podcast_mark_completed(istanbul, true).unwrap();
        let candidates = lib
            .podcast_auto_download_candidates(out.feed_id, 5)
            .unwrap();
        assert_eq!(candidates, vec![ankara]);

        let path = dir.path().join("podcasts/b.mp3");
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, b"audio").unwrap();
        lib.podcast_download_completed(ankara, path.to_str().unwrap())
            .unwrap();
        let downloads = lib.podcast_downloads().unwrap();
        assert_eq!(downloads.len(), 1);
        assert_eq!(downloads[0].id, ankara);
        assert_eq!(downloads[0].download_state, "downloaded");
        lib.podcast_clear_download(ankara).unwrap();
        let ep = lib.podcast_episode(ankara).unwrap().unwrap();
        assert_eq!(ep.download_state, "removed");
        assert!(lib.podcast_downloads().unwrap().is_empty());
    }

    #[test]
    fn alternate_selection_persists_and_rejects_unknown_urls() {
        let dir = TempDir::new().unwrap();
        let lib = lib(&dir);
        let xml = r#"<rss xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel>
            <title>Show</title>
            <item><title>E</title><guid>g</guid>
              <enclosure url="https://cdn.example/main.mp3" type="audio/mpeg" />
              <podcast:alternateEnclosure type="audio/opus" bitrate="64000">
                <podcast:source uri="https://cdn.example/alt.opus" />
              </podcast:alternateEnclosure>
              <podcast:transcript url="https://cdn.example/ep.vtt" type="text/vtt" language="tr" />
            </item></channel></rss>"#;
        let f = parse_feed(xml.as_bytes(), None).unwrap();
        let out = lib
            .podcast_upsert_feed(PodcastFeedInput {
                feed_url: "https://example.com/f.xml",
                canonical_url: "https://example.com/f.xml",
                parsed: &f,
                etag: None,
                last_modified: None,
                itunes_id: None,
                next_refresh_at: 0,
                subscribe: true,
            })
            .unwrap();
        let ep = lib
            .podcast_episodes_page(out.feed_id, 0, 10, "all")
            .unwrap()
            .items[0]
            .clone();
        assert_eq!(ep.alternates.len(), 1);
        assert_eq!(ep.transcripts.len(), 1);
        assert_eq!(ep.transcripts[0].language.as_deref(), Some("tr"));

        assert!(
            lib.podcast_set_selected_enclosure(ep.id, Some("https://evil.example/x.mp3"))
                .is_err()
        );
        lib.podcast_set_selected_enclosure(ep.id, Some("https://cdn.example/alt.opus"))
            .unwrap();
        let playback = lib.podcast_playback(ep.id).unwrap().unwrap();
        assert_eq!(playback.path, "https://cdn.example/alt.opus");
        assert_eq!(
            playback.selected_enclosure_url.as_deref(),
            Some("https://cdn.example/alt.opus")
        );
        // Progress/cover lookups recognize the selected alternate URL.
        lib.podcast_save_progress(ep.id, 12_000).unwrap();
        assert!(
            lib.podcast_save_progress_for_path("https://cdn.example/alt.opus", 15_000)
                .unwrap()
                .is_some()
        );
        let by_path = lib
            .podcast_playback_by_path("https://cdn.example/alt.opus")
            .unwrap()
            .unwrap();
        assert_eq!(by_path.episode_id, ep.id);

        lib.podcast_set_selected_enclosure(ep.id, None).unwrap();
        let playback = lib.podcast_playback(ep.id).unwrap().unwrap();
        assert_eq!(playback.path, "https://cdn.example/main.mp3");
        assert!(playback.selected_enclosure_url.is_none());
    }

    #[test]
    fn download_and_playback_use_selected_source_and_prefer_offline_file() {
        let dir = TempDir::new().unwrap();
        let lib = lib(&dir);
        let xml = r#"<rss xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel>
            <title>Show</title>
            <item><title>E</title><guid>g</guid>
              <enclosure url="https://cdn.example/main.mp3" type="audio/mpeg" length="1000" />
              <podcast:alternateEnclosure type="audio/opus" bitrate="96000">
                <podcast:source uri="https://cdn.example/alt.opus" />
              </podcast:alternateEnclosure>
            </item></channel></rss>"#;
        let f = parse_feed(xml.as_bytes(), None).unwrap();
        let out = lib
            .podcast_upsert_feed(PodcastFeedInput {
                feed_url: "https://example.com/f.xml",
                canonical_url: "https://example.com/f.xml",
                parsed: &f,
                etag: None,
                last_modified: None,
                itunes_id: None,
                next_refresh_at: 0,
                subscribe: true,
            })
            .unwrap();
        let ep = lib
            .podcast_episodes_page(out.feed_id, 0, 10, "all")
            .unwrap()
            .items[0]
            .clone();
        // Default download uses the main enclosure.
        let info = lib.podcast_download_info(ep.id).unwrap().unwrap();
        assert_eq!(info.enclosure_url, "https://cdn.example/main.mp3");
        assert_eq!(info.mime_type.as_deref(), Some("audio/mpeg"));
        // Selecting an alternate applies to downloads too.
        lib.podcast_set_selected_enclosure(ep.id, Some("https://cdn.example/alt.opus"))
            .unwrap();
        let info = lib.podcast_download_info(ep.id).unwrap().unwrap();
        assert_eq!(info.enclosure_url, "https://cdn.example/alt.opus");
        assert_eq!(info.mime_type.as_deref(), Some("audio/opus"));
        // A downloaded file takes priority over a remote selected stream.
        let offline = dir.path().join("offline-alt.opus");
        std::fs::write(&offline, b"offline").unwrap();
        lib.podcast_download_completed(ep.id, offline.to_str().unwrap())
            .unwrap();
        let playback = lib.podcast_playback(ep.id).unwrap().unwrap();
        assert_eq!(playback.path, offline.to_str().unwrap());
        assert_eq!(
            playback.selected_enclosure_url.as_deref(),
            Some("https://cdn.example/alt.opus")
        );
    }

    #[test]
    fn profile_state_is_isolated() {
        let dir = TempDir::new().unwrap();
        let lib = lib(&dir);
        let f = parsed("g", "E", "https://cdn.example/e.mp3", None);
        let out = lib
            .podcast_upsert_feed(PodcastFeedInput {
                feed_url: "https://example.com/f.xml",
                canonical_url: "https://example.com/f.xml",
                parsed: &f,
                etag: None,
                last_modified: None,
                itunes_id: None,
                next_refresh_at: 0,
                subscribe: true,
            })
            .unwrap();
        let id = lib
            .podcast_episodes_page(out.feed_id, 0, 10, "all")
            .unwrap()
            .items[0]
            .id;
        lib.podcast_save_progress(id, 42_000).unwrap();
        let second = lib.create_profile("Second").unwrap();
        lib.set_active_profile(second.id).unwrap();
        assert!(lib.podcast_subscriptions().unwrap().is_empty());
        let ep = lib.podcast_episode(id).unwrap().unwrap();
        assert_eq!(ep.position_ms, 0);
        assert!(!ep.completed);
        // Fresh connection still opens the current schema cleanly.
        let conn = Connection::open(dir.path().join("library.sqlite3")).unwrap();
        let ver: i64 = conn
            .query_row("PRAGMA user_version", [], |r| r.get(0))
            .unwrap();
        assert_eq!(ver, crate::library::db::SCHEMA_VERSION);
    }
}
