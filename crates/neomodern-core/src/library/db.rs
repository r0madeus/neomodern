//! SQLite schema and queries. All functions take a plain `&Connection` so
//! they can be tested without the [`super::Library`] facade.

use super::profiles::{DEFAULT_FIRST_PROFILE_NAME, PROFILE_COLORS, ProfileId};
use super::{
    AlbumDetail, AlbumRow, ArtistMeta, ArtistProfile, ArtistRow, ArtistTopTrack, BucketStat,
    DynamicMix, FavoriteRef, FolderInfo, GenreDetail, GenreRow, HomeFeed, HomeMixDetail,
    ListeningStats, NewListenEvent, Page, PlaylistInfo, RecentListen, RecentTrack, Result,
    StatsSummary, TopAlbumStat, TopArtistStat, TopGenreStat, TopTrackStat, TrackMeta, TrackRow,
};
use crate::queue::Track;
use rusqlite::types::Value;
use rusqlite::{Connection, OptionalExtension, Row, params_from_iter};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

/// The newest schema this build knows; a newer database is refused.
pub const SCHEMA_VERSION: i64 = 25;

pub(super) const SCHEMA_V1: &str = "
CREATE TABLE folders (
    id   INTEGER PRIMARY KEY,
    path TEXT NOT NULL UNIQUE
);
CREATE TABLE albums (
    id           INTEGER PRIMARY KEY,
    title        TEXT NOT NULL COLLATE NOCASE,
    album_artist TEXT NOT NULL COLLATE NOCASE,
    year         INTEGER,
    cover        TEXT,
    UNIQUE (title, album_artist)
);
CREATE TABLE tracks (
    id          INTEGER PRIMARY KEY,
    folder_id   INTEGER NOT NULL REFERENCES folders(id) ON DELETE CASCADE,
    path        TEXT NOT NULL UNIQUE,
    mtime       INTEGER NOT NULL,
    size        INTEGER NOT NULL,
    title       TEXT NOT NULL COLLATE NOCASE,
    artist      TEXT NOT NULL COLLATE NOCASE,
    album_id    INTEGER REFERENCES albums(id),
    track_no    INTEGER,
    disc_no     INTEGER,
    year        INTEGER,
    duration_ms INTEGER,
    genre       TEXT,
    added_at    INTEGER NOT NULL
);
CREATE INDEX tracks_folder   ON tracks(folder_id);
CREATE INDEX tracks_album    ON tracks(album_id, disc_no, track_no, title);
CREATE INDEX tracks_artist   ON tracks(artist, title);
CREATE INDEX tracks_title    ON tracks(title);
CREATE INDEX tracks_added    ON tracks(added_at DESC);
";

pub(super) const SCHEMA_V2: &str = "
CREATE TABLE playlists (
    id         INTEGER PRIMARY KEY,
    name       TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
CREATE TABLE playlist_tracks (
    playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
    position    INTEGER NOT NULL,
    track_id    INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    PRIMARY KEY (playlist_id, position)
);
CREATE INDEX playlist_tracks_track ON playlist_tracks(track_id);
";

const SCHEMA_V3: &str = "
CREATE TABLE albums_v3 (
    id           INTEGER PRIMARY KEY,
    title        TEXT NOT NULL COLLATE NOCASE,
    album_artist TEXT NOT NULL COLLATE NOCASE,
    year         INTEGER,
    cover        TEXT
);
INSERT INTO albums_v3(id, title, album_artist, year, cover)
SELECT id, title, album_artist, year, cover FROM albums;
DROP TABLE albums;
ALTER TABLE albums_v3 RENAME TO albums;
CREATE UNIQUE INDEX albums_key ON albums(title, album_artist, COALESCE(year, -1));
INSERT OR IGNORE INTO albums(title, album_artist, year, cover)
SELECT DISTINCT a.title, a.album_artist, t.year, a.cover
FROM tracks t
JOIN albums a ON a.id = t.album_id
WHERE COALESCE(t.year, -1) != COALESCE(a.year, -1);
UPDATE tracks
SET album_id = (
    SELECT target.id
    FROM albums cur
    JOIN albums target
      ON target.title = cur.title
     AND target.album_artist = cur.album_artist
     AND COALESCE(target.year, -1) = COALESCE(tracks.year, -1)
    WHERE cur.id = tracks.album_id
)
WHERE album_id IS NOT NULL
  AND COALESCE(year, -1) != (
      SELECT COALESCE(a.year, -1) FROM albums a WHERE a.id = tracks.album_id
  );
";

const SCHEMA_V4: &str = "
CREATE TABLE favorites (
    track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    added_at INTEGER NOT NULL
);
CREATE INDEX favorites_added ON favorites(added_at DESC);
";

const SCHEMA_V5: &str = "
ALTER TABLE playlists ADD COLUMN cover TEXT;
";

const SCHEMA_V6: &str = "
CREATE TABLE listen_events (
    id          INTEGER PRIMARY KEY,
    track_id    INTEGER REFERENCES tracks(id) ON DELETE SET NULL,
    path        TEXT NOT NULL,
    title       TEXT NOT NULL COLLATE NOCASE,
    artist      TEXT NOT NULL COLLATE NOCASE,
    album       TEXT NOT NULL COLLATE NOCASE,
    genre       TEXT NOT NULL COLLATE NOCASE,
    duration_ms INTEGER,
    started_at  INTEGER NOT NULL,
    ended_at    INTEGER NOT NULL,
    listened_ms INTEGER NOT NULL,
    completed   INTEGER NOT NULL DEFAULT 0,
    skipped     INTEGER NOT NULL DEFAULT 0,
    source      TEXT NOT NULL DEFAULT 'local'
);
CREATE INDEX listen_events_started ON listen_events(started_at DESC);
CREATE INDEX listen_events_artist ON listen_events(artist, started_at);
CREATE INDEX listen_events_track ON listen_events(track_id);
";

const SCHEMA_V7: &str = "
CREATE TABLE track_artists (
    track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    artist   TEXT NOT NULL COLLATE NOCASE,
    position INTEGER NOT NULL,
    PRIMARY KEY (track_id, artist)
);
CREATE INDEX track_artists_artist ON track_artists(artist, track_id);

CREATE TABLE artists_meta (
    name_key   TEXT PRIMARY KEY COLLATE NOCASE,
    display    TEXT NOT NULL,
    image      TEXT,
    bio        TEXT,
    fetched_at INTEGER NOT NULL
);
";

/// Home-feed queries match listen events to tracks by path when the track
/// id was lost, so `path` needs an index.
const SCHEMA_V10: &str = "
CREATE INDEX IF NOT EXISTS listen_events_path ON listen_events(path);
";

pub(super) const SCHEMA_V9: &str = "
CREATE TABLE IF NOT EXISTS tag_history (
    id       INTEGER PRIMARY KEY,
    batch_id INTEGER NOT NULL,
    track_id INTEGER,
    path     TEXT NOT NULL,
    saved_at INTEGER NOT NULL,
    old_json TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS tag_history_batch ON tag_history(batch_id);
";

/// PC <-> phone sync (docs/SYNC.md): the replicated record of favourites,
/// playlists and listening history, plus local-only bookkeeping. Sync rows
/// store track *keys*, never `tracks.id`, so they have no foreign keys into
/// the library: a song missing on this device must not cascade them away.
pub(crate) const SCHEMA_V13: &str = "
CREATE TABLE IF NOT EXISTS sync_meta (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS sync_favorites (
    key         TEXT PRIMARY KEY,
    title       TEXT NOT NULL,
    artist      TEXT NOT NULL,
    album       TEXT NOT NULL,
    duration_ms INTEGER,
    is_on       INTEGER NOT NULL,
    hlc         TEXT NOT NULL,
    seq         INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS sync_favorites_seq ON sync_favorites(seq);
CREATE TABLE IF NOT EXISTS sync_playlists (
    uuid         TEXT PRIMARY KEY,
    name         TEXT NOT NULL,
    name_hlc     TEXT NOT NULL,
    cover_preset TEXT,
    cover_hlc    TEXT NOT NULL,
    deleted      INTEGER NOT NULL,
    deleted_hlc  TEXT NOT NULL,
    created_at   INTEGER NOT NULL,
    reconciled   INTEGER NOT NULL DEFAULT 1,
    seq          INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS sync_playlists_seq ON sync_playlists(seq);
CREATE TABLE IF NOT EXISTS sync_playlist_entries (
    uuid          TEXT PRIMARY KEY,
    playlist_uuid TEXT NOT NULL,
    key           TEXT NOT NULL,
    title         TEXT NOT NULL,
    artist        TEXT NOT NULL,
    album         TEXT NOT NULL,
    duration_ms   INTEGER,
    added_at      INTEGER NOT NULL,
    pos           TEXT NOT NULL,
    pos_hlc       TEXT NOT NULL,
    deleted       INTEGER NOT NULL,
    deleted_hlc   TEXT NOT NULL,
    seq           INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS sync_playlist_entries_list
    ON sync_playlist_entries(playlist_uuid, pos, uuid);
CREATE INDEX IF NOT EXISTS sync_playlist_entries_seq ON sync_playlist_entries(seq);
CREATE TABLE IF NOT EXISTS sync_listens (
    uid         TEXT PRIMARY KEY,
    key         TEXT NOT NULL,
    title       TEXT NOT NULL,
    artist      TEXT NOT NULL,
    album       TEXT NOT NULL,
    genre       TEXT NOT NULL,
    duration_ms INTEGER,
    path        TEXT NOT NULL,
    started_at  INTEGER NOT NULL,
    ended_at    INTEGER NOT NULL,
    listened_ms INTEGER NOT NULL,
    completed   INTEGER NOT NULL,
    skipped     INTEGER NOT NULL,
    seq         INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS sync_listens_seq ON sync_listens(seq);
CREATE TABLE IF NOT EXISTS sync_playlist_map (
    playlist_id INTEGER PRIMARY KEY,
    uuid        TEXT NOT NULL UNIQUE
);
CREATE TABLE IF NOT EXISTS sync_peers (
    device_id         TEXT PRIMARY KEY,
    name              TEXT NOT NULL,
    secret            BLOB NOT NULL,
    last_seq_sent     INTEGER NOT NULL DEFAULT 0,
    last_seq_received INTEGER NOT NULL DEFAULT 0,
    last_sync_at      INTEGER
);
CREATE TABLE IF NOT EXISTS sync_present (
    track_id INTEGER PRIMARY KEY,
    key      TEXT NOT NULL
);
";

/// Profiles (K24): the `profiles` table and the `profile_id` columns. Runs
/// with `foreign_keys = OFF` (a column with a REFERENCES clause and a
/// non-NULL default cannot be added otherwise, and `favorites` is rebuilt).
/// The `DEFAULT 1` only lets ALTER TABLE work and keeps old sync SQL on
/// profile 1; every library INSERT sets `profile_id` explicitly.
const SCHEMA_V14: &str = "
CREATE TABLE IF NOT EXISTS profiles (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    name       TEXT NOT NULL,
    color      TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
";

const SCHEMA_V14_FAVORITES: &str = "
CREATE TABLE favorites_v14 (
    profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    track_id   INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    added_at   INTEGER NOT NULL,
    PRIMARY KEY (profile_id, track_id)
);
INSERT INTO favorites_v14(profile_id, track_id, added_at)
SELECT 1, track_id, added_at FROM favorites;
DROP TABLE favorites;
ALTER TABLE favorites_v14 RENAME TO favorites;
";

/// The listening indexes the profile-scoped ones replace.
const SCHEMA_V14_DROP_INDEXES: &str = "
DROP INDEX IF EXISTS listen_events_started;
DROP INDEX IF EXISTS listen_events_artist;
DROP INDEX IF EXISTS listen_events_track;
DROP INDEX IF EXISTS listen_events_path;
DROP INDEX IF EXISTS idx_listen_events_artist_nocase;
DROP INDEX IF EXISTS idx_listen_events_track_play;
DROP INDEX IF EXISTS idx_listen_events_unlinked_path_play;
DROP INDEX IF EXISTS idx_listen_events_started_at;
";

fn has_column(conn: &Connection, table: &str, column: &str) -> Result<bool> {
    Ok(conn.query_row(
        "SELECT COUNT(*) > 0 FROM pragma_table_info(?1) WHERE name = ?2",
        [table, column],
        |r| r.get(0),
    )?)
}

/// Schema v14, written so a repeated run is harmless (like v13).
fn migrate_v14(conn: &Connection, first_profile_name: &str) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    tx.execute_batch(SCHEMA_V14)?;
    tx.execute(
        "INSERT OR IGNORE INTO profiles(id, name, color, created_at) VALUES (1, ?1, ?2, ?3)",
        rusqlite::params![first_profile_name, PROFILE_COLORS[0], now_secs()],
    )?;
    for table in ["playlists", "listen_events"] {
        if !has_column(&tx, table, "profile_id")? {
            tx.execute_batch(&format!(
                "ALTER TABLE {table}
                 ADD COLUMN profile_id INTEGER NOT NULL DEFAULT 1 REFERENCES profiles(id) ON DELETE CASCADE;"
            ))?;
        }
    }
    if !has_column(&tx, "favorites", "profile_id")? {
        tx.execute_batch(SCHEMA_V14_FAVORITES)?;
    }
    tx.execute_batch(SCHEMA_V14_DROP_INDEXES)?;
    tx.pragma_update(None, "user_version", 14)?;
    tx.commit()?;
    Ok(())
}

/// Per-profile sync (K24, `docs/PROFILES.md`): every pairing is bound to one
/// profile and the replicated rows carry the profile they belong to.
/// `sync_playlist_map` (playlist ids are global) and `sync_present`
/// (presence is about the library) stay shared. Runs with
/// `foreign_keys = OFF`, like v14.
const SCHEMA_V15_FAVORITES: &str = "
CREATE TABLE sync_favorites_v15 (
    profile_id  INTEGER NOT NULL DEFAULT 1 REFERENCES profiles(id) ON DELETE CASCADE,
    key         TEXT NOT NULL,
    title       TEXT NOT NULL,
    artist      TEXT NOT NULL,
    album       TEXT NOT NULL,
    duration_ms INTEGER,
    is_on       INTEGER NOT NULL,
    hlc         TEXT NOT NULL,
    seq         INTEGER NOT NULL,
    PRIMARY KEY (profile_id, key)
);
INSERT INTO sync_favorites_v15(profile_id, key, title, artist, album, duration_ms, is_on, hlc, seq)
SELECT 1, key, title, artist, album, duration_ms, is_on, hlc, seq FROM sync_favorites;
DROP TABLE sync_favorites;
ALTER TABLE sync_favorites_v15 RENAME TO sync_favorites;
";

const SCHEMA_V15_INDEXES: &str = "
DROP INDEX IF EXISTS sync_favorites_seq;
DROP INDEX IF EXISTS sync_playlists_seq;
DROP INDEX IF EXISTS sync_playlist_entries_seq;
DROP INDEX IF EXISTS sync_listens_seq;
CREATE INDEX IF NOT EXISTS sync_favorites_profile_seq ON sync_favorites(profile_id, seq);
CREATE INDEX IF NOT EXISTS sync_playlists_profile_seq ON sync_playlists(profile_id, seq);
CREATE INDEX IF NOT EXISTS sync_playlist_entries_profile_seq ON sync_playlist_entries(profile_id, seq);
CREATE INDEX IF NOT EXISTS sync_listens_profile_seq ON sync_listens(profile_id, seq);
";

/// Schema v15, written so a repeated run is harmless (like v13 and v14).
fn migrate_v15(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    for table in [
        "sync_peers",
        "sync_playlists",
        "sync_playlist_entries",
        "sync_listens",
    ] {
        if !has_column(&tx, table, "profile_id")? {
            tx.execute_batch(&format!(
                "ALTER TABLE {table}
                 ADD COLUMN profile_id INTEGER NOT NULL DEFAULT 1 REFERENCES profiles(id) ON DELETE CASCADE;"
            ))?;
        }
    }
    if !has_column(&tx, "sync_favorites", "profile_id")? {
        tx.execute_batch(SCHEMA_V15_FAVORITES)?;
    }
    tx.execute_batch(SCHEMA_V15_INDEXES)?;
    tx.pragma_update(None, "user_version", 15)?;
    tx.commit()?;
    Ok(())
}

/// Schema v17: indexes in A to Z order (`neoalpha`) for the song list sorted
/// by title or artist, so a page of a big library does not sort every track.
/// The collation's order is frozen because these indexes depend on it.
fn migrate_v17(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    tx.execute_batch(
        "CREATE INDEX IF NOT EXISTS tracks_title_alpha
             ON tracks(title COLLATE neoalpha, artist COLLATE neoalpha, id);
         CREATE INDEX IF NOT EXISTS tracks_artist_alpha
             ON tracks(artist COLLATE neoalpha, title COLLATE neoalpha);",
    )?;
    tx.pragma_update(None, "user_version", 17)?;
    tx.commit()?;
    Ok(())
}

/// Schema v18: technical audio quality properties (codec, bitrate, sample rate,
/// bit depth, channels, quality_score) and a reversible `hidden` flag for
/// lower-quality duplicate tracks.
fn migrate_v18(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    for (col, ty) in [
        ("codec", "TEXT"),
        ("bitrate_kbps", "INTEGER"),
        ("sample_rate_hz", "INTEGER"),
        ("bit_depth", "INTEGER"),
        ("channels", "INTEGER"),
        ("quality_score", "INTEGER"),
        ("hidden", "INTEGER NOT NULL DEFAULT 0"),
    ] {
        if !has_column(&tx, "tracks", col)? {
            tx.execute_batch(&format!("ALTER TABLE tracks ADD COLUMN {col} {ty};"))?;
        }
    }
    tx.pragma_update(None, "user_version", 18)?;
    tx.commit()?;
    Ok(())
}

/// Schema v19: recoverable Trash bin for deleted audio tracks.
fn migrate_v19(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS trashed_tracks (
             id            INTEGER PRIMARY KEY,
             folder_id     INTEGER NOT NULL,
             original_path TEXT NOT NULL,
             trashed_path  TEXT NOT NULL UNIQUE,
             title         TEXT NOT NULL,
             artist        TEXT NOT NULL,
             album         TEXT NOT NULL,
             size          INTEGER NOT NULL DEFAULT 0,
             trashed_at    INTEGER NOT NULL
         );
         CREATE INDEX IF NOT EXISTS trashed_tracks_at ON trashed_tracks(trashed_at DESC);",
    )?;
    tx.pragma_update(None, "user_version", 19)?;
    tx.commit()?;
    Ok(())
}

/// Schema v20: pending (cloud/missing) tracks imported from Spotify/YT Music/M3U
/// into playlists (`playlist_id IS NOT NULL`) or Favorites (`playlist_id IS NULL`).
fn migrate_v20(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS pending_tracks (
             id          INTEGER PRIMARY KEY,
             profile_id  INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
             playlist_id INTEGER REFERENCES playlists(id) ON DELETE CASCADE,
             position    INTEGER NOT NULL DEFAULT 0,
             title       TEXT NOT NULL,
             artist      TEXT NOT NULL DEFAULT '',
             album       TEXT NOT NULL DEFAULT '',
             duration_ms INTEGER,
             created_at  INTEGER NOT NULL
         );
         CREATE INDEX IF NOT EXISTS pending_tracks_scope
             ON pending_tracks(profile_id, playlist_id, position, id);",
    )?;
    tx.pragma_update(None, "user_version", 20)?;
    tx.commit()?;
    Ok(())
}

/// Schema v21: persist fetched online discography albums per artist in
/// `artists_meta.online_albums_json` so they stay available across visits and offline.
fn migrate_v21(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    if !has_column(&tx, "artists_meta", "online_albums_json")? {
        tx.execute_batch("ALTER TABLE artists_meta ADD COLUMN online_albums_json TEXT;")?;
    }
    tx.pragma_update(None, "user_version", 21)?;
    tx.commit()?;
    Ok(())
}

/// Schema v22: persist pure-Rust PCM audio quality verification metrics
/// (spectral cutoff, effective bit depth, dynamic range, clipping, 64-bin
/// spectrum, verdict, and verified mtime) on `tracks`.
fn migrate_v22(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    for (col, ty) in [
        ("pcm_verdict", "TEXT"),
        ("pcm_cutoff_hz", "INTEGER"),
        ("pcm_effective_bits", "INTEGER"),
        ("pcm_dr_db", "REAL"),
        ("pcm_clipping_pct", "REAL"),
        ("pcm_spectrum", "TEXT"),
        ("pcm_verified_mtime", "INTEGER"),
    ] {
        if !has_column(&tx, "tracks", col)? {
            tx.execute_batch(&format!("ALTER TABLE tracks ADD COLUMN {col} {ty};"))?;
        }
    }
    tx.pragma_update(None, "user_version", 22)?;
    tx.commit()?;
    Ok(())
}

/// Schema v23: podcast feeds, episodes, per-profile subscriptions/episode
/// state and shared episode download fields. See `library::podcast`.
const SCHEMA_V23: &str = "
CREATE TABLE IF NOT EXISTS podcast_feeds (
    id               INTEGER PRIMARY KEY,
    feed_url         TEXT NOT NULL UNIQUE,
    canonical_url    TEXT NOT NULL,
    title            TEXT NOT NULL DEFAULT '',
    author           TEXT NOT NULL DEFAULT '',
    description      TEXT NOT NULL DEFAULT '',
    homepage_url     TEXT,
    language         TEXT,
    explicit         INTEGER NOT NULL DEFAULT 0,
    image_url        TEXT,
    image_path       TEXT,
    podcast_guid     TEXT,
    itunes_id        TEXT,
    categories_json  TEXT NOT NULL DEFAULT '[]',
    last_checked_at  INTEGER,
    last_success_at  INTEGER,
    etag             TEXT,
    last_modified    TEXT,
    next_refresh_at  INTEGER NOT NULL DEFAULT 0,
    error_count      INTEGER NOT NULL DEFAULT 0,
    last_error       TEXT,
    created_at       INTEGER NOT NULL,
    updated_at       INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS podcast_episodes (
    id               INTEGER PRIMARY KEY,
    feed_id          INTEGER NOT NULL REFERENCES podcast_feeds(id) ON DELETE CASCADE,
    guid_key         TEXT NOT NULL,
    guid             TEXT,
    title            TEXT NOT NULL,
    description_html TEXT,
    description_text TEXT NOT NULL DEFAULT '',
    published_at     INTEGER,
    duration_ms      INTEGER,
    enclosure_url    TEXT NOT NULL,
    mime_type        TEXT,
    size_bytes       INTEGER,
    image_url        TEXT,
    season           INTEGER,
    episode_no       INTEGER,
    episode_type     TEXT,
    chapters_url     TEXT,
    download_state   TEXT NOT NULL DEFAULT 'none',
    downloaded_path  TEXT,
    downloaded_at    INTEGER,
    download_error   TEXT,
    first_seen_at    INTEGER NOT NULL,
    updated_at       INTEGER NOT NULL,
    UNIQUE(feed_id, guid_key)
);
CREATE INDEX IF NOT EXISTS podcast_episodes_feed_pub
    ON podcast_episodes(feed_id, published_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS podcast_episodes_pub
    ON podcast_episodes(published_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS podcast_episodes_enclosure
    ON podcast_episodes(enclosure_url);
CREATE TABLE IF NOT EXISTS podcast_subscriptions (
    profile_id    INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    feed_id       INTEGER NOT NULL REFERENCES podcast_feeds(id) ON DELETE CASCADE,
    subscribed_at INTEGER NOT NULL,
    auto_download INTEGER NOT NULL DEFAULT 0,
    pinned        INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (profile_id, feed_id)
);
CREATE INDEX IF NOT EXISTS podcast_subscriptions_feed
    ON podcast_subscriptions(feed_id);
CREATE TABLE IF NOT EXISTS podcast_episode_state (
    profile_id     INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    episode_id     INTEGER NOT NULL REFERENCES podcast_episodes(id) ON DELETE CASCADE,
    position_ms    INTEGER NOT NULL DEFAULT 0,
    completed      INTEGER NOT NULL DEFAULT 0,
    last_played_at INTEGER,
    played_at      INTEGER,
    PRIMARY KEY (profile_id, episode_id)
);
CREATE INDEX IF NOT EXISTS podcast_episode_state_recent
    ON podcast_episode_state(profile_id, last_played_at DESC);
CREATE INDEX IF NOT EXISTS podcast_episode_state_episode
    ON podcast_episode_state(episode_id);
";

fn migrate_v23(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    tx.execute_batch(SCHEMA_V23)?;
    tx.pragma_update(None, "user_version", 23)?;
    tx.commit()?;
    Ok(())
}

/// Schema v24: Podcasting 2.0 transcripts/alternate enclosures on episodes
/// and the per-profile selected alternate stream URL.
fn migrate_v24(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    for (table, col, ty) in [
        ("podcast_episodes", "transcripts_json", "TEXT"),
        ("podcast_episodes", "alternates_json", "TEXT"),
        ("podcast_episode_state", "selected_enclosure_url", "TEXT"),
    ] {
        if !has_column(&tx, table, col)? {
            tx.execute_batch(&format!("ALTER TABLE {table} ADD COLUMN {col} {ty};"))?;
        }
    }
    tx.pragma_update(None, "user_version", 24)?;
    tx.commit()?;
    Ok(())
}

/// Schema v25: podcast subscriptions and episode state in the replicated
/// sync record (docs/SYNC.md). Sync rows key podcasts by feed URL and episode
/// guid key, never by local ids, so a show/episode missing on one device is
/// kept unresolved instead of cascading away.
const SCHEMA_V25: &str = "
CREATE TABLE IF NOT EXISTS sync_podcast_subs (
    profile_id        INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    feed_url          TEXT NOT NULL,
    title             TEXT NOT NULL,
    author            TEXT NOT NULL,
    image_url         TEXT,
    homepage_url      TEXT,
    language          TEXT,
    explicit          INTEGER NOT NULL,
    meta_hlc          TEXT NOT NULL,
    subscribed        INTEGER NOT NULL,
    subscribed_hlc    TEXT NOT NULL,
    auto_download     INTEGER NOT NULL,
    auto_download_hlc TEXT NOT NULL,
    pinned            INTEGER NOT NULL,
    pinned_hlc        TEXT NOT NULL,
    seq               INTEGER NOT NULL,
    PRIMARY KEY (profile_id, feed_url)
);
CREATE INDEX IF NOT EXISTS sync_podcast_subs_profile_seq
    ON sync_podcast_subs(profile_id, seq);
CREATE TABLE IF NOT EXISTS sync_podcast_states (
    profile_id             INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    feed_url               TEXT NOT NULL,
    episode_key            TEXT NOT NULL,
    enclosure_url          TEXT NOT NULL,
    position_ms            INTEGER NOT NULL,
    completed              INTEGER NOT NULL,
    last_played_at         INTEGER,
    played_at              INTEGER,
    selected_enclosure_url TEXT,
    hlc                    TEXT NOT NULL,
    seq                    INTEGER NOT NULL,
    PRIMARY KEY (profile_id, feed_url, episode_key)
);
CREATE INDEX IF NOT EXISTS sync_podcast_states_profile_seq
    ON sync_podcast_states(profile_id, seq);
";

fn migrate_v25(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    tx.execute_batch(SCHEMA_V25)?;
    tx.pragma_update(None, "user_version", 25)?;
    tx.commit()?;
    Ok(())
}

/// Schema v16: an optional PIN per profile (K25), stored salted and hashed
/// (see `library::profiles`). Repeating it is harmless.
fn migrate_v16(conn: &Connection) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    if !has_column(&tx, "profiles", "pin")? {
        tx.execute_batch("ALTER TABLE profiles ADD COLUMN pin TEXT;")?;
    }
    tx.pragma_update(None, "user_version", 16)?;
    tx.commit()?;
    Ok(())
}

/// Opens-time setup: pragmas and migrations. A database that gets its first
/// profile in this call names it [`DEFAULT_FIRST_PROFILE_NAME`].
pub fn init(conn: &Connection) -> Result<()> {
    init_with_first_profile(conn, DEFAULT_FIRST_PROFILE_NAME)
}

/// Fold text for case- and diacritic-insensitive local search, including
/// Turkish dotted/dotless I (`İ/i/I/ı`) and `ş/ğ/ü/ö/ç`.
pub(crate) fn fold_search_text(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            'İ' | 'I' | 'ı' | 'i' | 'Í' | 'Ì' | 'Î' | 'Ï' | 'í' | 'ì' | 'î' | 'ï' => {
                out.push('i')
            }
            'Ş' | 'ş' | 'Ś' | 'ś' | 'Š' | 'š' => out.push('s'),
            'Ğ' | 'ğ' => out.push('g'),
            'Ü' | 'ü' | 'Ú' | 'Ù' | 'Û' | 'ú' | 'ù' | 'û' => out.push('u'),
            'Ö' | 'ö' | 'Ó' | 'Ò' | 'Ô' | 'Õ' | 'ó' | 'ò' | 'ô' | 'õ' => out.push('o'),
            'Ç' | 'ç' | 'Ć' | 'ć' | 'Č' | 'č' => out.push('c'),
            'Á' | 'À' | 'Â' | 'Ä' | 'Ã' | 'Å' | 'á' | 'à' | 'â' | 'ä' | 'ã' | 'å' => {
                out.push('a')
            }
            'É' | 'È' | 'Ê' | 'Ë' | 'é' | 'è' | 'ê' | 'ë' => out.push('e'),
            'Ñ' | 'ñ' => out.push('n'),
            'Ý' | 'ý' | 'ÿ' => out.push('y'),
            'Ź' | 'ź' | 'Ż' | 'ż' | 'Ž' | 'ž' => out.push('z'),
            'Ł' | 'ł' => out.push('l'),
            _ => {
                for lower in ch.to_lowercase() {
                    out.push(lower);
                }
            }
        }
    }
    out
}

/// Album, artist and song lists sort A to Z with the Turkish letters in their
/// places (`library::alpha`), and indexes are built with that collation, so
/// every connection registers it before it reads the file.
pub fn register_collation(conn: &Connection) -> Result<()> {
    conn.create_collation(super::alpha::COLLATION, super::alpha::compare)?;
    conn.create_scalar_function(
        "neofold",
        1,
        rusqlite::functions::FunctionFlags::SQLITE_UTF8
            | rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC,
        |ctx| {
            let val: Option<String> = ctx.get(0)?;
            Ok(val.map(|s| fold_search_text(&s)).unwrap_or_default())
        },
    )?;
    Ok(())
}

/// Like [`init`]; `first_profile_name` names profile 1 when the v14
/// migration creates it.
pub fn init_with_first_profile(conn: &Connection, first_profile_name: &str) -> Result<()> {
    register_collation(conn)?;
    conn.pragma_update(None, "journal_mode", "WAL")?;
    conn.pragma_update(None, "foreign_keys", true)?;
    conn.pragma_update(None, "synchronous", "NORMAL")?;
    let version: i64 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    if version > SCHEMA_VERSION {
        return Err(super::LibraryError::Other(format!(
            "library database version {version} is newer than supported {SCHEMA_VERSION}"
        )));
    }
    if version < 1 {
        let tx = conn.unchecked_transaction()?;
        tx.execute_batch(SCHEMA_V1)?;
        tx.pragma_update(None, "user_version", 1)?;
        tx.commit()?;
    }
    if version < 2 {
        let tx = conn.unchecked_transaction()?;
        tx.execute_batch(SCHEMA_V2)?;
        tx.pragma_update(None, "user_version", 2)?;
        tx.commit()?;
    }
    if version < 3 {
        // Dropping `albums` to replace its UNIQUE constraint requires
        // `foreign_keys = OFF` outside the transaction; FKs are re-enabled
        // before returning.
        conn.pragma_update(None, "foreign_keys", false)?;
        let res = (|| -> Result<()> {
            let tx = conn.unchecked_transaction()?;
            tx.execute_batch(SCHEMA_V3)?;
            delete_empty_albums(&tx)?;
            tx.pragma_update(None, "user_version", 3)?;
            tx.commit()?;
            Ok(())
        })();
        conn.pragma_update(None, "foreign_keys", true)?;
        res?;
    }
    if version < 4 {
        let tx = conn.unchecked_transaction()?;
        tx.execute_batch(SCHEMA_V4)?;
        tx.pragma_update(None, "user_version", 4)?;
        tx.commit()?;
    }
    if version < 5 {
        let tx = conn.unchecked_transaction()?;
        tx.execute_batch(SCHEMA_V5)?;
        tx.pragma_update(None, "user_version", 5)?;
        tx.commit()?;
    }
    if version < 6 {
        let tx = conn.unchecked_transaction()?;
        tx.execute_batch(SCHEMA_V6)?;
        tx.pragma_update(None, "user_version", 6)?;
        tx.commit()?;
    }
    if version < 7 {
        let tx = conn.unchecked_transaction()?;
        tx.execute_batch(SCHEMA_V7)?;
        backfill_track_artists(&tx)?;
        tx.pragma_update(None, "user_version", 7)?;
        tx.commit()?;
    }
    if version < 8 {
        // v3 keyed albums by each track's own year, which split albums whose
        // tracks carry different or missing years. Re-derive albums per
        // folder group, and re-split artists with the corrected rules.
        let tx = conn.unchecked_transaction()?;
        regroup_all_albums(&tx)?;
        let orphan_covers = delete_empty_albums(&tx)?;
        backfill_track_artists(&tx)?;
        tx.pragma_update(None, "user_version", 8)?;
        tx.commit()?;
        for cover in orphan_covers {
            if let Err(e) = std::fs::remove_file(&cover) {
                log::debug!("could not remove cover {cover}: {e}");
            }
        }
    }
    if version < 9 {
        let tx = conn.unchecked_transaction()?;
        tx.execute_batch(SCHEMA_V9)?;
        tx.pragma_update(None, "user_version", 9)?;
        tx.commit()?;
    }
    if version < 10 {
        let tx = conn.unchecked_transaction()?;
        tx.execute_batch(SCHEMA_V10)?;
        tx.pragma_update(None, "user_version", 10)?;
        tx.commit()?;
    }
    if version < 11 {
        // Artist splitting changed ("A, B & C" is three artists unless it is
        // a known band): split every track's artists again.
        let tx = conn.unchecked_transaction()?;
        backfill_track_artists(&tx)?;
        tx.pragma_update(None, "user_version", 11)?;
        tx.commit()?;
    }
    if version < 12 {
        // When each song was added to its playlist ("Date added"). Older
        // entries get the playlist's creation time: the best guess there is.
        let tx = conn.unchecked_transaction()?;
        let has_column: bool = tx.query_row(
            "SELECT COUNT(*) > 0 FROM pragma_table_info('playlist_tracks') WHERE name = 'added_at'",
            [],
            |r| r.get(0),
        )?;
        if !has_column {
            tx.execute_batch("ALTER TABLE playlist_tracks ADD COLUMN added_at INTEGER;")?;
        }
        tx.execute(
            "UPDATE playlist_tracks SET added_at =
                 (SELECT created_at FROM playlists p WHERE p.id = playlist_tracks.playlist_id)
             WHERE added_at IS NULL",
            [],
        )?;
        tx.pragma_update(None, "user_version", 12)?;
        tx.commit()?;
    }
    if version < 13 {
        // Sync tables, and a stable identity for every listening-history
        // row. Written so a half-applied or repeated run is harmless.
        let tx = conn.unchecked_transaction()?;
        tx.execute_batch(SCHEMA_V13)?;
        let has_uid: bool = tx.query_row(
            "SELECT COUNT(*) > 0 FROM pragma_table_info('listen_events') WHERE name = 'uid'",
            [],
            |r| r.get(0),
        )?;
        if !has_uid {
            tx.execute_batch("ALTER TABLE listen_events ADD COLUMN uid TEXT;")?;
        }
        // SQLite's randomblob() draws from its own CSPRNG seeded by the OS,
        // so no extra crate is needed for 128-bit ids.
        tx.execute(
            "UPDATE listen_events SET uid = lower(hex(randomblob(16))) WHERE uid IS NULL",
            [],
        )?;
        tx.execute_batch(
            "CREATE UNIQUE INDEX IF NOT EXISTS listen_events_uid ON listen_events(uid);",
        )?;
        tx.pragma_update(None, "user_version", 13)?;
        tx.commit()?;
    }
    if version < 14 {
        conn.pragma_update(None, "foreign_keys", false)?;
        let res = migrate_v14(conn, first_profile_name);
        conn.pragma_update(None, "foreign_keys", true)?;
        res?;
    }
    if version < 15 {
        conn.pragma_update(None, "foreign_keys", false)?;
        let res = migrate_v15(conn);
        conn.pragma_update(None, "foreign_keys", true)?;
        res?;
    }
    if version < 16 {
        migrate_v16(conn)?;
    }
    if version < 17 {
        migrate_v17(conn)?;
    }
    if version < 18 {
        migrate_v18(conn)?;
    }
    if version < 19 {
        migrate_v19(conn)?;
    }
    if version < 20 {
        migrate_v20(conn)?;
    }
    if version < 21 {
        migrate_v21(conn)?;
    }
    if version < 22 {
        migrate_v22(conn)?;
    }
    if version < 23 {
        migrate_v23(conn)?;
    }
    if version < 24 {
        migrate_v24(conn)?;
    }
    if version < 25 {
        migrate_v25(conn)?;
    }
    // Indexes of the profile-scoped queries lead with `profile_id`.
    conn.execute_batch(
        "CREATE INDEX IF NOT EXISTS idx_tracks_genre_norm ON tracks(LOWER(TRIM(genre)));
         CREATE INDEX IF NOT EXISTS idx_tracks_album_added ON tracks(album_id, added_at DESC);
         CREATE INDEX IF NOT EXISTS favorites_added ON favorites(profile_id, added_at DESC);
         CREATE INDEX IF NOT EXISTS playlists_profile ON playlists(profile_id, name COLLATE NOCASE);
         CREATE INDEX IF NOT EXISTS listen_events_profile_started ON listen_events(profile_id, started_at);
         CREATE INDEX IF NOT EXISTS listen_events_profile_artist ON listen_events(profile_id, artist COLLATE NOCASE, started_at);
         CREATE INDEX IF NOT EXISTS listen_events_profile_track ON listen_events(profile_id, track_id, completed, listened_ms);
         CREATE INDEX IF NOT EXISTS listen_events_profile_path ON listen_events(profile_id, path, completed, listened_ms) WHERE track_id IS NULL;
         CREATE INDEX IF NOT EXISTS tracks_title_artist ON tracks(title, artist, id);
         CREATE INDEX IF NOT EXISTS tracks_title_desc ON tracks(title DESC, artist, id);
         CREATE INDEX IF NOT EXISTS tracks_duration_asc ON tracks((duration_ms IS NULL), duration_ms, title, id);
         CREATE INDEX IF NOT EXISTS tracks_duration_desc ON tracks((duration_ms IS NULL), duration_ms DESC, title, id);
         CREATE INDEX IF NOT EXISTS listen_events_profile_artist_plays ON listen_events(profile_id, artist COLLATE NOCASE, listened_ms, completed);
         CREATE INDEX IF NOT EXISTS listen_events_profile_stats ON listen_events(profile_id, started_at, track_id, listened_ms, completed, skipped, title, artist, album, genre);",
    )?;
    Ok(())
}

fn now_secs() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

/// The year shown for an album: the most common track year, the latest one
/// on a tie (a compilation's tracks all differ; its release is the latest).
/// Tracks without a year are ignored.
pub fn pick_album_year(years: impl IntoIterator<Item = Option<i64>>) -> Option<i64> {
    let mut counts: HashMap<i64, usize> = HashMap::new();
    for y in years.into_iter().flatten() {
        *counts.entry(y).or_default() += 1;
    }
    counts
        .into_iter()
        .max_by_key(|&(year, n)| (n, year))
        .map(|(year, _)| year)
}

/// A track with its current album, as needed to re-derive album groups.
struct GroupedTrack {
    track_id: i64,
    path: String,
    year: Option<i64>,
    album_id: i64,
    title: String,
    album_artist: String,
    album_year: Option<i64>,
    cover: Option<String>,
}

const GROUPED_TRACK_SELECT: &str = "SELECT t.id, t.path, t.year, a.id, a.title,
        a.album_artist, a.year, a.cover
     FROM tracks t JOIN albums a ON a.id = t.album_id";

fn grouped_track(r: &Row<'_>) -> rusqlite::Result<GroupedTrack> {
    Ok(GroupedTrack {
        track_id: r.get(0)?,
        path: r.get(1)?,
        year: r.get(2)?,
        album_id: r.get(3)?,
        title: r.get(4)?,
        album_artist: r.get(5)?,
        album_year: r.get(6)?,
        cover: r.get(7)?,
    })
}

/// Re-derives the albums of the tracks directly inside `dirs`. An album is
/// one (folder, album title, album artist) group; its year comes from
/// [`pick_album_year`], so a track's own year never splits it off. Groups in
/// different folders that end up with the same title, artist and year share
/// one album (e.g. `CD1`/`CD2` folders). Albums left empty are not deleted
/// here; call [`delete_empty_albums`] afterwards.
pub fn regroup_albums_in_dirs(conn: &Connection, dirs: &HashSet<PathBuf>) -> Result<()> {
    let mut st = conn.prepare_cached(&format!(
        "{GROUPED_TRACK_SELECT} WHERE t.path >= ?1 AND t.path < ?2"
    ))?;
    let mut rows = Vec::new();
    for dir in dirs {
        let lower = dir.to_string_lossy().into_owned();
        // Every path that starts with `lower`; the filter below keeps only
        // the files directly inside `dir`.
        let upper = format!("{lower}\u{10FFFF}");
        for row in st.query_map([&lower, &upper], grouped_track)? {
            let row = row?;
            if Path::new(&row.path).parent() == Some(dir.as_path()) {
                rows.push(row);
            }
        }
    }
    apply_regroup(conn, rows)
}

fn regroup_all_albums(conn: &Connection) -> Result<()> {
    let mut st = conn.prepare(GROUPED_TRACK_SELECT)?;
    let rows = st
        .query_map([], grouped_track)?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    apply_regroup(conn, rows)
}

fn apply_regroup(conn: &Connection, rows: Vec<GroupedTrack>) -> Result<()> {
    let mut groups: HashMap<(PathBuf, String, String), Vec<GroupedTrack>> = HashMap::new();
    for row in rows {
        let dir = Path::new(&row.path)
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_default();
        let key = (
            dir,
            row.title.to_lowercase(),
            row.album_artist.to_lowercase(),
        );
        groups.entry(key).or_default().push(row);
    }
    let mut upsert = conn.prepare_cached(
        "INSERT INTO albums(title, album_artist, year, cover) VALUES (?1, ?2, ?3, ?4)
         ON CONFLICT(title, album_artist, COALESCE(year, -1)) DO UPDATE SET
            cover = CASE
                WHEN cover IS NOT NULL AND (cover LIKE '%/custom_%' OR cover LIKE '%\\custom_%') THEN cover
                WHEN excluded.cover IS NOT NULL AND (excluded.cover LIKE '%/custom_%' OR excluded.cover LIKE '%\\custom_%') THEN excluded.cover
                ELSE COALESCE(cover, excluded.cover)
            END
         RETURNING id",
    )?;
    let mut move_track = conn.prepare_cached("UPDATE tracks SET album_id = ?1 WHERE id = ?2")?;
    for members in groups.values() {
        let year = pick_album_year(members.iter().map(|m| m.year));
        let first = &members[0];
        let settled = members
            .iter()
            .all(|m| m.album_id == first.album_id && m.album_year == year);
        if settled {
            continue;
        }
        let cover = members
            .iter()
            .filter(|m| m.cover.as_deref().is_some_and(is_custom_album_cover_path))
            .chain(members.iter().filter(|m| m.album_year == year))
            .chain(members.iter())
            .find_map(|m| m.cover.clone());
        let target: i64 = upsert.query_row(
            rusqlite::params![first.title, first.album_artist, year, cover],
            |r| r.get(0),
        )?;
        for m in members.iter().filter(|m| m.album_id != target) {
            move_track.execute([target, m.track_id])?;
        }
    }
    Ok(())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SortOrder {
    Artist,
    Title,
    Album,
    Added,
    Duration,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SortDir {
    Asc,
    Desc,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SortSpec {
    pub order: SortOrder,
    pub dir: SortDir,
}

impl SortOrder {
    /// Unknown names fall back to the default (`Artist`).
    pub fn parse(s: &str) -> Self {
        match s {
            "title" => Self::Title,
            "album" => Self::Album,
            "added" => Self::Added,
            "duration" => Self::Duration,
            _ => Self::Artist,
        }
    }

    pub fn default_dir(self) -> SortDir {
        match self {
            Self::Added => SortDir::Desc,
            _ => SortDir::Asc,
        }
    }
}

impl SortDir {
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "asc" => Some(Self::Asc),
            "desc" => Some(Self::Desc),
            _ => None,
        }
    }
}

impl SortSpec {
    pub fn new(order: SortOrder, dir: SortDir) -> Self {
        Self { order, dir }
    }

    pub fn parse(sort: &str, dir: Option<&str>) -> Self {
        let order = SortOrder::parse(sort);
        let dir = dir
            .and_then(SortDir::parse)
            .unwrap_or_else(|| order.default_dir());
        Self { order, dir }
    }

    fn order_by(self) -> &'static str {
        // Text columns sort A to Z (`neoalpha`, see `library::alpha`).
        match (self.order, self.dir) {
            (SortOrder::Artist, SortDir::Asc) => {
                "t.artist COLLATE neoalpha, a.title COLLATE neoalpha, a.year, a.id, t.disc_no, t.track_no, t.title COLLATE neoalpha, t.id"
            }
            (SortOrder::Artist, SortDir::Desc) => {
                "t.artist COLLATE neoalpha DESC, a.title COLLATE neoalpha, a.year, a.id, t.disc_no, t.track_no, t.title COLLATE neoalpha, t.id"
            }
            (SortOrder::Title, SortDir::Asc) => {
                "t.title COLLATE neoalpha, t.artist COLLATE neoalpha, t.id"
            }
            (SortOrder::Title, SortDir::Desc) => {
                "t.title COLLATE neoalpha DESC, t.artist COLLATE neoalpha, t.id"
            }
            (SortOrder::Album, SortDir::Asc) => {
                "a.title COLLATE neoalpha, a.album_artist COLLATE neoalpha, a.year, a.id, t.disc_no, t.track_no, t.title COLLATE neoalpha, t.id"
            }
            (SortOrder::Album, SortDir::Desc) => {
                "a.title COLLATE neoalpha DESC, a.album_artist COLLATE neoalpha DESC, a.year DESC, a.id DESC, t.disc_no, t.track_no, t.title COLLATE neoalpha, t.id"
            }
            (SortOrder::Added, SortDir::Asc) => "t.added_at ASC, t.id ASC",
            (SortOrder::Added, SortDir::Desc) => "t.added_at DESC, t.id",
            (SortOrder::Duration, SortDir::Asc) => {
                "t.duration_ms IS NULL, t.duration_ms ASC, t.title COLLATE neoalpha, t.id"
            }
            (SortOrder::Duration, SortDir::Desc) => {
                "t.duration_ms IS NULL, t.duration_ms DESC, t.title COLLATE neoalpha, t.id"
            }
        }
    }
}

impl From<SortOrder> for SortSpec {
    fn from(order: SortOrder) -> Self {
        Self {
            order,
            dir: order.default_dir(),
        }
    }
}

pub fn folders(conn: &Connection) -> Result<Vec<FolderInfo>> {
    let mut st = conn.prepare("SELECT id, path FROM folders ORDER BY id")?;
    let rows = st.query_map([], |r| {
        Ok(FolderInfo {
            id: r.get(0)?,
            path: r.get(1)?,
        })
    })?;
    Ok(rows.collect::<std::result::Result<_, _>>()?)
}

pub fn add_folder(conn: &Connection, path: &str) -> Result<i64> {
    conn.execute(
        "INSERT INTO folders(path) VALUES (?1) ON CONFLICT(path) DO NOTHING",
        [path],
    )?;
    Ok(
        conn.query_row("SELECT id FROM folders WHERE path = ?1", [path], |r| {
            r.get(0)
        })?,
    )
}

/// Deletes a folder (tracks cascade) and returns cover files of albums that
/// became empty; the caller deletes the files.
pub fn remove_folder(conn: &mut Connection, id: i64) -> Result<Vec<String>> {
    let tx = conn.transaction()?;
    tx.execute("DELETE FROM folders WHERE id = ?1", [id])?;
    let covers = delete_empty_albums(&tx)?;
    tx.commit()?;
    Ok(covers)
}

/// Deletes albums without tracks; returns their cover paths (excluding any
/// still referenced by another non-empty album).
pub fn delete_empty_albums(conn: &Connection) -> Result<Vec<String>> {
    let mut st = conn.prepare(
        "SELECT DISTINCT cover FROM albums WHERE cover IS NOT NULL
         AND NOT EXISTS (SELECT 1 FROM tracks WHERE album_id = albums.id)
         AND NOT EXISTS (
             SELECT 1 FROM albums other
             WHERE other.cover = albums.cover
               AND EXISTS (SELECT 1 FROM tracks WHERE album_id = other.id)
         )",
    )?;
    let covers = st
        .query_map([], |r| r.get::<_, String>(0))?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    conn.execute(
        "DELETE FROM albums WHERE NOT EXISTS (SELECT 1 FROM tracks WHERE album_id = albums.id)",
        [],
    )?;
    Ok(covers)
}

pub fn counts(conn: &Connection) -> Result<(u64, u64)> {
    let tracks: i64 = conn.query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get(0))?;
    let albums: i64 = conn.query_row("SELECT COUNT(*) FROM albums", [], |r| r.get(0))?;
    Ok((tracks as u64, albums as u64))
}

/// Track columns, then `plays`: this profile's listens that count as a play
/// (finished or at least 15 s, same rule as `PLAY_EXPR`), matched by track
/// id or path. The profile id is a number, so it is written into the SQL.
fn track_columns(profile: ProfileId) -> String {
    let p = profile.0;
    format!(
        "SELECT t.id, t.title, t.artist, COALESCE(a.title, ''), t.album_id,
        t.track_no, t.disc_no, t.year, t.duration_ms, t.path, a.cover,
        ((SELECT COUNT(*) FROM listen_events le
           WHERE le.profile_id = {p} AND le.track_id = t.id
             AND (le.completed = 1 OR le.listened_ms >= 15000))
         + (SELECT COUNT(*) FROM listen_events le
           WHERE le.profile_id = {p} AND le.track_id IS NULL AND le.path = t.path
             AND (le.completed = 1 OR le.listened_ms >= 15000))) AS plays"
    )
}

fn track_select(profile: ProfileId) -> String {
    format!(
        "{} FROM tracks t LEFT JOIN albums a ON a.id = t.album_id",
        track_columns(profile)
    )
}

/// Playlist entries: the track columns plus when it was added.
fn playlist_track_select(profile: ProfileId) -> String {
    format!(
        "{}, pt.added_at AS entry_added_at
     FROM playlist_tracks pt JOIN tracks t ON t.id = pt.track_id
     LEFT JOIN albums a ON a.id = t.album_id",
        track_columns(profile)
    )
}

fn opt_u32(v: Option<i64>) -> Option<u32> {
    v.and_then(|n| u32::try_from(n).ok())
}

fn track_row(r: &Row<'_>) -> rusqlite::Result<TrackRow> {
    Ok(TrackRow {
        id: r.get(0)?,
        title: r.get(1)?,
        artist: r.get(2)?,
        album: r.get(3)?,
        album_id: r.get(4)?,
        track_no: opt_u32(r.get(5)?),
        disc_no: opt_u32(r.get(6)?),
        year: r
            .get::<_, Option<i64>>(7)?
            .and_then(|n| i32::try_from(n).ok()),
        duration_ms: r
            .get::<_, Option<i64>>(8)?
            .and_then(|n| u64::try_from(n).ok()),
        path: r.get(9)?,
        cover: r.get(10)?,
        added_to_playlist: r
            .as_ref()
            .column_index("entry_added_at")
            .ok()
            .and_then(|i| r.get::<_, Option<i64>>(i).ok().flatten()),
        // Only queries that select a `plays` column have it.
        plays: r
            .as_ref()
            .column_index("plays")
            .ok()
            .and_then(|i| r.get::<_, Option<i64>>(i).ok().flatten())
            .and_then(|n| u32::try_from(n).ok())
            .unwrap_or(0),
    })
}

struct Filter {
    where_sql: String,
    params: Vec<String>,
}

fn escape_like(input: &str) -> String {
    input
        .replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_")
}

fn build_filter(query: &str, clause_for_param: impl Fn(usize) -> String) -> Filter {
    let params: Vec<String> = query
        .split_whitespace()
        .take(8)
        .map(|tok| format!("%{}%", escape_like(&fold_search_text(tok))))
        .collect();
    if params.is_empty() {
        return Filter {
            where_sql: String::new(),
            params,
        };
    }
    let parts: Vec<String> = (1..=params.len()).map(clause_for_param).collect();
    Filter {
        where_sql: format!("WHERE {}", parts.join(" AND ")),
        params,
    }
}

fn track_filter(query: &str) -> Filter {
    let mut f = build_filter(query, |i| {
        format!(
            "(neofold(t.title) LIKE ?{i} ESCAPE '\\' OR neofold(t.artist) LIKE ?{i} ESCAPE '\\' \
             OR neofold(COALESCE(a.title, '')) LIKE ?{i} ESCAPE '\\')"
        )
    });
    if f.where_sql.is_empty() {
        f.where_sql = "WHERE COALESCE(t.hidden, 0) = 0".to_owned();
    } else {
        f.where_sql = format!("{} AND COALESCE(t.hidden, 0) = 0", f.where_sql);
    }
    f
}

fn album_filter(query: &str) -> Filter {
    build_filter(query, |i| {
        format!(
            "(neofold(a.title) LIKE ?{i} ESCAPE '\\' OR neofold(a.album_artist) LIKE ?{i} ESCAPE '\\' \
             OR EXISTS (SELECT 1 FROM tracks t WHERE t.album_id = a.id \
             AND COALESCE(t.hidden, 0) = 0 \
             AND (neofold(t.title) LIKE ?{i} ESCAPE '\\' OR neofold(t.artist) LIKE ?{i} ESCAPE '\\')))"
        )
    })
}

pub fn tracks_page(
    conn: &Connection,
    profile: ProfileId,
    offset: u64,
    limit: u64,
    sort: impl Into<SortSpec>,
) -> Result<Vec<TrackRow>> {
    Ok(search_tracks_page(conn, profile, offset, limit, sort, "")?.items)
}

fn query_page<T>(
    conn: &Connection,
    count_sql: &str,
    page_sql: &str,
    filter_params: Vec<String>,
    offset: u64,
    limit: u64,
    mapper: impl FnMut(&Row<'_>) -> rusqlite::Result<T>,
) -> Result<Page<T>> {
    let mut values: Vec<Value> = filter_params.into_iter().map(Value::Text).collect();
    let total: i64 = conn.query_row(count_sql, params_from_iter(values.iter()), |r| r.get(0))?;
    values.push(Value::Integer(limit as i64));
    values.push(Value::Integer(offset as i64));
    let mut st = conn.prepare(page_sql)?;
    let rows = st.query_map(params_from_iter(values.iter()), mapper)?;
    Ok(Page {
        total: total.max(0) as u64,
        items: rows.collect::<std::result::Result<_, _>>()?,
    })
}

pub fn search_tracks_page(
    conn: &Connection,
    profile: ProfileId,
    offset: u64,
    limit: u64,
    sort: impl Into<SortSpec>,
    query: &str,
) -> Result<Page<TrackRow>> {
    let sort = sort.into();
    let f = track_filter(query);
    let n = f.params.len();
    let count_sql = format!(
        "SELECT COUNT(*) FROM tracks t LEFT JOIN albums a ON a.id = t.album_id {}",
        f.where_sql
    );
    // Pick the page's ids first (sort and OFFSET on minimal columns), then
    // load the rows and their play counts for those ids only; the outer
    // ORDER BY re-sorts just the page.
    let cols = track_columns(profile);
    let order = sort.order_by();
    let page_sql = format!(
        "{cols}
         FROM (SELECT t.id AS id
               FROM tracks t LEFT JOIN albums a ON a.id = t.album_id
               {} ORDER BY {order} LIMIT ?{} OFFSET ?{}) p
         JOIN tracks t ON t.id = p.id
         LEFT JOIN albums a ON a.id = t.album_id
         ORDER BY {order}",
        f.where_sql,
        n + 1,
        n + 2
    );
    if f.params.is_empty()
        && offset >= DEEP_PAGE_OFFSET
        && sort.order == SortOrder::Artist
        && let Some(items) = deep_artist_page(conn, profile, offset, limit, sort.dir)?
    {
        let total: i64 = conn.query_row(&count_sql, [], |r| r.get(0))?;
        return Ok(Page {
            total: total.max(0) as u64,
            items,
        });
    }
    query_page(
        conn, &count_sql, &page_sql, f.params, offset, limit, track_row,
    )
}

/// From this offset on, an unfiltered artist-sorted page skips the sort of
/// the whole library (see `deep_artist_page`).
const DEEP_PAGE_OFFSET: u64 = if cfg!(test) { 20 } else { 1_000 };

/// A deep page of the artist-sorted song list without sorting every track:
/// the artist at `offset` and the number of tracks before that artist come
/// from the `(artist, title)` index, so only the tracks from that artist on
/// are sorted, with the offset reduced by the tracks skipped. Same rows in
/// the same order as the plain query; `None` when the offset is past the end.
fn deep_artist_page(
    conn: &Connection,
    profile: ProfileId,
    offset: u64,
    limit: u64,
    dir: SortDir,
) -> Result<Option<Vec<TrackRow>>> {
    let (cmp, dir_sql) = match dir {
        SortDir::Asc => (">=", ""),
        SortDir::Desc => ("<=", " DESC"),
    };
    let Some(boundary): Option<String> = conn
        .query_row(
            &format!(
                "SELECT artist FROM tracks ORDER BY artist COLLATE neoalpha{dir_sql} LIMIT 1 OFFSET ?1"
            ),
            [offset as i64],
            |r| r.get(0),
        )
        .optional()?
    else {
        return Ok(None);
    };
    let before_cmp = if dir == SortDir::Asc { "<" } else { ">" };
    let before: i64 = conn.query_row(
        &format!("SELECT COUNT(*) FROM tracks WHERE artist COLLATE neoalpha {before_cmp} ?1"),
        [&boundary],
        |r| r.get(0),
    )?;
    let cols = track_columns(profile);
    let order = SortSpec::new(SortOrder::Artist, dir).order_by();
    let mut st = conn.prepare(&format!(
        "{cols}
         FROM (SELECT t.id AS id
               FROM tracks t LEFT JOIN albums a ON a.id = t.album_id
               WHERE t.artist COLLATE neoalpha {cmp} ?1 ORDER BY {order} LIMIT ?2 OFFSET ?3) p
         JOIN tracks t ON t.id = p.id
         LEFT JOIN albums a ON a.id = t.album_id
         ORDER BY {order}"
    ))?;
    let rows = st.query_map(
        rusqlite::params![&boundary, limit as i64, offset as i64 - before],
        track_row,
    )?;
    Ok(Some(rows.collect::<std::result::Result<_, _>>()?))
}

/// Row → queue track (path, title, artist) for the three-column selects below.
fn queue_track(r: &rusqlite::Row<'_>) -> rusqlite::Result<Track> {
    Ok(Track {
        path: PathBuf::from(r.get::<_, String>(0)?),
        title: Some(r.get(1)?),
        artist: Some(r.get(2)?),
        keep_on_restore: false,
    })
}

pub fn all_tracks(conn: &Connection, sort: impl Into<SortSpec>) -> Result<Vec<Track>> {
    matching_tracks(conn, sort, "")
}

pub fn matching_tracks(
    conn: &Connection,
    sort: impl Into<SortSpec>,
    query: &str,
) -> Result<Vec<Track>> {
    let sort = sort.into();
    let f = track_filter(query);
    let sql = format!(
        "SELECT t.path, t.title, t.artist FROM tracks t \
         LEFT JOIN albums a ON a.id = t.album_id {} ORDER BY {}",
        f.where_sql,
        sort.order_by()
    );
    let values: Vec<Value> = f.params.into_iter().map(Value::Text).collect();
    let mut st = conn.prepare(&sql)?;
    let rows = st.query_map(params_from_iter(values.iter()), queue_track)?;
    Ok(rows.collect::<std::result::Result<_, _>>()?)
}

const ALBUM_SELECT: &str = "SELECT a.id, a.title, a.album_artist, a.year,
        (SELECT COUNT(*) FROM tracks WHERE album_id = a.id), a.cover
     FROM albums a";

fn album_row(r: &Row<'_>) -> rusqlite::Result<AlbumRow> {
    Ok(AlbumRow {
        id: r.get(0)?,
        title: r.get(1)?,
        album_artist: r.get(2)?,
        year: r
            .get::<_, Option<i64>>(3)?
            .and_then(|n| i32::try_from(n).ok()),
        track_count: r.get::<_, i64>(4)?.try_into().unwrap_or(u32::MAX),
        cover: r.get(5)?,
    })
}

pub fn albums_page(conn: &Connection, offset: u64, limit: u64) -> Result<Vec<AlbumRow>> {
    Ok(search_albums_page(conn, offset, limit, "")?.items)
}

pub fn search_albums_page(
    conn: &Connection,
    offset: u64,
    limit: u64,
    query: &str,
) -> Result<Page<AlbumRow>> {
    let f = album_filter(query);
    let n = f.params.len();
    let count_sql = format!("SELECT COUNT(*) FROM albums a {}", f.where_sql);
    let trimmed = query.trim();
    if trimmed.is_empty() {
        let page_sql = format!(
            "{ALBUM_SELECT} {} ORDER BY a.title COLLATE neoalpha, a.album_artist, a.year, a.id LIMIT ?{} OFFSET ?{}",
            f.where_sql,
            n + 1,
            n + 2
        );
        return query_page(
            conn, &count_sql, &page_sql, f.params, offset, limit, album_row,
        );
    }

    let folded = fold_search_text(trimmed);
    let escaped = escape_like(&folded);
    let exact_idx = n + 1;
    let prefix_idx = n + 2;
    let sub_idx = n + 3;
    let limit_idx = n + 4;
    let offset_idx = n + 5;
    let page_sql = format!(
        "{ALBUM_SELECT} {} \
         ORDER BY CASE \
             WHEN neofold(a.title) = ?{exact_idx} THEN 0 \
             WHEN neofold(a.title) LIKE ?{prefix_idx} ESCAPE '\\' THEN 1 \
             WHEN neofold(a.title) LIKE ?{sub_idx} ESCAPE '\\' THEN 2 \
             WHEN neofold(a.album_artist) LIKE ?{sub_idx} ESCAPE '\\' THEN 3 \
             ELSE 4 \
         END, a.title COLLATE neoalpha, a.album_artist, a.year, a.id \
         LIMIT ?{limit_idx} OFFSET ?{offset_idx}",
        f.where_sql
    );

    let count_values: Vec<Value> = f.params.iter().cloned().map(Value::Text).collect();
    let total: i64 = conn.query_row(&count_sql, params_from_iter(count_values.iter()), |r| {
        r.get(0)
    })?;

    let mut page_values: Vec<Value> = f.params.into_iter().map(Value::Text).collect();
    page_values.push(Value::Text(folded));
    page_values.push(Value::Text(format!("{escaped}%")));
    page_values.push(Value::Text(format!("%{escaped}%")));
    page_values.push(Value::Integer(limit as i64));
    page_values.push(Value::Integer(offset as i64));
    let mut st = conn.prepare(&page_sql)?;
    let rows = st.query_map(params_from_iter(page_values.iter()), album_row)?;
    let items = rows.collect::<std::result::Result<_, _>>()?;
    Ok(Page {
        total: total.max(0) as u64,
        items,
    })
}

/// Returns local autocomplete suggestions from artists, albums, tracks and
/// playlists using diacritic/Turkish-aware `neofold()` matching.
/// Prefix matches rank before substring matches; exact query matches are
/// omitted and results are deduplicated by folded text.
pub fn search_suggestions(conn: &Connection, query: &str, limit: usize) -> Result<Vec<String>> {
    let trimmed = query.trim();
    if trimmed.chars().count() < 2 || limit == 0 {
        return Ok(Vec::new());
    }
    let folded = fold_search_text(trimmed);
    if folded.is_empty() {
        return Ok(Vec::new());
    }
    let escaped = escape_like(&folded);
    let prefix = format!("{escaped}%");
    let sub = format!("%{escaped}%");
    let fetch_cap = (limit.saturating_mul(4)).max(16) as i64;

    let sql = "
        SELECT label FROM (
            SELECT label, MIN(rank) AS best_rank, MIN(kind) AS best_kind
            FROM (
                SELECT ta.artist AS label,
                       CASE WHEN neofold(ta.artist) LIKE ?1 ESCAPE '\\' THEN 0 ELSE 1 END AS rank,
                       0 AS kind
                FROM track_artists ta
                WHERE neofold(ta.artist) LIKE ?2 ESCAPE '\\'
                  AND neofold(ta.artist) <> ?3
                UNION ALL
                SELECT a.title AS label,
                       CASE WHEN neofold(a.title) LIKE ?1 ESCAPE '\\' THEN 0 ELSE 1 END AS rank,
                       1 AS kind
                FROM albums a
                WHERE neofold(a.title) LIKE ?2 ESCAPE '\\'
                  AND neofold(a.title) <> ?3
                UNION ALL
                SELECT t.title AS label,
                       CASE WHEN neofold(t.title) LIKE ?1 ESCAPE '\\' THEN 0 ELSE 1 END AS rank,
                       2 AS kind
                FROM tracks t
                WHERE neofold(t.title) LIKE ?2 ESCAPE '\\'
                  AND neofold(t.title) <> ?3
                UNION ALL
                SELECT p.name AS label,
                       CASE WHEN neofold(p.name) LIKE ?1 ESCAPE '\\' THEN 0 ELSE 1 END AS rank,
                       3 AS kind
                FROM playlists p
                WHERE neofold(p.name) LIKE ?2 ESCAPE '\\'
                  AND neofold(p.name) <> ?3
            )
            GROUP BY neofold(label)
        )
        ORDER BY best_rank, best_kind, label COLLATE neoalpha
        LIMIT ?4
    ";

    let mut st = conn.prepare(sql)?;
    let rows = st.query_map(rusqlite::params![prefix, sub, folded, fetch_cap], |r| {
        r.get::<_, String>(0)
    })?;
    let mut seen = std::collections::HashSet::new();
    let mut out = Vec::with_capacity(limit);
    for row in rows {
        let label = row?;
        let t = label.trim();
        if t.is_empty() {
            continue;
        }
        let key = fold_search_text(t);
        if key == folded || !seen.insert(key) {
            continue;
        }
        out.push(t.to_owned());
        if out.len() >= limit {
            break;
        }
    }
    Ok(out)
}

const ALBUM_TRACK_ORDER: &str = "t.disc_no, t.track_no, t.title, t.id";

pub fn album_info(conn: &Connection, album_id: i64) -> Result<Option<AlbumRow>> {
    Ok(conn
        .query_row(
            &format!("{ALBUM_SELECT} WHERE a.id = ?1"),
            [album_id],
            album_row,
        )
        .optional()?)
}

pub fn album_detail(conn: &Connection, profile: ProfileId, album_id: i64) -> Result<AlbumDetail> {
    let album = album_info(conn, album_id)?
        .ok_or_else(|| super::LibraryError::Other(format!("album {album_id} not found")))?;
    let ts = track_select(profile);
    let mut st = conn.prepare(&format!(
        "{ts} WHERE t.album_id = ?1 ORDER BY {ALBUM_TRACK_ORDER}"
    ))?;
    let tracks = st
        .query_map([album_id], track_row)?
        .collect::<std::result::Result<_, _>>()?;
    Ok(AlbumDetail { album, tracks })
}

pub fn album_tracks(conn: &Connection, album_id: i64) -> Result<Vec<Track>> {
    let mut st = conn.prepare(&format!(
        "SELECT t.path, t.title, t.artist FROM tracks t WHERE t.album_id = ?1 ORDER BY {ALBUM_TRACK_ORDER}"
    ))?;
    let rows = st.query_map([album_id], queue_track)?;
    Ok(rows.collect::<std::result::Result<_, _>>()?)
}

/// Cover file of the album a track belongs to, if any.
pub fn track_cover_by_path(conn: &Connection, path: &str) -> Result<Option<String>> {
    conn.query_row(
        "SELECT a.cover FROM tracks t JOIN albums a ON a.id = t.album_id
         WHERE t.path = ?1",
        [path],
        |r| r.get::<_, Option<String>>(0),
    )
    .optional()
    .map(Option::flatten)
    .map_err(Into::into)
}

#[derive(Debug, Clone)]
pub struct TrackLyricsMeta {
    pub path: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_seconds: Option<f64>,
}

pub fn all_tracks_lyrics_meta(conn: &Connection) -> Result<Vec<TrackLyricsMeta>> {
    let mut st = conn.prepare(
        "SELECT t.path, t.title, t.artist, COALESCE(a.title, ''), t.duration_ms
         FROM tracks t
         LEFT JOIN albums a ON a.id = t.album_id
         ORDER BY t.id",
    )?;
    let rows = st.query_map([], |r| {
        let duration_ms: Option<i64> = r.get(4)?;
        Ok(TrackLyricsMeta {
            path: r.get(0)?,
            title: r.get(1)?,
            artist: r.get(2)?,
            album: r.get(3)?,
            duration_seconds: duration_ms.map(|ms| ms as f64 / 1000.0),
        })
    })?;
    Ok(rows.collect::<std::result::Result<_, _>>()?)
}

pub fn track_meta_by_path(conn: &Connection, path: &str) -> Result<Option<TrackMeta>> {
    conn.query_row(
        "SELECT t.title, t.artist, COALESCE(a.title, ''), t.duration_ms
         FROM tracks t LEFT JOIN albums a ON a.id = t.album_id
         WHERE t.path = ?1",
        [path],
        |r| {
            Ok(TrackMeta {
                title: r.get(0)?,
                artist: r.get(1)?,
                album: r.get(2)?,
                duration_ms: r
                    .get::<_, Option<i64>>(3)?
                    .and_then(|n| u64::try_from(n).ok()),
            })
        },
    )
    .optional()
    .map_err(Into::into)
}

// ---------------------------------------------------------------------
// Playlists
//
// Entries are ordered by `position`. Positions can have gaps (a track that
// disappears in a rescan cascades its entries away), so the public API
// addresses entries by their *index* in that order, and every edit rewrites
// the playlist compactly (0..n).
// ---------------------------------------------------------------------

fn playlist_not_found(id: i64) -> super::LibraryError {
    super::LibraryError::Other(format!("playlist {id} not found"))
}

fn clean_name(name: &str) -> Result<&str> {
    let name = name.trim();
    if name.is_empty() {
        return Err(super::LibraryError::Other(
            "playlist name must not be empty".into(),
        ));
    }
    Ok(name)
}

fn ensure_playlist(conn: &Connection, profile: ProfileId, id: i64) -> Result<()> {
    let found: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM playlists WHERE id = ?1 AND profile_id = ?2)",
        rusqlite::params![id, profile.0],
        |r| r.get(0),
    )?;
    if found {
        Ok(())
    } else {
        Err(playlist_not_found(id))
    }
}

fn playlist_album_covers(conn: &Connection, id: i64) -> Result<Vec<String>> {
    let mut st = conn.prepare_cached(
        "SELECT a.cover
         FROM playlist_tracks pt
         JOIN tracks t ON t.id = pt.track_id
         JOIN albums a ON a.id = t.album_id
         WHERE pt.playlist_id = ?1 AND a.cover IS NOT NULL AND a.cover != ''
         GROUP BY a.id
         ORDER BY MIN(pt.position)
         LIMIT 4",
    )?;
    let rows = st.query_map([id], |r| r.get::<_, String>(0))?;
    Ok(rows.collect::<std::result::Result<_, _>>()?)
}

pub fn playlist_info(conn: &Connection, profile: ProfileId, id: i64) -> Result<PlaylistInfo> {
    let mut info = conn
        .query_row(
            "SELECT p.id, p.name,
                    (SELECT COUNT(*) FROM playlist_tracks WHERE playlist_id = p.id),
                    p.cover
             FROM playlists p WHERE p.id = ?1 AND p.profile_id = ?2",
            rusqlite::params![id, profile.0],
            |r| {
                Ok(PlaylistInfo {
                    id: r.get(0)?,
                    name: r.get(1)?,
                    track_count: r.get::<_, i64>(2)?.try_into().unwrap_or(u32::MAX),
                    cover: r.get(3)?,
                    album_covers: Vec::new(),
                })
            },
        )
        .optional()?
        .ok_or_else(|| playlist_not_found(id))?;
    info.album_covers = playlist_album_covers(conn, info.id)?;
    Ok(info)
}

pub fn playlists(conn: &Connection, profile: ProfileId) -> Result<Vec<PlaylistInfo>> {
    let mut st = conn.prepare(
        "SELECT p.id, p.name, COUNT(pt.track_id), p.cover
         FROM playlists p LEFT JOIN playlist_tracks pt ON pt.playlist_id = p.id
         WHERE p.profile_id = ?1
         GROUP BY p.id ORDER BY p.name COLLATE NOCASE, p.id",
    )?;
    let rows = st.query_map([profile.0], |r| {
        Ok(PlaylistInfo {
            id: r.get(0)?,
            name: r.get(1)?,
            track_count: r.get::<_, i64>(2)?.try_into().unwrap_or(u32::MAX),
            cover: r.get(3)?,
            album_covers: Vec::new(),
        })
    })?;
    let mut out: Vec<PlaylistInfo> = rows.collect::<std::result::Result<_, _>>()?;
    for item in &mut out {
        item.album_covers = playlist_album_covers(conn, item.id)?;
    }
    Ok(out)
}

/// Appends the tracks that exist in the library; unknown ids are skipped.
/// Returns how many entries were added.
fn append_tracks(conn: &Connection, id: i64, track_ids: &[i64]) -> Result<usize> {
    let mut next: i64 = conn.query_row(
        "SELECT COALESCE(MAX(position) + 1, 0) FROM playlist_tracks WHERE playlist_id = ?1",
        [id],
        |r| r.get(0),
    )?;
    let mut insert = conn.prepare_cached(
        "INSERT INTO playlist_tracks(playlist_id, position, track_id, added_at)
         SELECT ?1, ?2, id, ?4 FROM tracks WHERE id = ?3",
    )?;
    let now = now_secs();
    let mut added = 0;
    for track_id in track_ids {
        if insert.execute(rusqlite::params![id, next, track_id, now])? > 0 {
            next += 1;
            added += 1;
        }
    }
    Ok(added)
}

pub fn create_playlist(
    conn: &mut Connection,
    profile: ProfileId,
    name: &str,
    track_ids: &[i64],
    now: i64,
) -> Result<PlaylistInfo> {
    let name = clean_name(name)?;
    let tx = conn.transaction()?;
    tx.execute(
        "INSERT INTO playlists(name, created_at, profile_id) VALUES (?1, ?2, ?3)",
        rusqlite::params![name, now, profile.0],
    )?;
    let id = tx.last_insert_rowid();
    append_tracks(&tx, id, track_ids)?;
    let info = playlist_info(&tx, profile, id)?;
    tx.commit()?;
    Ok(info)
}

pub fn rename_playlist(conn: &Connection, profile: ProfileId, id: i64, name: &str) -> Result<()> {
    let name = clean_name(name)?;
    let n = conn.execute(
        "UPDATE playlists SET name = ?2 WHERE id = ?1 AND profile_id = ?3",
        rusqlite::params![id, name, profile.0],
    )?;
    if n == 0 {
        return Err(playlist_not_found(id));
    }
    Ok(())
}

/// (profile, playlist id, cover) for every playlist of every profile with an
/// image file as cover (a device-wide clean-up, not a per-profile read).
pub fn playlist_cover_paths(conn: &Connection) -> Result<Vec<(ProfileId, i64, String)>> {
    let mut st = conn.prepare(
        "SELECT profile_id, id, cover FROM playlists
         WHERE cover IS NOT NULL AND cover NOT LIKE 'preset:%'",
    )?;
    let rows = st.query_map([], |r| Ok((ProfileId(r.get(0)?), r.get(1)?, r.get(2)?)))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

pub fn set_playlist_cover(
    conn: &Connection,
    profile: ProfileId,
    id: i64,
    cover: Option<&str>,
) -> Result<Option<String>> {
    let old: Option<String> = conn
        .query_row(
            "SELECT cover FROM playlists WHERE id = ?1 AND profile_id = ?2",
            rusqlite::params![id, profile.0],
            |r| r.get(0),
        )
        .optional()?
        .flatten();
    let n = conn.execute(
        "UPDATE playlists SET cover = ?2 WHERE id = ?1 AND profile_id = ?3",
        rusqlite::params![id, cover, profile.0],
    )?;
    if n == 0 {
        return Err(playlist_not_found(id));
    }
    Ok(old)
}

pub fn delete_playlist(conn: &Connection, profile: ProfileId, id: i64) -> Result<Option<String>> {
    let old: Option<String> = conn
        .query_row(
            "SELECT cover FROM playlists WHERE id = ?1 AND profile_id = ?2",
            rusqlite::params![id, profile.0],
            |r| r.get(0),
        )
        .optional()?
        .flatten();
    let n = conn.execute(
        "DELETE FROM playlists WHERE id = ?1 AND profile_id = ?2",
        rusqlite::params![id, profile.0],
    )?;
    if n == 0 {
        return Err(playlist_not_found(id));
    }
    Ok(old)
}

pub fn playlist_tracks(
    conn: &Connection,
    profile: ProfileId,
    id: i64,
    offset: u64,
    limit: u64,
) -> Result<Vec<TrackRow>> {
    ensure_playlist(conn, profile, id)?;
    let pts = playlist_track_select(profile);
    let mut st = conn.prepare(&format!(
        "{pts}
         WHERE pt.playlist_id = ?1 ORDER BY pt.position LIMIT ?2 OFFSET ?3"
    ))?;
    let rows = st.query_map(
        rusqlite::params![id, limit as i64, offset as i64],
        track_row,
    )?;
    Ok(rows.collect::<std::result::Result<_, _>>()?)
}

/// Playlist contents in order, ready for the queue.
pub fn playlist_queue_tracks(conn: &Connection, profile: ProfileId, id: i64) -> Result<Vec<Track>> {
    ensure_playlist(conn, profile, id)?;
    let mut st = conn.prepare(
        "SELECT t.path, t.title, t.artist FROM playlist_tracks pt
         JOIN tracks t ON t.id = pt.track_id
         WHERE pt.playlist_id = ?1 ORDER BY pt.position",
    )?;
    let rows = st.query_map([id], queue_track)?;
    Ok(rows.collect::<std::result::Result<_, _>>()?)
}

pub fn playlist_add_tracks(
    conn: &mut Connection,
    profile: ProfileId,
    id: i64,
    track_ids: &[i64],
) -> Result<usize> {
    let tx = conn.transaction()?;
    ensure_playlist(&tx, profile, id)?;
    let added = append_tracks(&tx, id, track_ids)?;
    tx.commit()?;
    Ok(added)
}

pub fn playlist_add_album(
    conn: &mut Connection,
    profile: ProfileId,
    id: i64,
    album_id: i64,
) -> Result<usize> {
    let tx = conn.transaction()?;
    ensure_playlist(&tx, profile, id)?;
    let ids = {
        let mut st = tx.prepare(&format!(
            "SELECT t.id FROM tracks t WHERE t.album_id = ?1 ORDER BY {ALBUM_TRACK_ORDER}"
        ))?;
        st.query_map([album_id], |r| r.get::<_, i64>(0))?
            .collect::<std::result::Result<Vec<_>, _>>()?
    };
    let added = append_tracks(&tx, id, &ids)?;
    tx.commit()?;
    Ok(added)
}

/// A playlist entry: the track and when it was added.
type Entry = (i64, Option<i64>);

/// Entries of a playlist in order.
fn order(conn: &Connection, id: i64) -> Result<Vec<Entry>> {
    let mut st = conn.prepare_cached(
        "SELECT track_id, added_at FROM playlist_tracks WHERE playlist_id = ?1 ORDER BY position",
    )?;
    Ok(st
        .query_map([id], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<std::result::Result<_, _>>()?)
}

/// Replaces the playlist's entries with `entries` at positions 0..n; each
/// keeps its "added" time.
fn rewrite(conn: &Connection, id: i64, entries: &[Entry]) -> Result<()> {
    conn.execute("DELETE FROM playlist_tracks WHERE playlist_id = ?1", [id])?;
    let mut insert = conn.prepare_cached(
        "INSERT INTO playlist_tracks(playlist_id, position, track_id, added_at)
         VALUES (?1, ?2, ?3, ?4)",
    )?;
    for (pos, (track_id, added_at)) in entries.iter().enumerate() {
        insert.execute(rusqlite::params![id, pos as i64, track_id, added_at])?;
    }
    Ok(())
}

/// Removes the entries at the given indexes (duplicates and out-of-range
/// indexes are ignored) and closes the gaps.
/// Ids of the playlists that contain `track_id`.
pub fn playlists_with_track(
    conn: &Connection,
    profile: ProfileId,
    track_id: i64,
) -> Result<Vec<i64>> {
    let mut st = conn.prepare_cached(
        "SELECT DISTINCT pt.playlist_id FROM playlist_tracks pt
         JOIN playlists p ON p.id = pt.playlist_id
         WHERE pt.track_id = ?1 AND p.profile_id = ?2
         ORDER BY pt.playlist_id",
    )?;
    Ok(st
        .query_map(rusqlite::params![track_id, profile.0], |r| r.get(0))?
        .collect::<std::result::Result<_, _>>()?)
}

/// Removes every entry of `track_id` from playlist `id`.
pub fn playlist_remove_track(
    conn: &mut Connection,
    profile: ProfileId,
    id: i64,
    track_id: i64,
) -> Result<()> {
    let tx = conn.transaction()?;
    ensure_playlist(&tx, profile, id)?;
    let kept: Vec<Entry> = order(&tx, id)?
        .into_iter()
        .filter(|(t, _)| *t != track_id)
        .collect();
    rewrite(&tx, id, &kept)?;
    tx.commit()?;
    Ok(())
}

pub fn playlist_remove(
    conn: &mut Connection,
    profile: ProfileId,
    id: i64,
    indexes: &[usize],
) -> Result<()> {
    let tx = conn.transaction()?;
    ensure_playlist(&tx, profile, id)?;
    let drop: std::collections::HashSet<usize> = indexes.iter().copied().collect();
    let kept: Vec<Entry> = order(&tx, id)?
        .into_iter()
        .enumerate()
        .filter(|(i, _)| !drop.contains(i))
        .map(|(_, t)| t)
        .collect();
    rewrite(&tx, id, &kept)?;
    tx.commit()?;
    Ok(())
}

/// Moves the entry at index `from` so that it ends up at index `to`.
pub fn playlist_move(
    conn: &mut Connection,
    profile: ProfileId,
    id: i64,
    from: usize,
    to: usize,
) -> Result<()> {
    let tx = conn.transaction()?;
    ensure_playlist(&tx, profile, id)?;
    let mut ids = order(&tx, id)?;
    if from >= ids.len() || to >= ids.len() {
        return Err(super::LibraryError::Other(format!(
            "index out of range (from {from}, to {to}, length {})",
            ids.len()
        )));
    }
    let moved = ids.remove(from);
    ids.insert(to, moved);
    rewrite(&tx, id, &ids)?;
    tx.commit()?;
    Ok(())
}

/// Library track id for each path (`None` when the file is not in the library).
pub fn track_ids_by_paths(conn: &Connection, paths: &[String]) -> Result<Vec<Option<i64>>> {
    let mut st = conn.prepare_cached("SELECT id FROM tracks WHERE path = ?1")?;
    paths
        .iter()
        .map(|p| Ok(st.query_row([p], |r| r.get(0)).optional()?))
        .collect()
}

/// Every track, for matching imported playlists.
pub fn match_candidates(conn: &Connection) -> Result<Vec<super::m3u::Candidate>> {
    let mut st = conn.prepare("SELECT id, path, artist, title, duration_ms FROM tracks")?;
    let rows = st.query_map([], |r| {
        Ok(super::m3u::Candidate {
            id: r.get(0)?,
            path: r.get(1)?,
            artist: r.get(2)?,
            title: r.get(3)?,
            duration_ms: r
                .get::<_, Option<i64>>(4)?
                .and_then(|n| u64::try_from(n).ok()),
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

/// Id, path and folder of each existing track, in the order of `ids`.
/// Unknown ids are skipped.
pub fn track_files_by_ids(conn: &Connection, ids: &[i64]) -> Result<Vec<(i64, String, i64)>> {
    let mut st = conn.prepare_cached("SELECT path, folder_id FROM tracks WHERE id = ?1")?;
    let mut out = Vec::with_capacity(ids.len());
    for &id in ids {
        if let Some((path, folder)) = st
            .query_row([id], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))
            .optional()?
        {
            out.push((id, path, folder));
        }
    }
    Ok(out)
}

// ---------------------------------------------------------------------
// Favorites
// ---------------------------------------------------------------------

pub fn favorites(conn: &Connection, profile: ProfileId) -> Result<Vec<FavoriteRef>> {
    let mut st = conn.prepare(
        "SELECT f.track_id, t.path
         FROM favorites f
         JOIN tracks t ON t.id = f.track_id
         WHERE f.profile_id = ?1
         ORDER BY f.added_at DESC, t.title COLLATE NOCASE, f.track_id",
    )?;
    let rows = st.query_map([profile.0], |r| {
        Ok(FavoriteRef {
            track_id: r.get(0)?,
            path: r.get(1)?,
        })
    })?;
    Ok(rows.collect::<std::result::Result<_, _>>()?)
}

pub fn toggle_favorite(
    conn: &Connection,
    profile: ProfileId,
    track_id: i64,
    now: i64,
) -> Result<bool> {
    let removed = conn.execute(
        "DELETE FROM favorites WHERE profile_id = ?1 AND track_id = ?2",
        rusqlite::params![profile.0, track_id],
    )?;
    if removed > 0 {
        return Ok(false);
    }
    let inserted = conn.execute(
        "INSERT INTO favorites(profile_id, track_id, added_at)
         SELECT ?3, id, ?2 FROM tracks WHERE id = ?1",
        rusqlite::params![track_id, now, profile.0],
    )?;
    if inserted == 0 {
        return Err(super::LibraryError::Other(format!(
            "track {track_id} not found"
        )));
    }
    Ok(true)
}

/// Adds (`on`) or removes every track in `track_ids` from the favorites;
/// returns how many changed. Ids not in the library are ignored.
pub fn set_favorites(
    conn: &mut Connection,
    profile: ProfileId,
    track_ids: &[i64],
    on: bool,
    now: i64,
) -> Result<usize> {
    let tx = conn.transaction()?;
    let mut changed = 0;
    {
        let mut add = tx.prepare_cached(
            "INSERT OR IGNORE INTO favorites(profile_id, track_id, added_at)
             SELECT ?3, id, ?2 FROM tracks WHERE id = ?1",
        )?;
        let mut del =
            tx.prepare_cached("DELETE FROM favorites WHERE track_id = ?1 AND profile_id = ?2")?;
        // Later items get later times, so the list keeps the chosen order
        // (newest first) like single stars do.
        for (i, id) in track_ids.iter().enumerate() {
            changed += if on {
                add.execute(rusqlite::params![id, now + i as i64, profile.0])?
            } else {
                del.execute(rusqlite::params![id, profile.0])?
            };
        }
    }
    tx.commit()?;
    Ok(changed)
}

pub fn favorites_page(
    conn: &Connection,
    profile: ProfileId,
    offset: u64,
    limit: u64,
) -> Result<Page<TrackRow>> {
    let total: i64 = conn.query_row(
        "SELECT COUNT(*) FROM favorites WHERE profile_id = ?1",
        [profile.0],
        |r| r.get(0),
    )?;
    let ts = track_select(profile);
    let pr = profile.0;
    let mut st = conn.prepare(&format!(
        "{ts} JOIN favorites f ON f.track_id = t.id AND f.profile_id = {pr}
         ORDER BY f.added_at DESC, t.title COLLATE NOCASE, f.track_id
         LIMIT ?1 OFFSET ?2"
    ))?;
    let rows = st.query_map(rusqlite::params![limit as i64, offset as i64], track_row)?;
    let items = rows.collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(Page {
        total: u64::try_from(total).unwrap_or(0),
        items,
    })
}

pub fn favorites_queue_tracks(conn: &Connection, profile: ProfileId) -> Result<Vec<Track>> {
    let mut st = conn.prepare(
        "SELECT t.path, t.title, t.artist
         FROM favorites f
         JOIN tracks t ON t.id = f.track_id
         WHERE f.profile_id = ?1
         ORDER BY f.added_at DESC, t.title COLLATE NOCASE, f.track_id",
    )?;
    let rows = st.query_map([profile.0], queue_track)?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

// ---------------------------------------------------------------------
// Listening history & stats
// ---------------------------------------------------------------------

/// `WHERE` clause of the listening queries: this profile's events inside the
/// optional `[?1, ?2)` range.
const PLAY_EXPR: &str = "CASE WHEN e.completed = 1 OR e.listened_ms >= 15000 THEN 1 ELSE 0 END";

pub fn record_listen_event(
    conn: &Connection,
    profile: ProfileId,
    ev: &NewListenEvent,
) -> Result<()> {
    let matched: Option<(i64, String, String, String, String, Option<i64>)> = conn
        .query_row(
            "SELECT t.id, t.title, t.artist, COALESCE(a.title, ''),
                    COALESCE(t.genre, ''), t.duration_ms
             FROM tracks t
             LEFT JOIN albums a ON a.id = t.album_id
             WHERE t.path = ?1",
            [&ev.path],
            |r| {
                Ok((
                    r.get(0)?,
                    r.get(1)?,
                    r.get(2)?,
                    r.get(3)?,
                    r.get(4)?,
                    r.get(5)?,
                ))
            },
        )
        .optional()?;

    let (track_id, title, artist, album, genre, lib_duration) = match matched {
        Some((id, t, ar, al, ge, dur)) => (
            Some(id),
            if t.trim().is_empty() {
                ev.title.clone()
            } else {
                t
            },
            if ar.trim().is_empty() {
                ev.artist.clone()
            } else {
                ar
            },
            al,
            ge,
            dur,
        ),
        None => (
            None,
            ev.title.clone(),
            ev.artist.clone(),
            String::new(),
            String::new(),
            None,
        ),
    };

    let duration_ms =
        lib_duration.or_else(|| ev.duration_ms.map(|d| i64::try_from(d).unwrap_or(i64::MAX)));
    let listened_ms = i64::try_from(ev.listened_ms).unwrap_or(i64::MAX);
    let source = if ev.path.starts_with("http://") || ev.path.starts_with("https://") {
        "online"
    } else {
        "local"
    };

    conn.execute(
        "INSERT INTO listen_events(
             track_id, path, title, artist, album, genre, duration_ms,
             started_at, ended_at, listened_ms, completed, skipped, source, profile_id
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)",
        rusqlite::params![
            track_id,
            ev.path,
            title,
            artist,
            album,
            genre,
            duration_ms,
            ev.started_at,
            ev.ended_at,
            listened_ms,
            i64::from(ev.completed),
            i64::from(ev.skipped),
            source,
            profile.0,
        ],
    )?;
    Ok(())
}

pub fn clear_listen_history(conn: &Connection, profile: ProfileId) -> Result<u64> {
    let n = conn.execute(
        "DELETE FROM listen_events WHERE profile_id = ?1",
        [profile.0],
    )?;
    Ok(n as u64)
}

fn u64_col(r: &Row<'_>, idx: usize) -> rusqlite::Result<u64> {
    let v: i64 = r.get(idx)?;
    Ok(u64::try_from(v).unwrap_or(0))
}

/// Days since 1970-01-01 -> (year, month) in the proleptic Gregorian
/// calendar (Howard Hinnant's `civil_from_days`).
fn year_month_of_day(days: i64) -> (i64, u32) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    let y = yoe + era * 400 + i64::from(m <= 2);
    (y, m)
}

/// Local-time offset (seconds east of UTC) at `ts`, as SQLite's
/// `'localtime'` modifier sees it.
fn local_offset(st: &mut rusqlite::Statement<'_>, ts: i64) -> Result<i64> {
    Ok(st.query_row([ts, ts], |r| r.get::<_, i64>(0))?)
}

/// Everything the stats view derives from time buckets, from one pass over
/// the events: summary sums, hour / weekday / month totals and the distinct
/// local days (for active days and streaks).
struct TimeBuckets {
    total_listened_ms: u64,
    play_count: u64,
    raw_event_count: u64,
    skip_count: u64,
    completed_count: u64,
    first_listen_at: Option<i64>,
    by_hour: Vec<BucketStat>,
    by_weekday: Vec<BucketStat>,
    by_month: Vec<BucketStat>,
    /// Distinct local days (days since 1970-01-01, local calendar), ascending.
    days: Vec<i64>,
}

/// Events are summed per 15-minute UTC window first (integer maths on the
/// index, no per-event `localtime`; calling `strftime` for every event was
/// most of the old cost), then each window is placed in local
/// time. Every real UTC offset and DST change is a multiple of 15 minutes, so
/// a window never straddles a local hour or day boundary.
fn time_buckets(conn: &Connection, range: &str) -> Result<TimeBuckets> {
    // Ascending by `started_at` straight off the covering index; windows
    // are contiguous, so they are summed on the fly without a sorter.
    let sql = format!(
        "SELECT e.started_at, e.listened_ms,
                CASE WHEN e.completed = 1 OR e.listened_ms >= 15000 THEN 1 ELSE 0 END,
                e.skipped, e.completed
         FROM listen_events e
         WHERE {range}
         ORDER BY e.started_at"
    );
    let mut st = conn.prepare(&sql)?;
    let mut off_st =
        conn.prepare("SELECT CAST(strftime('%s', ?1, 'unixepoch', 'localtime') AS INTEGER) - ?2")?;
    let mut t = TimeBuckets {
        total_listened_ms: 0,
        play_count: 0,
        raw_event_count: 0,
        skip_count: 0,
        completed_count: 0,
        first_listen_at: None,
        by_hour: (0..24)
            .map(|h| BucketStat {
                label: format!("{h:02}"),
                listened_ms: 0,
                play_count: 0,
            })
            .collect(),
        by_weekday: (0..7)
            .map(|w| BucketStat {
                label: w.to_string(),
                listened_ms: 0,
                play_count: 0,
            })
            .collect(),
        by_month: Vec::new(),
        days: Vec::new(),
    };
    let mut months: std::collections::BTreeMap<String, (u64, u64)> = Default::default();
    let mut days: std::collections::BTreeSet<i64> = Default::default();
    // One 15-minute window: first timestamp, then sums.
    struct Window {
        id: i64,
        first: i64,
        ms: u64,
        plays: u64,
        events: u64,
        skips: u64,
        completed: u64,
    }
    let mut place = |w: &Window, t: &mut TimeBuckets| -> Result<()> {
        t.raw_event_count += w.events;
        t.skip_count += w.skips;
        t.completed_count += w.completed;
        t.total_listened_ms += w.ms;
        t.play_count += w.plays;
        t.first_listen_at = Some(t.first_listen_at.map_or(w.first, |f| f.min(w.first)));
        let local = w.first + local_offset(&mut off_st, w.first)?;
        let day = local.div_euclid(SECS_PER_DAY);
        let hour = (local.rem_euclid(SECS_PER_DAY) / 3_600) as usize;
        // 1970-01-01 was a Thursday; SQLite `%w` has Sunday = 0.
        let sqlite_wday = (day + 4).rem_euclid(7);
        // Monday-first: 0 = Mon .. 6 = Sun.
        let wday = ((sqlite_wday + 6) % 7) as usize;
        t.by_hour[hour].listened_ms += w.ms;
        t.by_hour[hour].play_count += w.plays;
        t.by_weekday[wday].listened_ms += w.ms;
        t.by_weekday[wday].play_count += w.plays;
        let (y, m) = year_month_of_day(day);
        let e = months.entry(format!("{y:04}-{m:02}")).or_default();
        e.0 += w.ms;
        e.1 += w.plays;
        days.insert(day);
        Ok(())
    };
    let mut cur: Option<Window> = None;
    let mut rows = st.query([])?;
    while let Some(r) = rows.next()? {
        let started: i64 = r.get(0)?;
        let id = started.div_euclid(900);
        if cur.as_ref().is_some_and(|w| w.id != id)
            && let Some(w) = cur.take()
        {
            place(&w, &mut t)?;
        }
        let w = cur.get_or_insert(Window {
            id,
            first: started,
            ms: 0,
            plays: 0,
            events: 0,
            skips: 0,
            completed: 0,
        });
        w.first = w.first.min(started);
        w.ms += u64_col(r, 1)?;
        w.plays += u64_col(r, 2)?;
        w.events += 1;
        w.skips += u64_col(r, 3)?;
        w.completed += u64_col(r, 4)?;
    }
    if let Some(w) = cur.take() {
        place(&w, &mut t)?;
    }
    // Last 24 months, oldest first.
    let skip = months.len().saturating_sub(24);
    t.by_month = months
        .into_iter()
        .skip(skip)
        .map(|(label, (listened_ms, play_count))| BucketStat {
            label,
            listened_ms,
            play_count,
        })
        .collect();
    t.days = days.into_iter().collect();
    Ok(t)
}

/// Active days, longest streak and current streak from the ascending
/// distinct local days.
fn streaks_from_days(conn: &Connection, days: &[i64]) -> Result<(u64, u64, u64)> {
    if days.is_empty() {
        return Ok((0, 0, 0));
    }
    let today: i64 = conn.query_row(
        "SELECT CAST(strftime('%s', 'now', 'localtime') AS INTEGER) / 86400",
        [],
        |r| r.get(0),
    )?;
    let mut longest = 1u64;
    let mut run = 1u64;
    for pair in days.windows(2) {
        if pair[1] == pair[0] + 1 {
            run += 1;
            longest = longest.max(run);
        } else {
            run = 1;
        }
    }
    let last_day = *days.last().unwrap_or(&0);
    let current = if last_day == today || last_day == today - 1 {
        run
    } else {
        0
    };
    Ok((days.len() as u64, longest, current))
}

/// `WHERE` clause for the events of one profile in `[from, to)`. The bounds
/// are written into the SQL only when present (they are integers), so SQLite
/// can use the `(profile_id, started_at)` index range; `(?1 IS NULL OR ...)`
/// forms made it scan the whole profile.
fn listen_range(profile: ProfileId, from: Option<i64>, to: Option<i64>) -> String {
    let mut s = format!("e.profile_id = {}", profile.0);
    if let Some(f) = from {
        s.push_str(&format!(" AND e.started_at >= {f}"));
    }
    if let Some(t) = to {
        s.push_str(&format!(" AND e.started_at < {t}"));
    }
    s
}

/// Scratch tables of `listening_stats`, dropped when the call ends.
struct StatsScratch<'a>(&'a Connection);

impl StatsScratch<'_> {
    const DROP: &'static str = "DROP TABLE IF EXISTS temp.stats_tracks;
                                DROP TABLE IF EXISTS temp.stats_albums;
                                DROP TABLE IF EXISTS temp.stats_fine;";
}

impl Drop for StatsScratch<'_> {
    fn drop(&mut self) {
        let _ = self.0.execute_batch(Self::DROP);
    }
}

/// Resolves the freshest available cover art for a Recap track entry:
/// 1. Album cover joined via `listen_events.track_id`
/// 2. Album cover joined via exact `tracks.path` (handles re-scanned track IDs)
/// 3. Album cover joined via case-insensitive `(artist, title)` match (handles
///    moved files or online streams later saved to the local library)
pub(super) fn resolve_track_cover(
    conn: &Connection,
    path: &str,
    artist: &str,
    title: &str,
    event_cover: Option<String>,
) -> Result<Option<String>> {
    if let Some(c) = event_cover.filter(|s| !s.trim().is_empty()) {
        return Ok(Some(c));
    }
    if !path.trim().is_empty() {
        let by_path: Option<String> = conn
            .query_row(
                "SELECT a.cover
                 FROM tracks t
                 JOIN albums a ON a.id = t.album_id
                 WHERE t.path = ?1 AND a.cover IS NOT NULL AND TRIM(a.cover) != ''
                 LIMIT 1",
                [path],
                |r| r.get(0),
            )
            .optional()?;
        if by_path.is_some() {
            return Ok(by_path);
        }
    }
    let by_meta: Option<String> = conn
        .query_row(
            "SELECT a.cover
             FROM tracks t
             JOIN albums a ON a.id = t.album_id
             WHERE LOWER(t.artist) = LOWER(?1)
               AND LOWER(t.title) = LOWER(?2)
               AND a.cover IS NOT NULL AND TRIM(a.cover) != ''
             LIMIT 1",
            rusqlite::params![artist, title],
            |r| r.get(0),
        )
        .optional()?;
    Ok(by_meta)
}

/// Resolves the freshest available portrait/artwork for a Recap artist entry:
/// 1. Artist portrait in `artists_meta.image` (fetched or custom)
/// 2. Album cover joined via `listen_events`
/// 3. Any album cover in `albums` matching the artist name case-insensitively
pub(super) fn resolve_artist_artwork(
    conn: &Connection,
    artist: &str,
    event_cover: Option<String>,
) -> Result<Option<String>> {
    let portrait: Option<String> = conn
        .query_row(
            "SELECT image
             FROM artists_meta
             WHERE name_key = ?1 AND image IS NOT NULL AND TRIM(image) != ''
             LIMIT 1",
            [artist],
            |r| r.get(0),
        )
        .optional()?;
    if portrait.is_some() {
        return Ok(portrait);
    }
    if let Some(c) = event_cover.filter(|s| !s.trim().is_empty()) {
        return Ok(Some(c));
    }
    let by_album: Option<String> = conn
        .query_row(
            "SELECT cover
             FROM albums
             WHERE LOWER(album_artist) = LOWER(?1)
               AND cover IS NOT NULL AND TRIM(cover) != ''
             LIMIT 1",
            [artist],
            |r| r.get(0),
        )
        .optional()?;
    Ok(by_album)
}

/// Resolves the freshest available cover art for a Recap album entry.
pub(super) fn resolve_album_cover(
    conn: &Connection,
    album: &str,
    event_cover: Option<String>,
) -> Result<Option<String>> {
    if let Some(c) = event_cover.filter(|s| !s.trim().is_empty()) {
        return Ok(Some(c));
    }
    let by_title: Option<String> = conn
        .query_row(
            "SELECT cover
             FROM albums
             WHERE LOWER(title) = LOWER(?1)
               AND cover IS NOT NULL AND TRIM(cover) != ''
             LIMIT 1",
            [album],
            |r| r.get(0),
        )
        .optional()?;
    Ok(by_title)
}

pub fn listening_stats(
    conn: &Connection,
    profile: ProfileId,
    from: Option<i64>,
    to: Option<i64>,
    limit: usize,
) -> Result<ListeningStats> {
    let range = listen_range(profile, from, to);
    let buckets = time_buckets(conn, &range)?;
    let (active_days, longest_streak_days, current_streak_days) =
        streaks_from_days(conn, &buckets.days)?;

    // One grouping pass per kind. Tracks are grouped once and serve the two
    // top-track lists, the unique-track count and (re-grouped by artist) the
    // artist list; albums are grouped once for the list and their count.
    let _scratch = StatsScratch(conn);
    conn.execute_batch(StatsScratch::DROP)?;
    conn.execute_batch(&format!(
        "CREATE TEMP TABLE stats_fine(
             track_id INTEGER, title TEXT COLLATE NOCASE, artist TEXT COLLATE NOCASE,
             album TEXT COLLATE NOCASE, genre TEXT COLLATE NOCASE,
             plays INTEGER, total_ms INTEGER, skips INTEGER
         );
         INSERT INTO stats_fine
         SELECT e.track_id, MAX(e.title), MAX(e.artist), MAX(e.album), MAX(e.genre),
                SUM({PLAY_EXPR}), SUM(e.listened_ms), SUM(e.skipped)
         FROM listen_events e
         WHERE {range}
         GROUP BY e.track_id, e.title, e.artist, e.album, e.genre;
         CREATE TEMP TABLE stats_tracks(
             track_id INTEGER, title TEXT COLLATE NOCASE, artist TEXT COLLATE NOCASE,
             album TEXT COLLATE NOCASE, plays INTEGER, total_ms INTEGER, skips INTEGER,
             min_title TEXT COLLATE NOCASE
         );
         INSERT INTO stats_tracks
         SELECT MAX(track_id), MAX(title), MAX(artist), MAX(album),
                SUM(plays), SUM(total_ms), SUM(skips), MIN(title)
         FROM stats_fine
         GROUP BY LOWER(title), LOWER(artist);
         CREATE TEMP TABLE stats_albums(
             album TEXT COLLATE NOCASE, artist TEXT COLLATE NOCASE, album_id INTEGER,
             cover TEXT, plays INTEGER, total_ms INTEGER
         );
         INSERT INTO stats_albums
         SELECT MAX(f.album), MAX(f.artist), MAX(t.album_id), MAX(a.cover),
                SUM(f.plays), SUM(f.total_ms)
         FROM stats_fine f
         LEFT JOIN tracks t ON t.id = f.track_id
         LEFT JOIN albums a ON a.id = t.album_id
         WHERE TRIM(f.album) != ''
         GROUP BY LOWER(f.album);"
    ))?;
    let (unique_tracks, unique_artists): (u64, u64) = conn.query_row(
        "SELECT COUNT(*), COUNT(DISTINCT CASE WHEN TRIM(artist) != '' THEN LOWER(artist) END)
         FROM temp.stats_tracks",
        [],
        |r| Ok((u64_col(r, 0)?, u64_col(r, 1)?)),
    )?;
    let unique_albums: u64 = conn.query_row("SELECT COUNT(*) FROM temp.stats_albums", [], |r| {
        u64_col(r, 0)
    })?;

    // Path and cover are not part of the grouping (they would force table
    // reads for every event); the few listed groups look them up.
    let mut detail_st = conn.prepare(&format!(
        "SELECT MAX(e.path), MAX(a.cover)
         FROM listen_events e
         LEFT JOIN tracks t ON t.id = e.track_id
         LEFT JOIN albums a ON a.id = t.album_id
         WHERE {range} AND LOWER(e.artist) = LOWER(?1) AND LOWER(e.title) = LOWER(?2)"
    ))?;
    let mut top_tracks = |order_by_time: bool| -> Result<Vec<TopTrackStat>> {
        let (order, having) = if order_by_time {
            ("total_ms DESC, plays DESC, min_title COLLATE NOCASE", "")
        } else {
            (
                "plays DESC, total_ms DESC, min_title COLLATE NOCASE",
                "WHERE plays > 0",
            )
        };
        let mut st = conn.prepare(&format!(
            "SELECT track_id, title, artist, album, plays, total_ms, skips
             FROM temp.stats_tracks {having} ORDER BY {order} LIMIT ?1"
        ))?;
        let rows = st
            .query_map([limit as i64], |r| {
                Ok((
                    r.get::<_, Option<i64>>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, String>(3)?,
                    u64_col(r, 4)?,
                    u64_col(r, 5)?,
                    u64_col(r, 6)?,
                ))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let mut out = Vec::with_capacity(rows.len());
        for (track_id, title, artist, album, play_count, listened_ms, skip_count) in rows {
            let (path, event_cover): (String, Option<String>) = detail_st
                .query_row(rusqlite::params![&artist, &title], |r| {
                    Ok((r.get(0)?, r.get(1)?))
                })?;
            let cover = resolve_track_cover(conn, &path, &artist, &title, event_cover)?;
            out.push(TopTrackStat {
                track_id,
                path,
                title,
                artist,
                album,
                cover,
                play_count,
                listened_ms,
                skip_count,
            });
        }
        Ok(out)
    };
    let top_tracks_by_plays = top_tracks(false)?;
    let top_tracks_by_time = top_tracks(true)?;

    let mut cover_st = conn.prepare(&format!(
        "SELECT MAX(a.cover)
         FROM listen_events e
         LEFT JOIN tracks t ON t.id = e.track_id
         LEFT JOIN albums a ON a.id = t.album_id
         WHERE {range} AND LOWER(e.artist) = LOWER(?1)"
    ))?;
    let mut artist_st = conn.prepare(
        "SELECT MAX(artist COLLATE NOCASE), SUM(plays) AS plays, SUM(total_ms) AS total_ms,
                COUNT(*), SUM(skips)
         FROM temp.stats_tracks
         WHERE TRIM(artist) != ''
         GROUP BY LOWER(artist)
         ORDER BY total_ms DESC, plays DESC, MAX(artist COLLATE NOCASE) COLLATE NOCASE
         LIMIT ?1",
    )?;
    let artist_rows = artist_st
        .query_map([limit as i64], |r| {
            Ok(TopArtistStat {
                artist: r.get(0)?,
                cover: None,
                play_count: u64_col(r, 1)?,
                listened_ms: u64_col(r, 2)?,
                unique_tracks: u64_col(r, 3)?,
                skip_count: u64_col(r, 4)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut top_artists_by_time = Vec::with_capacity(artist_rows.len());
    for mut a in artist_rows {
        let event_cover: Option<String> = cover_st.query_row([&a.artist], |r| r.get(0))?;
        a.cover = resolve_artist_artwork(conn, &a.artist, event_cover)?;
        top_artists_by_time.push(a);
    }

    let mut album_st = conn.prepare(
        "SELECT album, artist, album_id, cover, plays, total_ms
         FROM temp.stats_albums
         ORDER BY total_ms DESC, plays DESC, album COLLATE NOCASE
         LIMIT ?1",
    )?;
    let album_rows = album_st
        .query_map([limit as i64], |r| {
            Ok(TopAlbumStat {
                album: r.get(0)?,
                artist: r.get(1)?,
                album_id: r.get(2)?,
                cover: r.get(3)?,
                play_count: u64_col(r, 4)?,
                listened_ms: u64_col(r, 5)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut top_albums_by_time = Vec::with_capacity(album_rows.len());
    for mut al in album_rows {
        al.cover = resolve_album_cover(conn, &al.album, al.cover)?;
        top_albums_by_time.push(al);
    }

    let genre_sql = "SELECT MAX(genre), SUM(plays) AS plays, SUM(total_ms) AS total_ms
         FROM temp.stats_fine
         WHERE TRIM(genre) != ''
         GROUP BY LOWER(genre)
         ORDER BY total_ms DESC, plays DESC, MAX(genre) COLLATE NOCASE
         LIMIT ?1";
    let mut genre_st = conn.prepare(genre_sql)?;
    let top_genres = genre_st
        .query_map([limit as i64], |r| {
            Ok(TopGenreStat {
                genre: r.get(0)?,
                play_count: u64_col(r, 1)?,
                listened_ms: u64_col(r, 2)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    let by_hour = buckets.by_hour;
    let top_hour = by_hour
        .iter()
        .enumerate()
        .filter(|(_, b)| b.listened_ms > 0)
        .max_by_key(|(_, b)| b.listened_ms)
        .map(|(idx, _)| idx as u32);
    let by_weekday = buckets.by_weekday;
    let top_weekday = by_weekday
        .iter()
        .enumerate()
        .filter(|(_, b)| b.listened_ms > 0)
        .max_by_key(|(_, b)| b.listened_ms)
        .map(|(idx, _)| idx as u32);
    let by_month = buckets.by_month;

    let recent_sql = format!(
        "SELECT e.id, e.track_id, e.path, e.title, e.artist, e.album, a.cover,
                e.started_at, e.listened_ms, e.completed, e.skipped, e.source
         FROM listen_events e
         LEFT JOIN tracks t ON t.id = e.track_id
         LEFT JOIN albums a ON a.id = t.album_id
         WHERE {range}
         ORDER BY e.started_at DESC, e.id DESC
         LIMIT 50"
    );
    let mut recent_st = conn.prepare(&recent_sql)?;
    let recent = recent_st
        .query_map([], |r| {
            Ok(RecentListen {
                id: r.get(0)?,
                track_id: r.get(1)?,
                path: r.get(2)?,
                title: r.get(3)?,
                artist: r.get(4)?,
                album: r.get(5)?,
                cover: r.get(6)?,
                started_at: r.get(7)?,
                listened_ms: u64_col(r, 8)?,
                completed: r.get::<_, i64>(9)? != 0,
                skipped: r.get::<_, i64>(10)? != 0,
                source: r.get(11)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    let available_years = available_listen_years(conn, profile)?;

    Ok(ListeningStats {
        summary: StatsSummary {
            total_listened_ms: buckets.total_listened_ms,
            play_count: buckets.play_count,
            raw_event_count: buckets.raw_event_count,
            skip_count: buckets.skip_count,
            completed_count: buckets.completed_count,
            unique_tracks,
            unique_artists,
            unique_albums,
            active_days,
            longest_streak_days,
            current_streak_days,
            top_hour,
            top_weekday,
            first_listen_at: buckets.first_listen_at,
        },
        top_tracks_by_plays,
        top_tracks_by_time,
        top_artists_by_time,
        top_albums_by_time,
        top_genres,
        by_hour,
        by_weekday,
        by_month,
        recent,
        available_years,
    })
}

/// Local calendar years with at least one listen, newest first. Hops from
/// year to year with an index seek each instead of scanning every event.
fn available_listen_years(conn: &Connection, profile: ProfileId) -> Result<Vec<i32>> {
    let mut st = conn.prepare(
        "SELECT CAST(strftime('%Y', m, 'unixepoch', 'localtime') AS INTEGER)
         FROM (SELECT MIN(started_at) AS m FROM listen_events
               WHERE profile_id = ?1 AND started_at >= ?2)
         WHERE m IS NOT NULL",
    )?;
    let mut next_start = conn.prepare(
        "SELECT CAST(strftime('%s', printf('%04d-01-01 00:00:00', ?1 + 1), 'utc') AS INTEGER)",
    )?;
    let mut years = Vec::new();
    let mut bound = i64::MIN;
    while let Some(y) = st
        .query_row(rusqlite::params![profile.0, bound], |r| {
            r.get::<_, Option<i32>>(0)
        })
        .optional()?
        .flatten()
    {
        years.push(y);
        let nb: i64 = next_start.query_row([y], |r| r.get(0))?;
        if nb <= bound {
            break;
        }
        bound = nb;
    }
    years.reverse();
    Ok(years)
}

#[cfg(test)]
#[path = "db_stats_reference.rs"]
mod stats_reference;

#[cfg(test)]
#[path = "db_perf_tests.rs"]
mod perf_tests;

// ---------------------------------------------------------------------
// Artists & profiles
// ---------------------------------------------------------------------

/// Feature markers, matched ASCII-case-insensitively. Longer variants come
/// first so `" feat. "` wins over `" feat "`.
const FEATURE_TOKENS: &[&str] = &[
    "(featuring ",
    "[featuring ",
    "(feat.",
    "[feat.",
    "(ft.",
    "[ft.",
    " featuring ",
    " feat. ",
    " feat ",
    " ft. ",
    " ft ",
];

/// Splits compound artist strings (`"A feat. B"`, `"A, B"`, `"A; B"`) into
/// distinct artists. Group names stay whole: `&` and `+` never split, a part
/// starting with "The" belongs to the name before it (`"Tyler, The
/// Creator"`), and a list of three or more single words joined by a final
/// `&`/`and` is a band (`"Earth, Wind & Fire"`).
///
/// The UI mirrors these rules in `src/lib/artistNames.ts`; both are checked
/// against `fixtures/artist-split-cases.json`.
pub fn split_artists(raw: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    for segment in feature_segments(raw.trim()) {
        for piece in segment.split(';') {
            for name in split_name_list(piece) {
                if seen.insert(name.to_lowercase()) {
                    out.push(name);
                }
            }
        }
    }
    out
}

/// Cuts `raw` at feature markers. Matching runs on the original bytes: the
/// markers are ASCII, so cut points are always char boundaries (lowercasing
/// first would shift byte offsets for letters such as `İ`).
fn feature_segments(raw: &str) -> Vec<&str> {
    let bytes = raw.as_bytes();
    let mut segments = Vec::new();
    let (mut start, mut i) = (0, 0);
    while i < bytes.len() {
        let hit = FEATURE_TOKENS.iter().find(|tok| {
            bytes
                .get(i..i + tok.len())
                .is_some_and(|b| b.eq_ignore_ascii_case(tok.as_bytes()))
        });
        match hit {
            Some(tok) => {
                segments.push(&raw[start..i]);
                i += tok.len();
                start = i;
            }
            None => i += 1,
        }
    }
    segments.push(&raw[start..]);
    segments
}

/// Drops a closing bracket left over from `"(feat. X)"`.
fn strip_unmatched_close(part: &str) -> &str {
    let mut p = part.trim();
    if let Some(s) = p.strip_suffix(')').filter(|s| !s.contains('(')) {
        p = s.trim();
    }
    if let Some(s) = p.strip_suffix(']').filter(|s| !s.contains('[')) {
        p = s.trim();
    }
    p
}

fn starts_with_ignore_ascii_case(s: &str, prefix: &str) -> bool {
    s.as_bytes()
        .get(..prefix.len())
        .is_some_and(|b| b.eq_ignore_ascii_case(prefix.as_bytes()))
}

/// Bands whose name is itself a comma list, compared after
/// [`normalize_group`]. Any other `"A, B & C"` is three artists.
const COMMA_GROUPS: &[&str] = &[
    "earth, wind & fire",
    "crosby, stills, nash & young",
    "crosby, stills & nash",
    "peter, paul & mary",
    "emerson, lake & palmer",
    "blood, sweat & tears",
    "dave dee, dozy, beaky, mick & tich",
];

/// Words after `&` that make it part of one band name (`"Mumford & Sons"`,
/// `"Bob Marley & The Wailers"`), not a list.
const GROUP_TAILS: &[&str] = &[
    "sons",
    "daughters",
    "friends",
    "co",
    "co.",
    "company",
    "brothers",
    "sisters",
];
const GROUP_TAIL_PREFIXES: &[&str] = &["the ", "his ", "her ", "their "];

/// Lowercase, `and` written as `&`, single spaces.
fn normalize_group(s: &str) -> String {
    s.to_lowercase()
        .split_whitespace()
        .map(|w| if w == "and" { "&" } else { w })
        .collect::<Vec<_>>()
        .join(" ")
}

/// Whether `"X & tail"` reads as one band (`tail` is the part after `&`).
fn is_group_tail(tail: &str) -> bool {
    let t = tail.trim().to_lowercase();
    GROUP_TAILS.contains(&t.as_str()) || GROUP_TAIL_PREFIXES.iter().any(|p| t.starts_with(p))
}

/// Splits one comma-separated name list, keeping group names whole. In a
/// list, the last `&` joins two more names (`"A, B & C"`), unless it is part
/// of a band name.
fn split_name_list(list: &str) -> Vec<String> {
    let whole = strip_unmatched_close(list);
    if COMMA_GROUPS.contains(&normalize_group(whole).as_str()) {
        return vec![whole.to_owned()];
    }
    let mut parts: Vec<String> = Vec::new();
    for part in list
        .split(',')
        .map(strip_unmatched_close)
        .filter(|p| !p.is_empty())
    {
        match parts.last_mut() {
            Some(prev) if starts_with_ignore_ascii_case(part, "the ") => {
                prev.push_str(", ");
                prev.push_str(part);
            }
            _ => parts.push(part.to_owned()),
        }
    }
    if parts.len() > 1
        && let Some(last) = parts.pop()
    {
        match last.rsplit_once(" & ") {
            Some((a, b)) if !a.trim().is_empty() && !b.trim().is_empty() && !is_group_tail(b) => {
                parts.push(a.trim().to_owned());
                parts.push(b.trim().to_owned());
            }
            _ => parts.push(last),
        }
    }
    parts
}

/// Extracts featured artist names embedded in a track title such as
/// `"Get Lucky (feat. Pharrell Williams & Nile Rodgers)"` or `"Song [ft. X]"`.
pub fn split_artists_with_title(raw_artist: &str, title: &str) -> Vec<String> {
    let mut parts = split_artists(raw_artist);
    let lower = title.to_lowercase();
    for marker in [
        "(feat.",
        "[feat.",
        "(feat ",
        "[feat ",
        "(ft.",
        "[ft.",
        "(ft ",
        "[ft ",
        "(featuring ",
        "[featuring ",
    ] {
        let Some(pos) = lower.find(marker) else {
            continue;
        };
        let rest = &title[pos + marker.len()..];
        let close = if marker.starts_with('(') { ')' } else { ']' };
        let inside = rest.split(close).next().unwrap_or(rest).trim();
        for featured in split_artists(inside) {
            if !parts
                .iter()
                .any(|existing| existing.eq_ignore_ascii_case(&featured))
            {
                parts.push(featured);
            }
        }
    }
    parts
}

pub fn sync_track_artists(conn: &Connection, track_id: i64, raw_artist: &str) -> Result<()> {
    sync_track_artists_with_title(conn, track_id, raw_artist, "")
}

pub fn sync_track_artists_with_title(
    conn: &Connection,
    track_id: i64,
    raw_artist: &str,
    title: &str,
) -> Result<()> {
    conn.execute("DELETE FROM track_artists WHERE track_id = ?1", [track_id])?;
    let mut st = conn.prepare_cached(
        "INSERT OR IGNORE INTO track_artists(track_id, artist, position)
         VALUES (?1, ?2, ?3)",
    )?;
    for (idx, name) in split_artists_with_title(raw_artist, title)
        .into_iter()
        .enumerate()
    {
        st.execute(rusqlite::params![track_id, name, idx as i64])?;
    }
    Ok(())
}

fn backfill_track_artists(conn: &Connection) -> Result<()> {
    let mut st = conn.prepare("SELECT id, artist, title FROM tracks")?;
    let rows: Vec<(i64, String, String)> = st
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
        .collect::<rusqlite::Result<_>>()?;
    for (id, artist, title) in rows {
        sync_track_artists_with_title(conn, id, &artist, &title)?;
    }
    Ok(())
}

pub fn search_artists_page(
    conn: &Connection,
    profile: ProfileId,
    offset: u64,
    limit: u64,
    query: &str,
) -> Result<Page<ArtistRow>> {
    let f = build_filter(query, |i| {
        format!("neofold(ta.artist) LIKE ?{i} ESCAPE '\\'")
    });
    let n = f.params.len();
    let count_sql = format!(
        "SELECT COUNT(DISTINCT ta.artist) FROM track_artists ta {}",
        f.where_sql
    );
    let pr = profile.0;
    // Page the artist names first (index-only scan of `track_artists`), then
    // compute counts and plays for those names only.
    let page_sql = format!(
        "WITH page(name) AS MATERIALIZED (
             SELECT MIN(ta.artist) FROM track_artists ta {}
             GROUP BY ta.artist
             ORDER BY MIN(ta.artist) COLLATE neoalpha
             LIMIT ?{} OFFSET ?{}
         )
         SELECT MIN(ta.artist),
                COUNT(DISTINCT ta.track_id) AS tracks_n,
                COUNT(DISTINCT t.album_id) AS albums_n,
                COALESCE(MAX(am.image), MAX(a.cover)),
                COALESCE((
                    SELECT SUM({PLAY_EXPR}) FROM listen_events e
                    WHERE e.profile_id = {pr} AND e.artist = ta.artist COLLATE NOCASE
                ), 0),
                COALESCE((
                    SELECT SUM(e.listened_ms) FROM listen_events e
                    WHERE e.profile_id = {pr} AND e.artist = ta.artist COLLATE NOCASE
                ), 0)
         FROM track_artists ta
         JOIN tracks t ON t.id = ta.track_id
         LEFT JOIN albums a ON a.id = t.album_id
         LEFT JOIN artists_meta am ON am.name_key = ta.artist
         WHERE ta.artist IN (SELECT name FROM page)
         GROUP BY ta.artist
         ORDER BY MIN(ta.artist) COLLATE neoalpha",
        f.where_sql,
        n + 1,
        n + 2
    );
    query_page(conn, &count_sql, &page_sql, f.params, offset, limit, |r| {
        Ok(ArtistRow {
            name: r.get(0)?,
            track_count: r.get::<_, i64>(1)?.max(0) as u32,
            album_count: r.get::<_, i64>(2)?.max(0) as u32,
            cover: r.get(3)?,
            play_count: u64_col(r, 4)?,
            listened_ms: u64_col(r, 5)?,
        })
    })
}

/// Distinct artist names in the library, sorted A to Z.
pub fn all_artist_names(conn: &Connection) -> Result<Vec<String>> {
    let mut st = conn.prepare(
        "SELECT MIN(ta.artist)
         FROM track_artists ta
         GROUP BY ta.artist
         ORDER BY MIN(ta.artist) COLLATE neoalpha",
    )?;
    let rows = st.query_map([], |r| r.get(0))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

pub fn artist_meta(conn: &Connection, name: &str) -> Result<Option<ArtistMeta>> {
    conn.query_row(
        "SELECT display, image, bio, fetched_at, online_albums_json
         FROM artists_meta
         WHERE name_key = ?1 COLLATE NOCASE",
        [name],
        |r| {
            Ok(ArtistMeta {
                name: r.get(0)?,
                image: r.get(1)?,
                bio: r.get(2)?,
                fetched_at: r.get(3)?,
                online_albums_json: r.get(4)?,
            })
        },
    )
    .optional()
    .map_err(Into::into)
}

pub fn save_artist_online_albums(
    conn: &Connection,
    name: &str,
    albums_json: &str,
    fetched_at: i64,
) -> Result<()> {
    conn.execute(
        "INSERT INTO artists_meta(name_key, display, online_albums_json, fetched_at)
         VALUES (?1, ?1, ?2, ?3)
         ON CONFLICT(name_key) DO UPDATE SET
            display = excluded.display,
            online_albums_json = excluded.online_albums_json,
            fetched_at = excluded.fetched_at",
        rusqlite::params![name, albums_json, fetched_at],
    )?;
    Ok(())
}

pub fn save_artist_meta(
    conn: &Connection,
    name: &str,
    image: Option<&str>,
    bio: Option<&str>,
    fetched_at: i64,
) -> Result<ArtistMeta> {
    let existing_image = artist_meta(conn, name)?.and_then(|m| m.image);
    let effective_image = match (existing_image.as_deref(), image) {
        // Never overwrite a user-chosen `custom_` artist portrait with an
        // auto-fetched image unless the user explicitly cleared it first.
        (Some(prev), Some(next))
            if is_custom_album_cover_path(prev) && !is_custom_album_cover_path(next) =>
        {
            Some(prev)
        }
        (_, other) => other,
    };
    conn.execute(
        "INSERT INTO artists_meta(name_key, display, image, bio, fetched_at)
         VALUES (?1, ?1, ?2, ?3, ?4)
         ON CONFLICT(name_key) DO UPDATE SET
            display = excluded.display,
            image = COALESCE(excluded.image, image),
            bio = COALESCE(excluded.bio, bio),
            fetched_at = excluded.fetched_at",
        rusqlite::params![name, effective_image, bio, fetched_at],
    )?;
    artist_meta(conn, name)?.ok_or_else(|| super::LibraryError::Other("meta save failed".into()))
}

pub fn clear_artist_image(conn: &Connection, name: &str) -> Result<()> {
    conn.execute(
        "UPDATE artists_meta SET image = NULL WHERE name_key = ?1",
        [name],
    )?;
    Ok(())
}

pub fn artist_queue_tracks(conn: &Connection, name: &str) -> Result<Vec<Track>> {
    let mut st = conn.prepare(
        "SELECT t.path, t.title, t.artist
         FROM track_artists ta
         JOIN tracks t ON t.id = ta.track_id
         LEFT JOIN albums a ON a.id = t.album_id
         WHERE ta.artist = ?1 COLLATE NOCASE
         ORDER BY COALESCE(a.year, 0) DESC, a.title COLLATE NOCASE,
                  t.disc_no, t.track_no, t.title COLLATE NOCASE, t.id",
    )?;
    let rows = st.query_map([name], queue_track)?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

pub fn artist_profile(conn: &Connection, profile: ProfileId, name: &str) -> Result<ArtistProfile> {
    let ts = track_select(profile);
    let pr = profile.0;
    let mut tr_st = conn.prepare(&format!(
        "{ts}
         JOIN track_artists ta ON ta.track_id = t.id
         WHERE ta.artist = ?1 COLLATE NOCASE
         ORDER BY COALESCE(a.year, 0) DESC, a.title COLLATE NOCASE,
                  t.disc_no, t.track_no, t.title COLLATE NOCASE, t.id"
    ))?;
    let tracks = tr_st
        .query_map([name], track_row)?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    let mut al_st = conn.prepare(&format!(
        "{ALBUM_SELECT}
         WHERE a.album_artist = ?1 COLLATE NOCASE
            OR EXISTS (
                SELECT 1 FROM tracks t
                JOIN track_artists ta ON ta.track_id = t.id
                WHERE t.album_id = a.id AND ta.artist = ?1 COLLATE NOCASE
            )
         ORDER BY COALESCE(a.year, 0) DESC, a.title COLLATE NOCASE, a.id"
    ))?;
    let albums = al_st
        .query_map([name], album_row)?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    let mut pop_st = conn.prepare(&format!(
        "SELECT t.id, t.title, t.artist, COALESCE(a.title, ''), t.album_id,
                t.track_no, t.disc_no, t.year, t.duration_ms, t.path, a.cover,
                COALESCE(SUM({PLAY_EXPR}), 0) AS plays,
                COALESCE(SUM(e.listened_ms), 0) AS total_ms
         FROM track_artists ta
         JOIN tracks t ON t.id = ta.track_id
         LEFT JOIN albums a ON a.id = t.album_id
         LEFT JOIN listen_events e ON e.track_id = t.id AND e.profile_id = {pr}
         WHERE ta.artist = ?1 COLLATE NOCASE
         GROUP BY t.id
         ORDER BY plays DESC, total_ms DESC, t.disc_no, t.track_no, t.title COLLATE NOCASE
         LIMIT 10"
    ))?;
    let popular_tracks = pop_st
        .query_map([name], |r| {
            let track = track_row(r)?;
            let play_count = u64_col(r, 11)?;
            let listened_ms = u64_col(r, 12)?;
            Ok(ArtistTopTrack {
                track,
                play_count,
                listened_ms,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    let (play_count, listened_ms): (u64, u64) = conn.query_row(
        &format!(
            "SELECT COALESCE(SUM({PLAY_EXPR}), 0), COALESCE(SUM(e.listened_ms), 0)
             FROM listen_events e
             WHERE e.profile_id = {pr}
               AND (e.artist = ?1 COLLATE NOCASE
                OR e.track_id IN (
                    SELECT ta.track_id FROM track_artists ta
                    WHERE ta.artist = ?1 COLLATE NOCASE
                ))"
        ),
        [name],
        |r| Ok((u64_col(r, 0)?, u64_col(r, 1)?)),
    )?;

    let mut gen_st = conn.prepare(
        "SELECT TRIM(t.genre) AS g, COUNT(*) AS n
         FROM track_artists ta
         JOIN tracks t ON t.id = ta.track_id
         WHERE ta.artist = ?1 COLLATE NOCASE AND TRIM(COALESCE(t.genre, '')) != ''
         GROUP BY LOWER(TRIM(t.genre))
         ORDER BY n DESC, g COLLATE NOCASE
         LIMIT 5",
    )?;
    let genres = gen_st
        .query_map([name], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    let meta = artist_meta(conn, name)?;
    let canonical = tracks
        .first()
        .and_then(|t| {
            split_artists_with_title(&t.artist, &t.title)
                .into_iter()
                .find(|a| a.eq_ignore_ascii_case(name))
        })
        .or_else(|| meta.as_ref().map(|m| m.name.clone()))
        .unwrap_or_else(|| name.to_owned());

    let total_duration_ms: u64 = tracks.iter().filter_map(|t| t.duration_ms).sum();
    let fallback_cover = albums
        .iter()
        .find_map(|a| a.cover.clone())
        .or_else(|| tracks.iter().find_map(|t| t.cover.clone()));

    Ok(ArtistProfile {
        name: canonical,
        track_count: tracks.len() as u32,
        album_count: albums.len() as u32,
        total_duration_ms,
        genres,
        play_count,
        listened_ms,
        image: meta.as_ref().and_then(|m| m.image.clone()),
        bio: meta.as_ref().and_then(|m| m.bio.clone()),
        fetched_at: meta.as_ref().map(|m| m.fetched_at),
        fallback_cover,
        popular_tracks,
        albums,
        tracks,
        online_albums_json: meta.and_then(|m| m.online_albums_json),
    })
}

const GENRE_FILTER: &str = "LOWER(TRIM(COALESCE(t.genre, ''))) = LOWER(TRIM(?1))";
const GENRE_TRACK_ORDER: &str = "t.artist COLLATE NOCASE, COALESCE(a.title, '') COLLATE NOCASE, t.disc_no, t.track_no, t.title COLLATE NOCASE, t.id";

pub fn genres(conn: &Connection) -> Result<Vec<GenreRow>> {
    let mut st = conn.prepare(
        "SELECT MIN(TRIM(t.genre)) AS name,
                COUNT(*) AS track_count,
                MAX(CASE WHEN a.cover IS NOT NULL AND a.cover != '' THEN a.cover END) AS cover
         FROM tracks t
         LEFT JOIN albums a ON a.id = t.album_id
         WHERE TRIM(COALESCE(t.genre, '')) != ''
         GROUP BY LOWER(TRIM(t.genre))
         ORDER BY track_count DESC, name COLLATE NOCASE",
    )?;
    let rows = st.query_map([], |r| {
        Ok(GenreRow {
            name: r.get(0)?,
            track_count: r.get::<_, i64>(1)?.try_into().unwrap_or(u32::MAX),
            cover: r.get(2)?,
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
}

pub fn genre_detail(conn: &Connection, name: &str) -> Result<GenreDetail> {
    let (track_count, duration_ms): (i64, i64) = conn.query_row(
        &format!(
            "SELECT COUNT(*), COALESCE(SUM(t.duration_ms), 0) FROM tracks t WHERE {GENRE_FILTER}"
        ),
        [name],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;

    let mut al_st = conn.prepare(&format!(
        "{ALBUM_SELECT}
         WHERE EXISTS (SELECT 1 FROM tracks t WHERE t.album_id = a.id AND {GENRE_FILTER})
         ORDER BY COALESCE(a.year, 0) DESC, a.title COLLATE NOCASE, a.id"
    ))?;
    let albums = al_st
        .query_map([name], album_row)?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    let canonical = conn
        .query_row(
            &format!("SELECT TRIM(t.genre) FROM tracks t WHERE {GENRE_FILTER} LIMIT 1"),
            [name],
            |r| r.get::<_, String>(0),
        )
        .optional()?
        .unwrap_or_else(|| name.trim().to_owned());

    Ok(GenreDetail {
        name: canonical,
        albums,
        track_count: u32::try_from(track_count).unwrap_or(u32::MAX),
        duration_ms: u64::try_from(duration_ms).unwrap_or(0),
    })
}

/// One page of a genre's tracks, in queue order (see `genre_queue_tracks`).
pub fn genre_tracks_page(
    conn: &Connection,
    profile: ProfileId,
    name: &str,
    offset: u64,
    limit: u64,
) -> Result<Page<TrackRow>> {
    let ts = track_select(profile);
    query_page(
        conn,
        &format!("SELECT COUNT(*) FROM tracks t WHERE {GENRE_FILTER}"),
        &format!("{ts} WHERE {GENRE_FILTER} ORDER BY {GENRE_TRACK_ORDER} LIMIT ?2 OFFSET ?3"),
        vec![name.to_owned()],
        offset,
        limit,
        track_row,
    )
}

pub fn genre_queue_tracks(conn: &Connection, name: &str) -> Result<Vec<Track>> {
    let mut st = conn.prepare(&format!(
        "SELECT t.path, t.title, t.artist
         FROM tracks t
         LEFT JOIN albums a ON a.id = t.album_id
         WHERE {GENRE_FILTER}
         ORDER BY {GENRE_TRACK_ORDER}"
    ))?;
    let rows = st.query_map([name], queue_track)?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

// ---------------------------------------------------------------------
// Tag history (undo for automatic metadata matching)
// ---------------------------------------------------------------------

/// One saved "before" state of a track's tags.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TagHistoryRow {
    pub id: i64,
    pub batch_id: i64,
    pub track_id: Option<i64>,
    pub path: String,
    pub old_json: String,
}

/// A fresh batch id (one per apply call).
pub fn next_tag_batch_id(conn: &Connection) -> Result<i64> {
    let max: Option<i64> =
        conn.query_row("SELECT MAX(batch_id) FROM tag_history", [], |r| r.get(0))?;
    Ok(max.unwrap_or(0) + 1)
}

pub fn insert_tag_history(
    conn: &Connection,
    batch_id: i64,
    track_id: Option<i64>,
    path: &str,
    saved_at: i64,
    old_json: &str,
) -> Result<i64> {
    conn.execute(
        "INSERT INTO tag_history(batch_id, track_id, path, saved_at, old_json)
         VALUES (?1, ?2, ?3, ?4, ?5)",
        rusqlite::params![batch_id, track_id, path, saved_at, old_json],
    )?;
    Ok(conn.last_insert_rowid())
}

pub fn delete_tag_history_row(conn: &Connection, id: i64) -> Result<()> {
    conn.execute("DELETE FROM tag_history WHERE id = ?1", [id])?;
    Ok(())
}

pub fn tag_history_batch(conn: &Connection, batch_id: i64) -> Result<Vec<TagHistoryRow>> {
    let mut st = conn.prepare(
        "SELECT id, batch_id, track_id, path, old_json FROM tag_history
         WHERE batch_id = ?1 ORDER BY id",
    )?;
    let rows = st.query_map([batch_id], |r| {
        Ok(TagHistoryRow {
            id: r.get(0)?,
            batch_id: r.get(1)?,
            track_id: r.get(2)?,
            path: r.get(3)?,
            old_json: r.get(4)?,
        })
    })?;
    Ok(rows.collect::<std::result::Result<_, _>>()?)
}

/// Id of the library track stored for `path`.
pub fn track_id_by_path(conn: &Connection, path: &str) -> Result<Option<i64>> {
    Ok(conn
        .query_row("SELECT id FROM tracks WHERE path = ?1", [path], |r| {
            r.get(0)
        })
        .optional()?)
}

/// Album row of the album a track currently belongs to.
pub fn track_album(conn: &Connection, track_id: i64) -> Result<Option<AlbumRow>> {
    Ok(conn
        .query_row(
            &format!("{ALBUM_SELECT} WHERE a.id = (SELECT album_id FROM tracks WHERE id = ?1)"),
            [track_id],
            album_row,
        )
        .optional()?)
}

/// One track by id, in the same shape as album listings.
pub fn track_by_id(
    conn: &Connection,
    profile: ProfileId,
    track_id: i64,
) -> Result<Option<TrackRow>> {
    Ok(conn
        .query_row(
            &format!("{} WHERE t.id = ?1", track_select(profile)),
            [track_id],
            track_row,
        )
        .optional()?)
}

/// One track by filesystem path, in the same shape as album listings.
pub fn track_row_by_path(
    conn: &Connection,
    profile: ProfileId,
    path: &str,
) -> Result<Option<TrackRow>> {
    Ok(conn
        .query_row(
            &format!("{} WHERE t.path = ?1", track_select(profile)),
            [path],
            track_row,
        )
        .optional()?)
}

pub fn is_custom_album_cover_path(path: &str) -> bool {
    let name = path.rsplit(['/', '\\']).next().unwrap_or(path);
    name.starts_with("custom_")
}

pub fn set_album_cover(conn: &Connection, album_id: i64, cover: &str) -> Result<Option<String>> {
    let old: Option<String> = conn
        .query_row("SELECT cover FROM albums WHERE id = ?1", [album_id], |r| {
            r.get(0)
        })
        .optional()?
        .flatten();
    let updated = conn.execute(
        "UPDATE albums SET cover = ?1 WHERE id = ?2",
        rusqlite::params![cover, album_id],
    )?;
    if updated == 0 {
        return Err(super::LibraryError::NotFound(format!("album {album_id}")));
    }
    Ok(old)
}

pub fn clear_album_cover(conn: &Connection, album_id: i64) -> Result<Option<String>> {
    let old: Option<String> = conn
        .query_row("SELECT cover FROM albums WHERE id = ?1", [album_id], |r| {
            r.get(0)
        })
        .optional()?
        .flatten();
    let updated = conn.execute("UPDATE albums SET cover = NULL WHERE id = ?1", [album_id])?;
    if updated == 0 {
        return Err(super::LibraryError::NotFound(format!("album {album_id}")));
    }
    Ok(old)
}

// ---------------------------------------------------------------------
// Home feed & local rule-based dynamic mixes
// ---------------------------------------------------------------------

const SECS_PER_DAY: i64 = 86_400;
const MIN_MIX_TRACKS: usize = 3;
const MIX_LIMIT: i64 = 25;

const MIX_DAYLIST: &str = "daylist";
const MIX_WEEKLY_FAVORITES: &str = "weekly-favorites";
const MIX_ON_REPEAT: &str = "on-repeat";
const MIX_REDISCOVER: &str = "rediscover";
const MIX_FOCUS: &str = "focus-mix";

fn mix_album_covers(tracks: &[TrackRow]) -> Vec<String> {
    let mut seen = HashSet::new();
    let mut covers = Vec::with_capacity(4);
    for t in tracks {
        if let Some(c) = t.cover.as_deref()
            && !c.is_empty()
            && seen.insert(c.to_string())
        {
            covers.push(c.to_string());
            if covers.len() == 4 {
                break;
            }
        }
    }
    covers
}

fn build_mix_meta(
    id: &str,
    kind: &str,
    title_key: &str,
    subject: Option<String>,
    subtitle_key: &str,
    tracks: &[TrackRow],
) -> DynamicMix {
    DynamicMix {
        id: id.to_string(),
        kind: kind.to_string(),
        title_key: title_key.to_string(),
        subject,
        subject_kind: None,
        subtitle_key: subtitle_key.to_string(),
        track_count: u32::try_from(tracks.len()).unwrap_or(u32::MAX),
        album_covers: mix_album_covers(tracks),
    }
}

fn daily_rank(track_id: i64, day_seed: i64) -> u64 {
    let mut x = (track_id as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15)
        ^ (day_seed as u64).wrapping_add(0xBF58_476D_1CE4_E5B9);
    x ^= x >> 30;
    x = x.wrapping_mul(0xBF58_476D_1CE4_E5B9);
    x ^= x >> 27;
    x = x.wrapping_mul(0x94D0_49BB_1331_11EB);
    x ^ (x >> 31)
}

fn has_listen_history(conn: &Connection, profile: ProfileId) -> Result<bool> {
    let pr = profile.0;
    let exists: bool = conn.query_row(
        &format!(
            "SELECT EXISTS(SELECT 1 FROM listen_events e WHERE e.profile_id = {pr} AND {PLAY_EXPR} = 1)"
        ),
        [],
        |r| r.get(0),
    )?;
    Ok(exists)
}

/// The most recent distinct keys (track or album ids) among this profile's
/// plays, newest first, ties by key descending. Walks the plays from the
/// newest and stops once `limit` keys are known and the next play is older
/// than the last of them, so it never touches the whole history.
/// `key_of` maps a resolved track id to the key (or `None` to skip it).
fn recent_play_keys(
    conn: &Connection,
    profile: ProfileId,
    limit: usize,
    key_of: &mut dyn FnMut(i64) -> Result<Option<i64>>,
) -> Result<Vec<(i64, i64)>> {
    let pr = profile.0;
    let mut st = conn.prepare(&format!(
        "SELECT e.track_id, e.started_at, CASE WHEN e.track_id IS NULL THEN e.path END
         FROM listen_events e
         WHERE e.profile_id = {pr} AND {PLAY_EXPR} = 1
         ORDER BY e.started_at DESC"
    ))?;
    let mut path_st = conn.prepare("SELECT id FROM tracks WHERE path = ?1")?;
    let mut rows = st.query([])?;
    let mut seen: HashMap<i64, i64> = HashMap::new();
    // `started_at` of the newest play of the `limit`-th key so far.
    let mut cutoff: Option<i64> = None;
    while let Some(r) = rows.next()? {
        let started: i64 = r.get(1)?;
        if let Some(c) = cutoff
            && started < c
        {
            break;
        }
        let tid = match r.get::<_, Option<i64>>(0)? {
            Some(id) => Some(id),
            None => {
                let path: Option<String> = r.get(2)?;
                match path {
                    Some(p) => path_st.query_row([p], |x| x.get(0)).optional()?,
                    None => None,
                }
            }
        };
        let Some(tid) = tid else { continue };
        let Some(key) = key_of(tid)? else { continue };
        // Rows come newest first, so the first sighting is the newest play.
        seen.entry(key).or_insert(started);
        if cutoff.is_none() && seen.len() >= limit {
            let mut times: Vec<i64> = seen.values().copied().collect();
            times.sort_unstable_by(|a, b| b.cmp(a));
            cutoff = times.get(limit - 1).copied();
        }
    }
    let mut out: Vec<(i64, i64)> = seen.into_iter().collect();
    out.sort_by(|a, b| b.1.cmp(&a.1).then(b.0.cmp(&a.0)));
    out.truncate(limit);
    Ok(out)
}

fn recently_played_tracks(
    conn: &Connection,
    profile: ProfileId,
    limit: i64,
) -> Result<Vec<RecentTrack>> {
    let keys = recent_play_keys(
        conn,
        profile,
        usize::try_from(limit).unwrap_or(0),
        &mut |tid| Ok(Some(tid)),
    )?;
    let mut st = conn.prepare(
        "SELECT t.id, t.title, t.artist, COALESCE(a.title, ''), t.album_id,
                t.track_no, t.disc_no, t.year, t.duration_ms, t.path, a.cover
         FROM tracks t LEFT JOIN albums a ON a.id = t.album_id
         WHERE t.id = ?1",
    )?;
    let mut out = Vec::with_capacity(keys.len());
    for (id, started_at) in keys {
        // A play whose track row is gone resolves to nothing, as the join did.
        if let Some(track) = st.query_row([id], track_row).optional()? {
            out.push(RecentTrack { track, started_at });
        }
    }
    Ok(out)
}

fn recently_played_albums(
    conn: &Connection,
    profile: ProfileId,
    limit: i64,
) -> Result<Vec<AlbumRow>> {
    let mut album_of = conn.prepare("SELECT album_id FROM tracks WHERE id = ?1")?;
    let keys = recent_play_keys(
        conn,
        profile,
        usize::try_from(limit).unwrap_or(0),
        &mut |tid| {
            Ok(album_of
                .query_row([tid], |r| r.get::<_, Option<i64>>(0))
                .optional()?
                .flatten())
        },
    )?;
    let mut st = conn.prepare(&format!("{ALBUM_SELECT} WHERE a.id = ?1"))?;
    let mut out = Vec::with_capacity(keys.len());
    for (id, _) in keys {
        if let Some(album) = st.query_row([id], album_row).optional()? {
            out.push(album);
        }
    }
    Ok(out)
}

fn recently_added_albums(conn: &Connection, limit: i64) -> Result<Vec<AlbumRow>> {
    let mut st = conn.prepare(&format!(
        "{ALBUM_SELECT}
         ORDER BY (SELECT COALESCE(MAX(t.added_at), 0) FROM tracks t WHERE t.album_id = a.id) DESC,
                  a.id DESC
         LIMIT ?1"
    ))?;
    let rows = st.query_map([limit], album_row)?;
    Ok(rows.collect::<std::result::Result<_, _>>()?)
}

/// The profile's events since `?{since}` with the track resolved: by id, or
/// by path when the id was lost. Written as two selects so the (many) events
/// with a track id are read from the covering index alone; only the few
/// without one touch the table.
fn resolved_events_cte(pr: i64, since: usize) -> String {
    format!(
        "ev(tid, started_at, completed, listened_ms, skipped) AS (
             SELECT e.track_id, e.started_at, e.completed, e.listened_ms, e.skipped
             FROM listen_events e
             WHERE e.profile_id = {pr} AND e.started_at >= ?{since} AND e.track_id IS NOT NULL
             UNION ALL
             SELECT tp.id, e.started_at, e.completed, e.listened_ms, e.skipped
             FROM listen_events e JOIN tracks tp ON tp.path = e.path
             WHERE e.profile_id = {pr} AND e.started_at >= ?{since} AND e.track_id IS NULL
         )"
    )
}

/// Plain track rows (no play count) for `ids`, in the order of `ids`.
fn plain_tracks_by_ids_in_order(conn: &Connection, ids: &[i64]) -> Result<Vec<TrackRow>> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    let list = ids.iter().map(i64::to_string).collect::<Vec<_>>().join(",");
    let mut st = conn.prepare(&format!(
        "SELECT t.id, t.title, t.artist, COALESCE(a.title, ''), t.album_id,
                t.track_no, t.disc_no, t.year, t.duration_ms, t.path, a.cover
         FROM tracks t LEFT JOIN albums a ON a.id = t.album_id
         WHERE t.id IN ({list})"
    ))?;
    let mut by_id: HashMap<i64, TrackRow> = st
        .query_map([], track_row)?
        .map(|r| r.map(|t| (t.id, t)))
        .collect::<rusqlite::Result<_>>()?;
    Ok(ids.iter().filter_map(|id| by_id.remove(id)).collect())
}

fn weekly_favorites_tracks(
    conn: &Connection,
    profile: ProfileId,
    now: i64,
) -> Result<Vec<TrackRow>> {
    let since = now.saturating_sub(7 * SECS_PER_DAY);
    let cte = resolved_events_cte(profile.0, 1);
    let sql = format!(
        "WITH {cte}
         SELECT ev.tid
         FROM ev JOIN tracks t ON t.id = ev.tid
         GROUP BY ev.tid
         HAVING SUM(
             ev.completed * 3.0
             + MIN(ev.listened_ms, 600000) / 30000.0
             - ev.skipped * 2.0
         ) > 0
           AND SUM(CASE WHEN ev.completed = 1 OR ev.listened_ms >= 15000 THEN 1 ELSE 0 END) >= 1
         ORDER BY SUM(
             ev.completed * 3.0
             + MIN(ev.listened_ms, 600000) / 30000.0
             - ev.skipped * 2.0
         ) DESC,
         MAX(ev.started_at) DESC,
         ev.tid ASC
         LIMIT ?2"
    );
    let mut st = conn.prepare(&sql)?;
    let ids = st
        .query_map(rusqlite::params![since, MIX_LIMIT], |r| r.get::<_, i64>(0))?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    plain_tracks_by_ids_in_order(conn, &ids)
}

fn on_repeat_tracks(conn: &Connection, profile: ProfileId, now: i64) -> Result<Vec<TrackRow>> {
    let since = now.saturating_sub(30 * SECS_PER_DAY);
    let cte = resolved_events_cte(profile.0, 1);
    let play = "CASE WHEN ev.completed = 1 OR ev.listened_ms >= 15000 THEN 1 ELSE 0 END";
    let sql = format!(
        "WITH {cte}
         SELECT ev.tid
         FROM ev JOIN tracks t ON t.id = ev.tid
         GROUP BY ev.tid
         HAVING SUM({play}) >= 2
         ORDER BY SUM({play}) DESC, SUM(ev.listened_ms) DESC, MAX(ev.started_at) DESC, ev.tid ASC
         LIMIT ?2"
    );
    let mut st = conn.prepare(&sql)?;
    let ids = st
        .query_map(rusqlite::params![since, MIX_LIMIT], |r| r.get::<_, i64>(0))?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    plain_tracks_by_ids_in_order(conn, &ids)
}

fn rediscover_tracks(conn: &Connection, profile: ProfileId, now: i64) -> Result<Vec<TrackRow>> {
    let recent_cutoff = now.saturating_sub(30 * SECS_PER_DAY);
    let pr = profile.0;
    // Set-based: candidates are favourites plus tracks with a real listen,
    // minus tracks played since the cutoff. Events match a track by id, or
    // by path when the id was lost.
    let sql = format!(
        "WITH liked(id) AS (
             SELECT f.track_id FROM favorites f WHERE f.profile_id = {pr}
             UNION
             SELECT e.track_id FROM listen_events e
             WHERE e.profile_id = {pr} AND e.track_id IS NOT NULL
               AND (e.completed = 1 OR e.listened_ms >= 30000)
             UNION
             SELECT tp.id FROM listen_events e JOIN tracks tp ON tp.path = e.path
             WHERE e.profile_id = {pr} AND e.track_id IS NULL
               AND (e.completed = 1 OR e.listened_ms >= 30000)
         ),
         recent(id) AS (
             SELECT e.track_id FROM listen_events e
             WHERE e.profile_id = {pr} AND e.started_at >= ?1
               AND e.track_id IS NOT NULL AND {PLAY_EXPR} = 1
             UNION
             SELECT tp.id FROM listen_events e JOIN tracks tp ON tp.path = e.path
             WHERE e.profile_id = {pr} AND e.started_at >= ?1
               AND e.track_id IS NULL AND {PLAY_EXPR} = 1
         )
         SELECT t.id FROM tracks t
         WHERE t.id IN (SELECT id FROM liked) AND t.id NOT IN (SELECT id FROM recent)"
    );
    let mut st = conn.prepare(&sql)?;
    let mut ids = st
        .query_map([recent_cutoff], |r| r.get::<_, i64>(0))?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    let day_seed = now.div_euclid(SECS_PER_DAY);
    ids.sort_by_key(|id| daily_rank(*id, day_seed));
    ids.truncate(MIX_LIMIT as usize);
    tracks_by_ids_in_order(conn, profile, &ids)
}

/// Full track rows (with plays) for `ids`, in the order of `ids`. Missing
/// ids are skipped. Used after the ids were chosen with cheap queries so the
/// per-row play counts are computed for the final handful only.
fn tracks_by_ids_in_order(
    conn: &Connection,
    profile: ProfileId,
    ids: &[i64],
) -> Result<Vec<TrackRow>> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    let ts = track_select(profile);
    let list = ids.iter().map(i64::to_string).collect::<Vec<_>>().join(",");
    let mut st = conn.prepare(&format!("{ts} WHERE t.id IN ({list})"))?;
    let mut by_id: HashMap<i64, TrackRow> = st
        .query_map([], track_row)?
        .map(|r| r.map(|t| (t.id, t)))
        .collect::<rusqlite::Result<_>>()?;
    Ok(ids.iter().filter_map(|id| by_id.remove(id)).collect())
}

/// Per-track focus score over the window `?2` (a CTE for the queries that
/// rank a mix's candidates). Events match a track by id, or by path when
/// the id was lost.
fn focus_scores_cte(pr: i64) -> String {
    let ev = resolved_events_cte(pr, 2);
    format!(
        "WITH {ev},
         focus_score(tid, score) AS (
             SELECT tid, SUM(completed * 2 + listened_ms / 30000.0 - skipped)
             FROM ev GROUP BY tid
         )"
    )
}

fn focus_mix_data(
    conn: &Connection,
    profile: ProfileId,
    now: i64,
) -> Result<Option<(String, &'static str, Vec<TrackRow>)>> {
    let since = now.saturating_sub(14 * SECS_PER_DAY);
    let pr = profile.0;
    let top_artist: Option<String> = conn
        .query_row(
            &format!(
                "WITH {ev}
             SELECT ta.artist
             FROM ev
             JOIN track_artists ta ON ta.track_id = ev.tid
             WHERE ev.skipped = 0
               AND TRIM(ta.artist) != ''
             GROUP BY ta.artist COLLATE NOCASE
             HAVING (
                 SELECT COUNT(DISTINCT ta2.track_id)
                 FROM track_artists ta2
                 WHERE ta2.artist = ta.artist
             ) >= ?2
             ORDER BY SUM(ev.listened_ms) DESC, COUNT(*) DESC
             LIMIT 1",
                ev = resolved_events_cte(pr, 1)
            ),
            rusqlite::params![since, MIN_MIX_TRACKS as i64],
            |r| r.get(0),
        )
        .optional()?;

    if let Some(artist) = top_artist {
        let mut st = conn.prepare(&format!(
            "{FOCUS_SCORES_CTE}
             SELECT t.id FROM tracks t LEFT JOIN focus_score fs ON fs.tid = t.id
             WHERE EXISTS (
                 SELECT 1 FROM track_artists ta
                 WHERE ta.track_id = t.id AND ta.artist = ?1 COLLATE NOCASE
             )
             ORDER BY COALESCE(fs.score, 0) DESC, t.added_at DESC, t.id ASC
             LIMIT ?3",
            FOCUS_SCORES_CTE = focus_scores_cte(pr)
        ))?;
        let ids = st
            .query_map(rusqlite::params![&artist, since, MIX_LIMIT], |r| {
                r.get::<_, i64>(0)
            })?
            .collect::<std::result::Result<Vec<_>, _>>()?;
        let tracks = tracks_by_ids_in_order(conn, profile, &ids)?;
        if tracks.len() >= MIN_MIX_TRACKS {
            return Ok(Some((artist, "artist", tracks)));
        }
    }

    let top_genre: Option<String> = conn
        .query_row(
            &format!(
                "WITH genre_counts AS (
                 SELECT TRIM(genre) AS g, COUNT(*) AS n
                 FROM tracks
                 WHERE genre IS NOT NULL AND TRIM(genre) != ''
                 GROUP BY TRIM(genre) COLLATE NOCASE
             )
             SELECT TRIM(t.genre)
             FROM listen_events e
             LEFT JOIN tracks tp ON e.track_id IS NULL AND tp.path = e.path
             JOIN tracks t ON t.id = COALESCE(e.track_id, tp.id)
             JOIN genre_counts gc ON gc.g = TRIM(t.genre) COLLATE NOCASE AND gc.n >= ?2
             WHERE e.profile_id = {pr}
               AND e.started_at >= ?1
               AND e.skipped = 0
               AND t.genre IS NOT NULL AND TRIM(t.genre) != ''
             GROUP BY TRIM(t.genre) COLLATE NOCASE
             ORDER BY SUM(e.listened_ms) DESC, COUNT(*) DESC
             LIMIT 1"
            ),
            rusqlite::params![since, MIN_MIX_TRACKS as i64],
            |r| r.get(0),
        )
        .optional()?;

    if let Some(genre) = top_genre {
        let mut st = conn.prepare(&format!(
            "{FOCUS_SCORES_CTE}
             SELECT t.id FROM tracks t LEFT JOIN focus_score fs ON fs.tid = t.id
             WHERE TRIM(COALESCE(t.genre, '')) = ?1 COLLATE NOCASE
             ORDER BY COALESCE(fs.score, 0) DESC, t.added_at DESC, t.id ASC
             LIMIT ?3",
            FOCUS_SCORES_CTE = focus_scores_cte(pr)
        ))?;
        let ids = st
            .query_map(rusqlite::params![&genre, since, MIX_LIMIT], |r| {
                r.get::<_, i64>(0)
            })?
            .collect::<std::result::Result<Vec<_>, _>>()?;
        let tracks = tracks_by_ids_in_order(conn, profile, &ids)?;
        if tracks.len() >= MIN_MIX_TRACKS {
            return Ok(Some((genre, "genre", tracks)));
        }
    }

    Ok(None)
}

fn daylist_slot(hour: i64) -> (&'static str, i64, i64, u64) {
    match hour {
        5..=11 => ("morning", 5, 11, 1),
        12..=16 => ("afternoon", 12, 16, 2),
        17..=21 => ("evening", 17, 21, 3),
        _ => ("late_night", 22, 4, 4),
    }
}

/// Time-of-day + weekday/weekend dynamic mix built from `listen_events.started_at`.
///
/// Events in the same local time-of-day window (Morning / Afternoon / Evening /
/// Late Night) are scored by completion and listen time, with a 1.5x boost when
/// the weekday/weekend class matches today.
fn daylist_data(
    conn: &Connection,
    profile: ProfileId,
    now: i64,
) -> Result<Option<(&'static str, &'static str, Vec<TrackRow>)>> {
    let (local_hour, local_dow): (i64, i64) = conn.query_row(
        "SELECT CAST(strftime('%H', ?1, 'unixepoch', 'localtime') AS INTEGER),
                CAST(strftime('%w', ?1, 'unixepoch', 'localtime') AS INTEGER)",
        [now],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let (slot_key, start_h, end_h, slot_seed) = daylist_slot(local_hour);
    let is_weekend = local_dow == 0 || local_dow == 6;
    let day_kind = if is_weekend { "weekend" } else { "weekday" };
    let since = now.saturating_sub(180 * SECS_PER_DAY);
    let pr = profile.0;

    let hour_cond = if start_h <= end_h {
        format!(
            "CAST(strftime('%H', e.started_at, 'unixepoch', 'localtime') AS INTEGER) BETWEEN {start_h} AND {end_h}"
        )
    } else {
        format!(
            "(CAST(strftime('%H', e.started_at, 'unixepoch', 'localtime') AS INTEGER) >= {start_h} \
             OR CAST(strftime('%H', e.started_at, 'unixepoch', 'localtime') AS INTEGER) <= {end_h})"
        )
    };
    let weekend_expr =
        "CAST(strftime('%w', e.started_at, 'unixepoch', 'localtime') AS INTEGER) IN (0, 6)";
    let day_weight = if is_weekend {
        format!("CASE WHEN {weekend_expr} THEN 1.5 ELSE 1.0 END")
    } else {
        format!("CASE WHEN {weekend_expr} THEN 1.0 ELSE 1.5 END")
    };

    let sql = format!(
        "WITH matched AS (
             SELECT COALESCE(e.track_id, tp.id) AS tid,
                    ({day_weight}) * (e.completed * 2.0 + e.listened_ms / 30000.0) AS score
             FROM listen_events e
             LEFT JOIN tracks tp ON e.track_id IS NULL AND tp.path = e.path
             WHERE e.profile_id = {pr}
               AND e.started_at >= ?1
               AND e.skipped = 0
               AND {PLAY_EXPR} = 1
               AND {hour_cond}
               AND COALESCE(e.track_id, tp.id) IS NOT NULL
         )
         SELECT m.tid, SUM(m.score) AS total_score
         FROM matched m
         JOIN tracks t ON t.id = m.tid
         WHERE COALESCE(t.hidden, 0) = 0
         GROUP BY m.tid
         ORDER BY total_score DESC
         LIMIT ?2"
    );
    let mut st = conn.prepare(&sql)?;
    let mut scored: Vec<(i64, f64)> = st
        .query_map(rusqlite::params![since, MIX_LIMIT * 2], |r| {
            Ok((r.get::<_, i64>(0)?, r.get::<_, f64>(1)?))
        })?
        .collect::<std::result::Result<Vec<_>, _>>()?;

    if scored.len() < MIN_MIX_TRACKS {
        return Ok(None);
    }

    // Apply a light daily deterministic tie-breaker within similar score bands
    // so the mix feels fresh each day without reshuffling on every home load.
    let day_seed = now.div_euclid(SECS_PER_DAY) ^ (slot_seed as i64);
    scored.sort_by(|(id_a, sc_a), (id_b, sc_b)| {
        let band_a = (*sc_a * 2.0).round() as i64;
        let band_b = (*sc_b * 2.0).round() as i64;
        band_b
            .cmp(&band_a)
            .then_with(|| daily_rank(*id_a, day_seed).cmp(&daily_rank(*id_b, day_seed)))
    });
    let ids: Vec<i64> = scored
        .into_iter()
        .take(MIX_LIMIT as usize)
        .map(|(id, _)| id)
        .collect();
    let tracks = tracks_by_ids_in_order(conn, profile, &ids)?;
    if tracks.len() < MIN_MIX_TRACKS {
        return Ok(None);
    }
    Ok(Some((slot_key, day_kind, tracks)))
}

fn mix_detail_for_id(
    conn: &Connection,
    profile: ProfileId,
    mix_id: &str,
    now: i64,
) -> Result<Option<HomeMixDetail>> {
    match mix_id {
        MIX_DAYLIST => {
            let Some((slot_key, day_kind, tracks)) = daylist_data(conn, profile, now)? else {
                return Ok(None);
            };
            let title = match slot_key {
                "morning" => "Morning Daylist",
                "afternoon" => "Afternoon Daylist",
                "evening" => "Evening Daylist",
                _ => "Late Night Daylist",
            };
            let mut mix = build_mix_meta(
                MIX_DAYLIST,
                MIX_DAYLIST,
                title,
                Some(slot_key.to_owned()),
                "Based on what you usually play at this time",
                &tracks,
            );
            mix.subject_kind = Some(day_kind.to_owned());
            Ok(Some(HomeMixDetail { mix, tracks }))
        }
        MIX_WEEKLY_FAVORITES => {
            let tracks = weekly_favorites_tracks(conn, profile, now)?;
            if tracks.len() < MIN_MIX_TRACKS {
                return Ok(None);
            }
            let mix = build_mix_meta(
                MIX_WEEKLY_FAVORITES,
                MIX_WEEKLY_FAVORITES,
                "Weekly Favorites",
                None,
                "Most played and finished over the last 7 days",
                &tracks,
            );
            Ok(Some(HomeMixDetail { mix, tracks }))
        }
        MIX_ON_REPEAT => {
            let tracks = on_repeat_tracks(conn, profile, now)?;
            if tracks.len() < MIN_MIX_TRACKS {
                return Ok(None);
            }
            let mix = build_mix_meta(
                MIX_ON_REPEAT,
                MIX_ON_REPEAT,
                "On Repeat",
                None,
                "Songs you kept coming back to this month",
                &tracks,
            );
            Ok(Some(HomeMixDetail { mix, tracks }))
        }
        MIX_REDISCOVER => {
            let tracks = rediscover_tracks(conn, profile, now)?;
            if tracks.len() < MIN_MIX_TRACKS {
                return Ok(None);
            }
            let mix = build_mix_meta(
                MIX_REDISCOVER,
                MIX_REDISCOVER,
                "Rediscover",
                None,
                "Favorites and past listens you haven't played lately",
                &tracks,
            );
            Ok(Some(HomeMixDetail { mix, tracks }))
        }
        MIX_FOCUS => {
            let Some((subject, subject_kind, tracks)) = focus_mix_data(conn, profile, now)? else {
                return Ok(None);
            };
            let mut mix = build_mix_meta(
                MIX_FOCUS,
                MIX_FOCUS,
                "{name} Mix",
                Some(subject),
                "Inspired by what you played most lately",
                &tracks,
            );
            mix.subject_kind = Some(subject_kind.to_owned());
            Ok(Some(HomeMixDetail { mix, tracks }))
        }
        _ => Ok(None),
    }
}

pub fn home_mix_detail(
    conn: &Connection,
    profile: ProfileId,
    mix_id: &str,
    now: i64,
) -> Result<Option<HomeMixDetail>> {
    mix_detail_for_id(conn, profile, mix_id, now)
}

pub fn home_mix_queue_tracks(
    conn: &Connection,
    profile: ProfileId,
    mix_id: &str,
    now: i64,
) -> Result<Vec<Track>> {
    let Some(detail) = mix_detail_for_id(conn, profile, mix_id, now)? else {
        return Ok(Vec::new());
    };
    Ok(detail
        .tracks
        .into_iter()
        .map(|t| Track {
            path: PathBuf::from(t.path),
            title: Some(t.title),
            artist: Some(t.artist),
            keep_on_restore: false,
        })
        .collect())
}

/// Where playback of a freshly recomputed mix should start. `start_path`
/// is matched against the recomputed tracks (the mix may have changed since
/// the UI rendered it); `None` starts at the first track. Errors leave the
/// caller's queue untouched.
pub fn resolve_mix_start(
    tracks: &[Track],
    start_path: Option<&str>,
) -> std::result::Result<usize, String> {
    if tracks.is_empty() {
        return Err("This mix is empty or no longer available".to_owned());
    }
    match start_path {
        None => Ok(0),
        Some(wanted) => tracks
            .iter()
            .position(|t| t.path.as_path() == Path::new(wanted))
            .ok_or_else(|| "That track is no longer in this mix".to_owned()),
    }
}

pub fn save_mix_as_playlist(
    conn: &mut Connection,
    profile: ProfileId,
    mix_id: &str,
    name: &str,
    now: i64,
) -> Result<PlaylistInfo> {
    let detail = mix_detail_for_id(conn, profile, mix_id, now)?
        .ok_or_else(|| super::LibraryError::Other(format!("mix '{mix_id}' is unavailable")))?;
    let ids: Vec<i64> = detail.tracks.iter().map(|t| t.id).collect();
    create_playlist(conn, profile, name, &ids, now)
}

pub fn home_feed(conn: &Connection, profile: ProfileId, now: i64) -> Result<HomeFeed> {
    let has_history = has_listen_history(conn, profile)?;
    let recently_played_albums = if has_history {
        recently_played_albums(conn, profile, 12)?
    } else {
        Vec::new()
    };
    let recently_played_tracks = if has_history {
        recently_played_tracks(conn, profile, 8)?
    } else {
        Vec::new()
    };
    let recently_added_albums = recently_added_albums(conn, 12)?;
    let favs = favorites_page(conn, profile, 0, 8)?;

    let mut mixes = Vec::new();
    for id in [
        MIX_DAYLIST,
        MIX_WEEKLY_FAVORITES,
        MIX_ON_REPEAT,
        MIX_REDISCOVER,
        MIX_FOCUS,
    ] {
        if let Some(detail) = mix_detail_for_id(conn, profile, id, now)? {
            mixes.push(detail.mix);
        }
    }

    Ok(HomeFeed {
        recently_played_albums,
        recently_played_tracks,
        recently_added_albums,
        favorite_tracks: favs.items,
        favorite_count: favs.total,
        mixes,
        has_history,
    })
}

// ---------------------------------------------------------------------
// Audio quality scoring, duplicates & playlist import helpers
// ---------------------------------------------------------------------

pub fn tracks_missing_quality(conn: &Connection, limit: u32) -> Result<Vec<(i64, String)>> {
    let mut st = conn.prepare(
        "SELECT id, path FROM tracks WHERE quality_score IS NULL ORDER BY id ASC LIMIT ?1",
    )?;
    let rows = st
        .query_map([i64::from(limit)], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
}

pub fn update_track_quality(
    conn: &Connection,
    track_id: i64,
    info: &super::quality::AudioQualityInfo,
) -> Result<()> {
    conn.execute(
        "UPDATE tracks
         SET codec = ?1,
             bitrate_kbps = ?2,
             sample_rate_hz = ?3,
             bit_depth = ?4,
             channels = ?5,
             quality_score = ?6
         WHERE id = ?7",
        rusqlite::params![
            info.codec,
            info.bitrate_kbps.map(i64::from),
            info.sample_rate_hz.map(i64::from),
            info.bit_depth.map(i64::from),
            info.channels.map(i64::from),
            info.quality_score.map(i64::from),
            track_id,
        ],
    )?;
    Ok(())
}

pub fn update_track_pcm_verification(
    conn: &Connection,
    track_id: i64,
    mtime: i64,
    res: &super::pcm_verify::PcmVerification,
) -> Result<()> {
    let spec_hex = super::pcm_verify::encode_spectrum_hex(&res.spectrum_bins);
    conn.execute(
        "UPDATE tracks
         SET pcm_verdict = ?1,
             pcm_cutoff_hz = ?2,
             pcm_effective_bits = ?3,
             pcm_dr_db = ?4,
             pcm_clipping_pct = ?5,
             pcm_spectrum = ?6,
             pcm_verified_mtime = ?7
         WHERE id = ?8",
        rusqlite::params![
            res.verdict,
            i64::from(res.cutoff_hz),
            res.effective_bit_depth.map(i64::from),
            f64::from(res.dynamic_range_db),
            f64::from(res.clipping_pct),
            spec_hex,
            mtime,
            track_id,
        ],
    )?;
    Ok(())
}

/// Returns `(id, path, codec, bit_depth, mtime)` for a single track.
#[allow(clippy::type_complexity)]
pub fn track_for_pcm_verification(
    conn: &Connection,
    track_id: i64,
) -> Result<Option<(i64, String, Option<String>, Option<u8>, i64)>> {
    let row = conn
        .query_row(
            "SELECT id, path, codec, bit_depth, mtime FROM tracks WHERE id = ?1",
            [track_id],
            |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, Option<String>>(2)?,
                    r.get::<_, Option<i64>>(3)?
                        .and_then(|v| u8::try_from(v).ok()),
                    r.get::<_, i64>(4)?,
                ))
            },
        )
        .optional()?;
    Ok(row)
}

/// Returns cached PCM verification for `track_id` when its stored
/// `pcm_verified_mtime` matches the track's current `mtime`.
pub fn cached_track_pcm_verification(
    conn: &Connection,
    track_id: i64,
) -> Result<Option<super::pcm_verify::PcmVerification>> {
    let row = conn
        .query_row(
            "SELECT pcm_verdict, pcm_cutoff_hz, sample_rate_hz, bit_depth,
                    pcm_effective_bits, pcm_dr_db, pcm_clipping_pct, pcm_spectrum
             FROM tracks
             WHERE id = ?1
               AND pcm_verdict IS NOT NULL
               AND pcm_verified_mtime = mtime",
            [track_id],
            |r| {
                let verdict: String = r.get(0)?;
                let cutoff_hz = r
                    .get::<_, Option<i64>>(1)?
                    .and_then(|v| u32::try_from(v).ok())
                    .unwrap_or(0);
                let sample_rate_hz = r
                    .get::<_, Option<i64>>(2)?
                    .and_then(|v| u32::try_from(v).ok())
                    .unwrap_or(44_100);
                let declared_bit_depth = r
                    .get::<_, Option<i64>>(3)?
                    .and_then(|v| u8::try_from(v).ok());
                let effective_bit_depth = r
                    .get::<_, Option<i64>>(4)?
                    .and_then(|v| u8::try_from(v).ok());
                let dynamic_range_db = r.get::<_, Option<f64>>(5)?.unwrap_or(0.0) as f32;
                let clipping_pct = r.get::<_, Option<f64>>(6)?.unwrap_or(0.0) as f32;
                let spec_hex: Option<String> = r.get(7)?;
                let spectrum_bins = spec_hex
                    .as_deref()
                    .map(super::pcm_verify::decode_spectrum_hex)
                    .unwrap_or_default();
                let padded_bit_depth = verdict == super::pcm_verify::VERDICT_PADDED_BIT_DEPTH;
                Ok(super::pcm_verify::PcmVerification {
                    verdict,
                    cutoff_hz,
                    sample_rate_hz,
                    declared_bit_depth,
                    effective_bit_depth,
                    padded_bit_depth,
                    dynamic_range_db,
                    clipping_pct,
                    spectrum_bins,
                })
            },
        )
        .optional()?;
    Ok(row)
}

/// Returns up to `batch_limit` lossless tracks whose PCM verification is
/// missing or stale (mtime changed).
#[allow(clippy::type_complexity)]
pub fn lossless_tracks_needing_pcm_verification(
    conn: &Connection,
    batch_limit: u32,
) -> Result<Vec<(i64, String, Option<String>, Option<u8>, i64)>> {
    let mut st = conn.prepare(
        "SELECT id, path, codec, bit_depth, mtime
         FROM tracks
         WHERE (pcm_verdict IS NULL OR pcm_verified_mtime IS NULL OR pcm_verified_mtime <> mtime)
           AND UPPER(COALESCE(codec, '')) IN ('FLAC', 'ALAC', 'WAV', 'AIFF', 'AIF', 'APE', 'WV', 'TTA')
         ORDER BY id
         LIMIT ?1",
    )?;
    let rows = st
        .query_map([i64::from(batch_limit)], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, Option<String>>(2)?,
                r.get::<_, Option<i64>>(3)?
                    .and_then(|v| u8::try_from(v).ok()),
                r.get::<_, i64>(4)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
}

pub fn duplicate_candidates(conn: &Connection) -> Result<Vec<super::quality::DuplicateCandidate>> {
    let mut st = conn.prepare(
        "SELECT t.id, t.title, t.artist, COALESCE(a.title, ''), t.path, t.duration_ms,
                t.size, t.codec, t.bitrate_kbps, t.sample_rate_hz, t.bit_depth,
                t.quality_score, COALESCE(t.hidden, 0),
                CASE WHEN t.pcm_verified_mtime = t.mtime THEN t.pcm_verdict ELSE NULL END,
                CASE WHEN t.pcm_verified_mtime = t.mtime THEN t.pcm_cutoff_hz ELSE NULL END,
                CASE WHEN t.pcm_verified_mtime = t.mtime THEN t.pcm_effective_bits ELSE NULL END,
                CASE WHEN t.pcm_verified_mtime = t.mtime THEN t.pcm_dr_db ELSE NULL END,
                CASE WHEN t.pcm_verified_mtime = t.mtime THEN t.pcm_clipping_pct ELSE NULL END,
                CASE WHEN t.pcm_verified_mtime = t.mtime THEN t.pcm_spectrum ELSE NULL END
         FROM tracks t
         LEFT JOIN albums a ON a.id = t.album_id",
    )?;
    let rows = st
        .query_map([], |r| {
            let spec_hex: Option<String> = r.get(18)?;
            Ok(super::quality::DuplicateCandidate {
                id: r.get(0)?,
                title: r.get(1)?,
                artist: r.get(2)?,
                album: r.get(3)?,
                path: r.get(4)?,
                duration_ms: r
                    .get::<_, Option<i64>>(5)?
                    .and_then(|v| u64::try_from(v).ok()),
                file_size: r
                    .get::<_, i64>(6)
                    .ok()
                    .and_then(|v| u64::try_from(v).ok())
                    .unwrap_or(0),
                codec: r.get(7)?,
                bitrate_kbps: r
                    .get::<_, Option<i64>>(8)?
                    .and_then(|v| u32::try_from(v).ok()),
                sample_rate_hz: r
                    .get::<_, Option<i64>>(9)?
                    .and_then(|v| u32::try_from(v).ok()),
                bit_depth: r
                    .get::<_, Option<i64>>(10)?
                    .and_then(|v| u8::try_from(v).ok()),
                quality_score: r
                    .get::<_, Option<i64>>(11)?
                    .and_then(|v| u8::try_from(v).ok()),
                hidden: r.get::<_, i64>(12)? != 0,
                pcm_verdict: r.get(13)?,
                pcm_cutoff_hz: r
                    .get::<_, Option<i64>>(14)?
                    .and_then(|v| u32::try_from(v).ok()),
                pcm_effective_bits: r
                    .get::<_, Option<i64>>(15)?
                    .and_then(|v| u8::try_from(v).ok()),
                pcm_dr_db: r.get::<_, Option<f64>>(16)?.map(|v| v as f32),
                pcm_clipping_pct: r.get::<_, Option<f64>>(17)?.map(|v| v as f32),
                pcm_spectrum_bins: spec_hex
                    .as_deref()
                    .map(super::pcm_verify::decode_spectrum_hex)
                    .unwrap_or_default(),
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
}

pub fn quality_summary(conn: &Connection) -> Result<super::quality::QualitySummary> {
    let mut summary = super::quality::QualitySummary::default();
    let mut st = conn.prepare(
        "SELECT quality_score, codec,
                CASE WHEN pcm_verified_mtime = mtime THEN pcm_verdict ELSE NULL END
         FROM tracks",
    )?;
    let rows = st
        .query_map([], |r| {
            Ok((
                r.get::<_, Option<i64>>(0)?,
                r.get::<_, Option<String>>(1)?,
                r.get::<_, Option<String>>(2)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    summary.total_tracks = rows.len() as u64;
    for (sc, codec, verdict) in rows {
        match sc.and_then(|v| u8::try_from(v).ok()) {
            None => summary.unanalyzed_tracks += 1,
            Some(score) => {
                summary.analyzed_tracks += 1;
                match super::quality::quality_tier(score) {
                    "hi_res" => summary.hi_res_count += 1,
                    "lossless" => summary.lossless_count += 1,
                    "high" => summary.high_count += 1,
                    "standard" => summary.standard_count += 1,
                    _ => summary.low_count += 1,
                }
            }
        }
        let is_ll = codec
            .as_deref()
            .is_some_and(super::quality::is_lossless_codec);
        match verdict.as_deref() {
            Some(super::pcm_verify::VERDICT_VERIFIED_LOSSLESS) => {
                summary.verified_lossless_count += 1;
            }
            Some(super::pcm_verify::VERDICT_SUSPECT_TRANSCODE) => {
                summary.suspect_transcode_count += 1;
            }
            Some(super::pcm_verify::VERDICT_PADDED_BIT_DEPTH) => {
                summary.padded_bit_depth_count += 1;
            }
            None if is_ll => {
                summary.unverified_lossless_count += 1;
            }
            _ => {}
        }
    }

    let groups = super::quality::group_duplicates(duplicate_candidates(conn)?);
    summary.duplicate_groups = groups.len() as u64;
    for g in &groups {
        for t in g.tracks.iter().skip(1) {
            summary.extra_duplicate_tracks += 1;
            summary.reclaimable_bytes = summary.reclaimable_bytes.saturating_add(t.file_size);
        }
    }
    Ok(summary)
}

pub fn set_track_hidden(conn: &Connection, track_id: i64, hidden: bool) -> Result<()> {
    conn.execute(
        "UPDATE tracks SET hidden = ?1 WHERE id = ?2",
        rusqlite::params![i64::from(hidden), track_id],
    )?;
    Ok(())
}

pub fn delete_track_by_id(conn: &Connection, track_id: i64) -> Result<Option<String>> {
    let path: Option<String> = conn
        .query_row("SELECT path FROM tracks WHERE id = ?1", [track_id], |r| {
            r.get(0)
        })
        .optional()?;
    if path.is_some() {
        conn.execute("DELETE FROM tracks WHERE id = ?1", [track_id])?;
    }
    Ok(path)
}

pub fn import_candidates(
    conn: &Connection,
) -> Result<Vec<super::playlist_import::ImportCandidate>> {
    let mut st = conn.prepare(
        "SELECT id, path, title, artist, duration_ms, codec, bitrate_kbps,
                sample_rate_hz, bit_depth, quality_score, COALESCE(hidden, 0)
         FROM tracks",
    )?;
    let rows = st
        .query_map([], |r| {
            let path: String = r.get(1)?;
            let codec: Option<String> = r.get(5)?;
            let bitrate_kbps = r
                .get::<_, Option<i64>>(6)?
                .and_then(|v| u32::try_from(v).ok());
            let sample_rate_hz = r
                .get::<_, Option<i64>>(7)?
                .and_then(|v| u32::try_from(v).ok());
            let bit_depth = r
                .get::<_, Option<i64>>(8)?
                .and_then(|v| u8::try_from(v).ok());
            let score = r
                .get::<_, Option<i64>>(9)?
                .and_then(|v| u8::try_from(v).ok())
                .unwrap_or_else(|| {
                    let c = codec.unwrap_or_else(|| {
                        Path::new(&path)
                            .extension()
                            .and_then(|e| e.to_str())
                            .map(|e| e.to_ascii_uppercase())
                            .unwrap_or_else(|| "AUDIO".to_owned())
                    });
                    super::quality::compute_quality_score(
                        &c,
                        bitrate_kbps,
                        sample_rate_hz,
                        bit_depth,
                    )
                });
            Ok(super::playlist_import::ImportCandidate {
                id: r.get(0)?,
                path,
                title: r.get(2)?,
                artist: r.get(3)?,
                duration_ms: r
                    .get::<_, Option<i64>>(4)?
                    .and_then(|v| u64::try_from(v).ok()),
                quality_score: score,
                hidden: r.get::<_, i64>(10)? != 0,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
}

#[derive(Debug, Clone, serde::Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FolderBrowseEntry {
    pub path: String,
    pub name: String,
    pub track_count: u64,
    pub subfolder_count: u64,
}

#[derive(Debug, Clone, serde::Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FolderBrowsePage {
    pub current_path: Option<String>,
    pub parent_path: Option<String>,
    pub folders: Vec<FolderBrowseEntry>,
    pub tracks: Vec<TrackRow>,
}

fn norm_folder_path(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed == "/" || trimmed == "\\" {
        return trimmed.to_owned();
    }
    // Preserve Windows drive roots like "C:\" or "C:/"
    let bytes = trimmed.as_bytes();
    if bytes.len() == 3 && bytes[1] == b':' && (bytes[2] == b'\\' || bytes[2] == b'/') {
        return trimmed.to_owned();
    }
    trimmed.trim_end_matches(['/', '\\']).to_owned()
}

fn folder_display_name(path: &str) -> String {
    let norm = norm_folder_path(path);
    norm.rsplit(['/', '\\'])
        .find(|s| !s.is_empty())
        .unwrap_or(&norm)
        .to_owned()
}

fn path_sep_of(path: &str) -> char {
    if path.contains('\\') && !path.contains('/') {
        '\\'
    } else {
        '/'
    }
}

fn split_relative_under<'a>(full_path: &'a str, base_dir: &str) -> Option<&'a str> {
    let base = norm_folder_path(base_dir);
    if base.is_empty() {
        return None;
    }
    let matches_prefix = if cfg!(windows) || base.contains('\\') {
        full_path.len() > base.len() && full_path.get(..base.len())?.eq_ignore_ascii_case(&base)
    } else {
        full_path.starts_with(&base)
    };
    if !matches_prefix {
        return None;
    }
    let rest = &full_path[base.len()..];
    if base.ends_with(['/', '\\']) {
        Some(rest.trim_start_matches(['/', '\\']))
    } else if rest.starts_with(['/', '\\']) {
        Some(&rest[1..])
    } else {
        None
    }
}

/// Browses the scanned library by its actual filesystem folder hierarchy.
/// When `folder_path` is `None`, lists the configured root library folders.
pub fn browse_folder(conn: &Connection, folder_path: Option<&str>) -> Result<FolderBrowsePage> {
    let roots = folders(conn)?;
    let root_norms: Vec<String> = roots.iter().map(|f| norm_folder_path(&f.path)).collect();

    let mut all_paths_stmt =
        conn.prepare("SELECT path FROM tracks WHERE COALESCE(hidden, 0) = 0")?;
    let all_paths: Vec<String> = all_paths_stmt
        .query_map([], |r| r.get(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    let current_norm = folder_path.map(norm_folder_path).filter(|s| !s.is_empty());

    let Some(cur) = current_norm else {
        // Root view: list configured music folders with recursive track & immediate subfolder counts.
        let mut folders = Vec::with_capacity(roots.len());
        for root in &roots {
            let root_norm = norm_folder_path(&root.path);
            let mut track_count = 0u64;
            let mut subdirs: std::collections::HashSet<String> = std::collections::HashSet::new();
            for p in &all_paths {
                if let Some(rel) = split_relative_under(p, &root_norm) {
                    track_count += 1;
                    if let Some(idx) = rel.find(['/', '\\']) {
                        let child = &rel[..idx];
                        if !child.is_empty() {
                            subdirs.insert(child.to_lowercase());
                        }
                    }
                }
            }
            folders.push(FolderBrowseEntry {
                path: root.path.clone(),
                name: folder_display_name(&root.path),
                track_count,
                subfolder_count: subdirs.len() as u64,
            });
        }
        folders.sort_by_key(|a| a.name.to_lowercase());
        return Ok(FolderBrowsePage {
            current_path: None,
            parent_path: None,
            folders,
            tracks: Vec::new(),
        });
    };

    // Determine parent: if `cur` is a configured root folder, parent is `None` (root list).
    let is_root = root_norms.iter().any(|r| {
        if cfg!(windows) || r.contains('\\') {
            r.eq_ignore_ascii_case(&cur)
        } else {
            r == &cur
        }
    });
    let parent_path = if is_root {
        None
    } else {
        let sep_idx = cur.rfind(['/', '\\']);
        sep_idx.and_then(|idx| {
            let candidate = norm_folder_path(&cur[..idx]);
            if candidate.is_empty() {
                None
            } else {
                Some(candidate)
            }
        })
    };

    let sep = path_sep_of(&cur);
    let mut child_map: std::collections::HashMap<
        String,
        (String, String, u64, std::collections::HashSet<String>),
    > = std::collections::HashMap::new();
    let mut direct_track_paths: std::collections::HashSet<String> =
        std::collections::HashSet::new();

    for p in &all_paths {
        let Some(rel) = split_relative_under(p, &cur) else {
            continue;
        };
        if let Some(idx) = rel.find(['/', '\\']) {
            let child_name = &rel[..idx];
            if child_name.is_empty() {
                continue;
            }
            let key = child_name.to_lowercase();
            let child_path = if cur.ends_with(['/', '\\']) {
                format!("{cur}{child_name}")
            } else {
                format!("{cur}{sep}{child_name}")
            };
            let entry = child_map.entry(key).or_insert_with(|| {
                (
                    child_path,
                    child_name.to_owned(),
                    0,
                    std::collections::HashSet::new(),
                )
            });
            entry.2 += 1;
            let after_child = &rel[idx + 1..];
            if let Some(sub_idx) = after_child.find(['/', '\\']) {
                let grand = &after_child[..sub_idx];
                if !grand.is_empty() {
                    entry.3.insert(grand.to_lowercase());
                }
            }
        } else if !rel.is_empty() {
            direct_track_paths.insert(p.clone());
        }
    }

    let mut folders: Vec<FolderBrowseEntry> = child_map
        .into_values()
        .map(|(path, name, track_count, subdirs)| FolderBrowseEntry {
            path,
            name,
            track_count,
            subfolder_count: subdirs.len() as u64,
        })
        .collect();
    folders.sort_by_key(|a| a.name.to_lowercase());

    let mut tracks = Vec::new();
    if !direct_track_paths.is_empty() {
        let mut stmt = conn.prepare(
            "SELECT t.id, t.title, t.artist, COALESCE(a.title, ''), t.album_id,
                    t.track_no, t.disc_no, t.year, t.duration_ms, t.path, a.cover
             FROM tracks t
             LEFT JOIN albums a ON a.id = t.album_id
             WHERE COALESCE(t.hidden, 0) = 0",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(TrackRow {
                id: r.get(0)?,
                title: r.get(1)?,
                artist: r.get(2)?,
                album: r.get(3)?,
                album_id: r.get(4)?,
                track_no: r
                    .get::<_, Option<i64>>(5)?
                    .and_then(|v| u32::try_from(v).ok()),
                disc_no: r
                    .get::<_, Option<i64>>(6)?
                    .and_then(|v| u32::try_from(v).ok()),
                year: r
                    .get::<_, Option<i64>>(7)?
                    .and_then(|v| i32::try_from(v).ok()),
                duration_ms: r
                    .get::<_, Option<i64>>(8)?
                    .and_then(|v| u64::try_from(v).ok()),
                path: r.get(9)?,
                cover: r.get(10)?,
                plays: 0,
                added_to_playlist: None,
            })
        })?;
        for row in rows {
            let row = row?;
            if direct_track_paths.contains(&row.path) {
                tracks.push(row);
            }
        }
        tracks.sort_by(|a, b| {
            a.disc_no
                .unwrap_or(0)
                .cmp(&b.disc_no.unwrap_or(0))
                .then_with(|| {
                    a.track_no
                        .unwrap_or(u32::MAX)
                        .cmp(&b.track_no.unwrap_or(u32::MAX))
                })
                .then_with(|| a.path.to_lowercase().cmp(&b.path.to_lowercase()))
        });
    }

    Ok(FolderBrowsePage {
        current_path: Some(cur),
        parent_path,
        folders,
        tracks,
    })
}

#[derive(Debug, Clone, serde::Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TrashedTrackRow {
    pub id: i64,
    pub folder_id: i64,
    pub original_path: String,
    pub trashed_path: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub size: u64,
    pub trashed_at: i64,
}

#[derive(Debug, Clone)]
pub struct TrackTrashMeta {
    pub folder_id: i64,
    pub path: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub size: u64,
}

pub fn track_meta_for_trash(conn: &Connection, track_id: i64) -> Result<Option<TrackTrashMeta>> {
    conn.query_row(
        "SELECT t.folder_id, t.path, t.title, t.artist, COALESCE(a.title, ''), t.size
         FROM tracks t
         LEFT JOIN albums a ON a.id = t.album_id
         WHERE t.id = ?1",
        rusqlite::params![track_id],
        |r| {
            Ok(TrackTrashMeta {
                folder_id: r.get(0)?,
                path: r.get(1)?,
                title: r.get(2)?,
                artist: r.get(3)?,
                album: r.get(4)?,
                size: u64::try_from(r.get::<_, i64>(5)?).unwrap_or(0),
            })
        },
    )
    .optional()
    .map_err(Into::into)
}

#[allow(clippy::too_many_arguments)]
pub fn insert_trashed_track(
    conn: &Connection,
    folder_id: i64,
    original_path: &str,
    trashed_path: &str,
    title: &str,
    artist: &str,
    album: &str,
    size: u64,
    trashed_at: i64,
) -> Result<TrashedTrackRow> {
    conn.execute(
        "INSERT INTO trashed_tracks
         (folder_id, original_path, trashed_path, title, artist, album, size, trashed_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
        rusqlite::params![
            folder_id,
            original_path,
            trashed_path,
            title,
            artist,
            album,
            i64::try_from(size).unwrap_or(0),
            trashed_at,
        ],
    )?;
    let id = conn.last_insert_rowid();
    Ok(TrashedTrackRow {
        id,
        folder_id,
        original_path: original_path.to_owned(),
        trashed_path: trashed_path.to_owned(),
        title: title.to_owned(),
        artist: artist.to_owned(),
        album: album.to_owned(),
        size,
        trashed_at,
    })
}

pub fn list_trashed_tracks(conn: &Connection) -> Result<Vec<TrashedTrackRow>> {
    let mut stmt = conn.prepare(
        "SELECT id, folder_id, original_path, trashed_path, title, artist, album, size, trashed_at
         FROM trashed_tracks
         ORDER BY trashed_at DESC, id DESC",
    )?;
    let rows = stmt
        .query_map([], |r| {
            Ok(TrashedTrackRow {
                id: r.get(0)?,
                folder_id: r.get(1)?,
                original_path: r.get(2)?,
                trashed_path: r.get(3)?,
                title: r.get(4)?,
                artist: r.get(5)?,
                album: r.get(6)?,
                size: u64::try_from(r.get::<_, i64>(7)?).unwrap_or(0),
                trashed_at: r.get(8)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
}

pub fn get_trashed_track(conn: &Connection, trash_id: i64) -> Result<Option<TrashedTrackRow>> {
    conn.query_row(
        "SELECT id, folder_id, original_path, trashed_path, title, artist, album, size, trashed_at
         FROM trashed_tracks
         WHERE id = ?1",
        rusqlite::params![trash_id],
        |r| {
            Ok(TrashedTrackRow {
                id: r.get(0)?,
                folder_id: r.get(1)?,
                original_path: r.get(2)?,
                trashed_path: r.get(3)?,
                title: r.get(4)?,
                artist: r.get(5)?,
                album: r.get(6)?,
                size: u64::try_from(r.get::<_, i64>(7)?).unwrap_or(0),
                trashed_at: r.get(8)?,
            })
        },
    )
    .optional()
    .map_err(Into::into)
}

pub fn delete_trashed_track_row(conn: &Connection, trash_id: i64) -> Result<()> {
    conn.execute(
        "DELETE FROM trashed_tracks WHERE id = ?1",
        rusqlite::params![trash_id],
    )?;
    Ok(())
}

pub fn list_hidden_tracks(conn: &Connection) -> Result<Vec<TrackRow>> {
    let mut stmt = conn.prepare(
        "SELECT t.id, t.title, t.artist, COALESCE(a.title, ''), t.album_id,
                t.track_no, t.disc_no, t.year, t.duration_ms, t.path, a.cover
         FROM tracks t
         LEFT JOIN albums a ON a.id = t.album_id
         WHERE COALESCE(t.hidden, 0) != 0
         ORDER BY t.artist COLLATE NOCASE, t.title COLLATE NOCASE",
    )?;
    let rows = stmt
        .query_map([], |r| {
            Ok(TrackRow {
                id: r.get(0)?,
                title: r.get(1)?,
                artist: r.get(2)?,
                album: r.get(3)?,
                album_id: r.get(4)?,
                track_no: r
                    .get::<_, Option<i64>>(5)?
                    .and_then(|v| u32::try_from(v).ok()),
                disc_no: r
                    .get::<_, Option<i64>>(6)?
                    .and_then(|v| u32::try_from(v).ok()),
                year: r
                    .get::<_, Option<i64>>(7)?
                    .and_then(|v| i32::try_from(v).ok()),
                duration_ms: r
                    .get::<_, Option<i64>>(8)?
                    .and_then(|v| u64::try_from(v).ok()),
                path: r.get(9)?,
                cover: r.get(10)?,
                plays: 0,
                added_to_playlist: None,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
}

// ---------------------------------------------------------------------
// Pending (cloud / missing) tracks imported from Spotify / YT Music / M3U
// ---------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PendingTrackRow {
    pub id: i64,
    pub playlist_id: Option<i64>,
    pub position: i64,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct PendingTrackInput {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_ms: Option<i64>,
}

fn norm_pending_key(s: &str) -> String {
    s.chars()
        .filter(|c| c.is_alphanumeric() || c.is_whitespace())
        .flat_map(char::to_lowercase)
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

/// Appends pending (not-yet-local) tracks to either a playlist (`Some(pid)`)
/// or Favorites (`None`) for `profile_id`, skipping case-insensitive duplicates
/// already pending in the same target.
pub fn add_pending_tracks(
    conn: &Connection,
    profile_id: i64,
    playlist_id: Option<i64>,
    items: &[PendingTrackInput],
) -> Result<usize> {
    if items.is_empty() {
        return Ok(0);
    }
    let existing = list_pending_tracks(conn, profile_id, playlist_id)?;
    let mut seen: HashSet<(String, String)> = existing
        .iter()
        .map(|r| (norm_pending_key(&r.title), norm_pending_key(&r.artist)))
        .collect();
    let mut next_pos = existing
        .iter()
        .map(|r| r.position)
        .max()
        .map(|m| m + 1)
        .unwrap_or(0);
    let now = now_secs();
    let mut inserted = 0usize;

    let tx = conn.unchecked_transaction()?;
    {
        let mut st = tx.prepare(
            "INSERT INTO pending_tracks
             (profile_id, playlist_id, position, title, artist, album, duration_ms, created_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
        )?;
        for item in items {
            let title = item.title.trim();
            if title.is_empty() {
                continue;
            }
            let artist = item.artist.trim();
            let key = (norm_pending_key(title), norm_pending_key(artist));
            if !seen.insert(key) {
                continue;
            }
            st.execute(rusqlite::params![
                profile_id,
                playlist_id,
                next_pos,
                title,
                artist,
                item.album.trim(),
                item.duration_ms,
                now,
            ])?;
            next_pos += 1;
            inserted += 1;
        }
    }
    tx.commit()?;
    Ok(inserted)
}

/// Lists pending tracks for `profile_id` in either a playlist (`Some(pid)`) or
/// Favorites (`None`), ordered by position.
pub fn list_pending_tracks(
    conn: &Connection,
    profile_id: i64,
    playlist_id: Option<i64>,
) -> Result<Vec<PendingTrackRow>> {
    let mut out = Vec::new();
    match playlist_id {
        Some(pid) => {
            let mut st = conn.prepare(
                "SELECT id, playlist_id, position, title, artist, album, duration_ms
                 FROM pending_tracks
                 WHERE profile_id = ?1 AND playlist_id = ?2
                 ORDER BY position ASC, id ASC",
            )?;
            let rows = st.query_map(rusqlite::params![profile_id, pid], |r| {
                Ok(PendingTrackRow {
                    id: r.get(0)?,
                    playlist_id: r.get(1)?,
                    position: r.get(2)?,
                    title: r.get(3)?,
                    artist: r.get(4)?,
                    album: r.get(5)?,
                    duration_ms: r.get(6)?,
                })
            })?;
            for row in rows {
                out.push(row?);
            }
        }
        None => {
            let mut st = conn.prepare(
                "SELECT id, playlist_id, position, title, artist, album, duration_ms
                 FROM pending_tracks
                 WHERE profile_id = ?1 AND playlist_id IS NULL
                 ORDER BY position ASC, id ASC",
            )?;
            let rows = st.query_map(rusqlite::params![profile_id], |r| {
                Ok(PendingTrackRow {
                    id: r.get(0)?,
                    playlist_id: r.get(1)?,
                    position: r.get(2)?,
                    title: r.get(3)?,
                    artist: r.get(4)?,
                    album: r.get(5)?,
                    duration_ms: r.get(6)?,
                })
            })?;
            for row in rows {
                out.push(row?);
            }
        }
    }
    Ok(out)
}

pub fn remove_pending_track(conn: &Connection, profile_id: i64, pending_id: i64) -> Result<bool> {
    let changed = conn.execute(
        "DELETE FROM pending_tracks WHERE id = ?1 AND profile_id = ?2",
        rusqlite::params![pending_id, profile_id],
    )?;
    Ok(changed > 0)
}

/// Promotes a single pending track into a real local playlist track or Favorite
/// and removes the pending row.
pub fn resolve_pending_track(
    conn: &Connection,
    profile_id: i64,
    pending_id: i64,
    track_id: i64,
) -> Result<bool> {
    let playlist_id: Option<Option<i64>> = conn
        .query_row(
            "SELECT playlist_id FROM pending_tracks WHERE id = ?1 AND profile_id = ?2",
            rusqlite::params![pending_id, profile_id],
            |r| r.get(0),
        )
        .optional()?;
    let Some(playlist_id) = playlist_id else {
        return Ok(false);
    };
    let now = now_secs();
    let tx = conn.unchecked_transaction()?;
    match playlist_id {
        Some(pid) => {
            let exists: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM playlist_tracks WHERE playlist_id = ?1 AND track_id = ?2)",
                rusqlite::params![pid, track_id],
                |r| r.get(0),
            )?;
            if !exists {
                let next_pos: i64 = tx.query_row(
                    "SELECT COALESCE(MAX(position) + 1, 0) FROM playlist_tracks WHERE playlist_id = ?1",
                    rusqlite::params![pid],
                    |r| r.get(0),
                )?;
                tx.execute(
                    "INSERT INTO playlist_tracks(playlist_id, position, track_id, added_at)
                     VALUES (?1, ?2, ?3, ?4)",
                    rusqlite::params![pid, next_pos, track_id, now],
                )?;
            }
        }
        None => {
            tx.execute(
                "INSERT OR IGNORE INTO favorites(profile_id, track_id, added_at)
                 VALUES (?1, ?2, ?3)",
                rusqlite::params![profile_id, track_id, now],
            )?;
        }
    }
    tx.execute(
        "DELETE FROM pending_tracks WHERE id = ?1 AND profile_id = ?2",
        rusqlite::params![pending_id, profile_id],
    )?;
    tx.commit()?;
    Ok(true)
}

/// Scans all pending tracks for `profile_id` and automatically promotes any
/// that now have a matching local track in the library.
pub fn auto_resolve_pending_tracks(conn: &Connection, profile_id: i64) -> Result<usize> {
    let mut pending_st = conn.prepare(
        "SELECT id, playlist_id, position, title, artist, album, duration_ms
         FROM pending_tracks
         WHERE profile_id = ?1
         ORDER BY id ASC",
    )?;
    let pending: Vec<PendingTrackRow> = pending_st
        .query_map(rusqlite::params![profile_id], |r| {
            Ok(PendingTrackRow {
                id: r.get(0)?,
                playlist_id: r.get(1)?,
                position: r.get(2)?,
                title: r.get(3)?,
                artist: r.get(4)?,
                album: r.get(5)?,
                duration_ms: r.get(6)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if pending.is_empty() {
        return Ok(0);
    }

    // Build lookup map of local tracks by normalized (title, artist) and by title alone.
    let mut local_st = conn.prepare("SELECT id, title, artist FROM tracks ORDER BY id ASC")?;
    let mut by_title_artist: HashMap<(String, String), i64> = HashMap::new();
    let mut by_title: HashMap<String, Vec<(String, i64)>> = HashMap::new();
    for row in local_st.query_map([], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
        ))
    })? {
        let (id, title, artist) = row?;
        let nt = norm_pending_key(&title);
        let na = norm_pending_key(&artist);
        if nt.is_empty() {
            continue;
        }
        by_title_artist
            .entry((nt.clone(), na.clone()))
            .or_insert(id);
        by_title.entry(nt).or_default().push((na, id));
    }

    let mut resolved = 0usize;
    for p in pending {
        let nt = norm_pending_key(&p.title);
        let na = norm_pending_key(&p.artist);
        if nt.is_empty() {
            continue;
        }
        let matched_id = by_title_artist
            .get(&(nt.clone(), na.clone()))
            .copied()
            .or_else(|| {
                by_title.get(&nt).and_then(|cands| {
                    if na.is_empty() {
                        cands.first().map(|(_, id)| *id)
                    } else {
                        cands
                            .iter()
                            .find(|(cand_a, _)| {
                                !cand_a.is_empty()
                                    && (cand_a.contains(&na) || na.contains(cand_a.as_str()))
                            })
                            .map(|(_, id)| *id)
                    }
                })
            });
        if let Some(track_id) = matched_id
            && resolve_pending_track(conn, profile_id, p.id, track_id)?
        {
            resolved += 1;
        }
    }
    Ok(resolved)
}

#[cfg(test)]
mod browse_folder_tests {
    use super::*;

    #[test]
    fn browses_roots_subfolders_and_direct_tracks() {
        let conn = Connection::open_in_memory().unwrap();
        init(&conn).unwrap();

        let folder_id = add_folder(&conn, "/music").unwrap();
        let insert = |path: &str, title: &str, track_no: Option<i64>| {
            conn.execute(
                "INSERT INTO tracks (folder_id, path, title, artist, track_no, mtime, size, added_at)
                 VALUES (?1, ?2, ?3, 'Artist', ?4, 1, 100, 1)",
                rusqlite::params![folder_id, path, title, track_no],
            )
            .unwrap();
        };

        insert("/music/root_song.mp3", "Root Song", Some(1));
        insert("/music/Rock/01 - Alpha.flac", "Alpha", Some(1));
        insert("/music/Rock/Live/02 - Encore.flac", "Encore", Some(2));
        insert("/music/Jazz/Take Five.mp3", "Take Five", Some(1));

        // 1. Root listing returns configured music folder with recursive counts.
        let root_page = browse_folder(&conn, None).unwrap();
        assert_eq!(root_page.current_path, None);
        assert_eq!(root_page.parent_path, None);
        assert_eq!(root_page.folders.len(), 1);
        assert_eq!(root_page.folders[0].name, "music");
        assert_eq!(root_page.folders[0].track_count, 4);
        assert_eq!(root_page.folders[0].subfolder_count, 2);
        assert!(root_page.tracks.is_empty());

        // 2. Opening /music shows Jazz & Rock subfolders + root_song.mp3 directly.
        let music_page = browse_folder(&conn, Some("/music")).unwrap();
        assert_eq!(music_page.current_path.as_deref(), Some("/music"));
        assert_eq!(music_page.parent_path, None);
        assert_eq!(music_page.folders.len(), 2);
        assert_eq!(music_page.folders[0].name, "Jazz");
        assert_eq!(music_page.folders[0].track_count, 1);
        assert_eq!(music_page.folders[0].subfolder_count, 0);
        assert_eq!(music_page.folders[1].name, "Rock");
        assert_eq!(music_page.folders[1].track_count, 2);
        assert_eq!(music_page.folders[1].subfolder_count, 1);
        assert_eq!(music_page.tracks.len(), 1);
        assert_eq!(music_page.tracks[0].title, "Root Song");

        // 3. Drilling into /music/Rock sets parent_path = /music and shows Live + Alpha.
        let rock_page = browse_folder(&conn, Some("/music/Rock")).unwrap();
        assert_eq!(rock_page.current_path.as_deref(), Some("/music/Rock"));
        assert_eq!(rock_page.parent_path.as_deref(), Some("/music"));
        assert_eq!(rock_page.folders.len(), 1);
        assert_eq!(rock_page.folders[0].name, "Live");
        assert_eq!(rock_page.tracks.len(), 1);
        assert_eq!(rock_page.tracks[0].title, "Alpha");
    }

    #[test]
    fn pending_tracks_resolve_into_playlists_and_favorites() {
        let mut conn = Connection::open_in_memory().unwrap();
        init(&conn).unwrap();
        let pl = create_playlist(
            &mut conn,
            crate::library::profiles::ProfileId(1),
            "Imported",
            &[],
            100,
        )
        .unwrap();

        let pending = vec![
            PendingTrackInput {
                title: "Starboy".into(),
                artist: "The Weeknd".into(),
                album: "Starboy".into(),
                duration_ms: Some(230_000),
            },
            PendingTrackInput {
                title: "Starboy".into(),
                artist: "The Weeknd".into(),
                album: "Starboy".into(),
                duration_ms: Some(230_000),
            },
            PendingTrackInput {
                title: "Not Downloaded Yet".into(),
                artist: "Unknown".into(),
                album: String::new(),
                duration_ms: None,
            },
        ];

        // Deduplicates within same target.
        assert_eq!(
            add_pending_tracks(&conn, 1, Some(pl.id), &pending).unwrap(),
            2
        );
        assert_eq!(
            add_pending_tracks(&conn, 1, None, &pending[..1]).unwrap(),
            1
        );
        assert_eq!(list_pending_tracks(&conn, 1, Some(pl.id)).unwrap().len(), 2);
        assert_eq!(list_pending_tracks(&conn, 1, None).unwrap().len(), 1);

        // Insert a matching local track and auto-resolve.
        let folder_id = add_folder(&conn, "/music").unwrap();
        conn.execute(
            "INSERT INTO tracks (folder_id, path, mtime, size, title, artist, duration_ms, added_at)
             VALUES (?1, '/music/starboy.flac', 0, 1000, 'Starboy', 'The Weeknd', 230000, 100)",
            rusqlite::params![folder_id],
        )
        .unwrap();

        let resolved = auto_resolve_pending_tracks(&conn, 1).unwrap();
        assert_eq!(resolved, 2);
        assert_eq!(list_pending_tracks(&conn, 1, Some(pl.id)).unwrap().len(), 1);
        assert_eq!(list_pending_tracks(&conn, 1, None).unwrap().len(), 0);

        let pl_count: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM playlist_tracks WHERE playlist_id = ?1",
                rusqlite::params![pl.id],
                |r| r.get(0),
            )
            .unwrap();
        let fav_count: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM favorites WHERE profile_id = 1",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(pl_count, 1);
        assert_eq!(fav_count, 1);
    }
}
