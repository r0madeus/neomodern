//! Incremental folder scan: walk the tree, read tags with `lofty`, write
//! covers into the cache folder and upsert rows in batches.

use super::{Library, LibraryError, Result, ScanProgress, db};
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::picture::{Picture, PictureType};
use lofty::prelude::{Accessor, ItemKey};
use rusqlite::params;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use walkdir::WalkDir;

pub const AUDIO_EXTENSIONS: &[&str] = &[
    "mp3", "flac", "ogg", "oga", "opus", "m4a", "m4b", "aac", "wav", "wv", "ape", "wma", "aif",
    "aiff", "dsf", "dff", "mka", "webm", "mpc", "tta", "alac",
];

/// Candidate cover file names next to the audio files, in priority order.
const COVER_FILE_NAMES: &[&str] = &[
    "cover.jpg",
    "cover.png",
    "folder.jpg",
    "folder.png",
    "front.jpg",
    "front.png",
];

const BATCH_SIZE: usize = 500;
const PROGRESS_INTERVAL: Duration = Duration::from_millis(250);

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct ScanStats {
    /// Audio files seen on disk.
    pub scanned: u64,
    /// Files whose tags were (re-)read and written to the database.
    pub updated: u64,
    /// Tracks deleted because their file is gone.
    pub removed: u64,
}

pub fn is_audio_file(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| AUDIO_EXTENSIONS.iter().any(|a| a.eq_ignore_ascii_case(e)))
}

/// Path as stored in the database (strips the Windows verbatim prefix).
pub fn display_path(p: &Path) -> String {
    let s = p.to_string_lossy();
    s.strip_prefix(r"\\?\").unwrap_or(&s).to_string()
}

/// 64-bit FNV-1a, stable across Rust versions (unlike `DefaultHasher`).
pub fn fnv1a(bytes: &[u8]) -> u64 {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in bytes {
        hash ^= u64::from(b);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    hash
}

pub(crate) fn cover_file_name(
    album_artist: &str,
    title: &str,
    year: Option<i64>,
    ext: &str,
) -> String {
    let key = match year {
        Some(y) => format!("{album_artist}\u{1f}{title}\u{1f}{y}"),
        None => format!("{album_artist}\u{1f}{title}"),
    };
    format!("{:016x}.{ext}", fnv1a(key.as_bytes()))
}

pub fn remove_cover_files(paths: &[String]) {
    for p in paths {
        if let Err(e) = std::fs::remove_file(p) {
            log::debug!("could not remove cover {p}: {e}");
        }
    }
}

struct Parsed {
    path: String,
    mtime: i64,
    size: i64,
    title: String,
    artist: String,
    album: String,
    album_artist: String,
    track_no: Option<i64>,
    disc_no: Option<i64>,
    year: Option<i64>,
    genre: Option<String>,
    duration_ms: Option<i64>,
    quality: super::quality::AudioQualityInfo,
    /// Embedded picture, kept only for the first file of its album group in
    /// the current batch; written in `flush` once the album year is known.
    picture: Option<Picture>,
}

/// An album group inside one directory: (directory, lowercased album title,
/// lowercased album artist). Album identity is derived per group, so tracks
/// of one album folder stay together whatever their individual years are.
type GroupKey = (PathBuf, String, String);

fn group_key(path: &str, album: &str, album_artist: &str) -> GroupKey {
    let dir = Path::new(path)
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_default();
    (dir, album.to_lowercase(), album_artist.to_lowercase())
}

#[derive(Default)]
struct Tags {
    title: Option<String>,
    artist: Option<String>,
    album: Option<String>,
    album_artist: Option<String>,
    track_no: Option<i64>,
    disc_no: Option<i64>,
    year: Option<i64>,
    genre: Option<String>,
    duration_ms: Option<i64>,
    quality: super::quality::AudioQualityInfo,
    picture: Option<Picture>,
}

fn non_empty(s: Option<impl AsRef<str>>) -> Option<String> {
    s.map(|s| s.as_ref().trim().to_string())
        .filter(|s| !s.is_empty())
}

fn read_tags(
    path: &Path,
    want_picture: bool,
) -> std::result::Result<Tags, lofty::error::FileParseError> {
    let tagged = lofty::read_from_path(path)?;
    let mut out = Tags::default();
    let ms = tagged.properties().duration().as_millis();
    out.duration_ms = (ms > 0).then(|| i64::try_from(ms).unwrap_or(i64::MAX));
    out.quality = super::quality::extract_from_tagged(&tagged, path);
    if let Some(tag) = tagged.primary_tag().or_else(|| tagged.first_tag()) {
        out.title = non_empty(tag.title());
        out.artist = non_empty(tag.artist());
        out.album = non_empty(tag.album());
        out.album_artist = non_empty(tag.get_string(ItemKey::AlbumArtist));
        out.track_no = tag.track().map(i64::from);
        out.disc_no = tag.disk().map(i64::from);
        out.year = tag.date().map(|d| i64::from(d.year)).filter(|y| *y > 0);
        out.genre = non_empty(tag.genre());
        if want_picture {
            out.picture = tag
                .pictures()
                .iter()
                .find(|p| p.pic_type() == PictureType::CoverFront)
                .or_else(|| tag.pictures().first())
                .cloned();
        }
    }
    Ok(out)
}

fn sniff_image_ext(data: &[u8]) -> &'static str {
    if data.starts_with(&[0x89, b'P', b'N', b'G']) {
        "png"
    } else if data.starts_with(b"GIF8") {
        "gif"
    } else if data.starts_with(b"BM") {
        "bmp"
    } else {
        "jpg"
    }
}

pub fn write_atomic(dest: &Path, data: &[u8]) -> std::io::Result<()> {
    let tmp = dest.with_extension("tmp");
    std::fs::write(&tmp, data)?;
    std::fs::rename(&tmp, dest)
}

/// Atomic write for files that may contain secrets: the temporary file is
/// created exclusively (`create_new`), flushed, and restricted to the owner
/// (`0600` on Unix) before the rename.
pub fn write_atomic_private(dest: &Path, data: &[u8]) -> std::io::Result<()> {
    use std::io::Write as _;
    let tmp = dest.with_extension("tmp");
    match std::fs::remove_file(&tmp) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(e),
    }
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&tmp)?;
    file.write_all(data)?;
    file.sync_all()?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600))?;
    }
    drop(file);
    std::fs::rename(&tmp, dest)
}

/// Finds `cover.jpg` & co. in `dir` (case-insensitive), by priority.
fn find_cover_file(dir: &Path) -> Option<PathBuf> {
    let mut found: Vec<(usize, PathBuf)> = Vec::new();
    for entry in std::fs::read_dir(dir).ok()?.flatten() {
        let name = entry.file_name().to_string_lossy().to_lowercase();
        if let Some(rank) = COVER_FILE_NAMES.iter().position(|n| *n == name) {
            found.push((rank, entry.path()));
        }
    }
    found.into_iter().min_by_key(|(r, _)| *r).map(|(_, p)| p)
}

/// Infers `(artist, title)` from an audio filename stem when embedded tags are
/// missing (e.g. `"01 - Kaan Tangöze - Bekle Dedi Gitti"` or
/// `"Kaan_Tangoze_-_Bekle_Dedi_Gitti"`). Never overrides embedded tags.
pub(crate) fn parse_filename_fallback(stem: &str) -> (Option<String>, String) {
    let raw = stem.trim();
    if raw.is_empty() {
        return (None, String::new());
    }
    // Replace underscores with spaces only when the filename has no spaces.
    let normalized = if !raw.contains(' ') && raw.contains('_') {
        raw.replace('_', " ")
    } else {
        raw.to_owned()
    };

    // Strip a leading track number like "01 - ", "01. ", "1-02 ", "01 " when
    // followed by non-digit text.
    let cleaned = strip_leading_track_no(&normalized);

    for sep in [" - ", " – ", " — "] {
        if let Some((left, right)) = cleaned.split_once(sep) {
            let artist = left.trim();
            let title = right.trim();
            let lower_artist = artist.to_ascii_lowercase();
            let junk_artist = artist.is_empty()
                || artist
                    .chars()
                    .all(|c| c.is_ascii_digit() || c == '-' || c == '.')
                || matches!(lower_artist.as_str(), "track" | "audio" | "unknown");
            if !junk_artist && !title.is_empty() {
                return (Some(artist.to_owned()), title.to_owned());
            }
        }
    }

    (None, cleaned.to_owned())
}

fn strip_leading_track_no(s: &str) -> &str {
    parse_leading_track_no(s).2
}

/// Parses an optional leading disc/track prefix like `"01 - "`, `"03. "`,
/// `"1-04. "` and returns `(disc_no, track_no, remaining_text)`.
fn parse_leading_track_no(s: &str) -> (Option<i64>, Option<i64>, &str) {
    let trimmed = s.trim();
    let bytes = trimmed.as_bytes();
    let mut i = 0;
    let mut saw_digit = false;
    while i < bytes.len() && bytes[i].is_ascii_digit() {
        saw_digit = true;
        i += 1;
    }
    if !saw_digit || i > 3 {
        // Avoid stripping 4-digit years like "1979 - Smashing Pumpkins".
        return (None, None, trimmed);
    }
    let first_num = trimmed[..i].parse::<i64>().ok();
    let mut disc_no: Option<i64> = None;
    let mut track_no: Option<i64> = first_num;

    // Optional disc-track separator like "1-04".
    if i < bytes.len() && bytes[i] == b'-' {
        let mut j = i + 1;
        let mut saw_second = false;
        while j < bytes.len() && bytes[j].is_ascii_digit() {
            saw_second = true;
            j += 1;
        }
        if saw_second && j - (i + 1) <= 3 {
            disc_no = first_num;
            track_no = trimmed[i + 1..j].parse::<i64>().ok();
            i = j;
        }
    }
    let rest = &trimmed[i..];
    let after_sep = rest
        .strip_prefix(" - ")
        .or_else(|| rest.strip_prefix(" – "))
        .or_else(|| rest.strip_prefix(". "))
        .or_else(|| rest.strip_prefix(") "))
        .or_else(|| rest.strip_prefix(' '))
        .map(str::trim);
    match after_sep {
        Some(tail) if !tail.is_empty() && tail.chars().any(|c| c.is_alphabetic()) => {
            (disc_no, track_no, tail)
        }
        _ => (None, None, trimmed),
    }
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) struct PathFallback {
    pub artist: Option<String>,
    pub album: Option<String>,
    pub title: String,
    pub track_no: Option<i64>,
    pub disc_no: Option<i64>,
    pub year: Option<i64>,
}

fn is_generic_folder_name(name: &str) -> bool {
    let trimmed = name.trim();
    if trimmed.is_empty() || trimmed.starts_with('.') {
        return true;
    }
    matches!(
        trimmed.to_ascii_lowercase().as_str(),
        "music"
            | "müzik"
            | "downloads"
            | "download"
            | "indirilenler"
            | "audio"
            | "songs"
            | "tracks"
            | "saved streams"
            | "neomodern"
            | "mp3"
            | "flac"
            | "opus"
            | "m4a"
            | "misc"
            | "unknown"
            | "unknown artist"
            | "unknown album"
            | "various"
            | "inbox"
            | "unsorted"
            | "new folder"
            | "tmp"
            | "temp"
    )
}

fn parse_disc_folder(name: &str) -> Option<i64> {
    let lower = name.trim().to_ascii_lowercase();
    for prefix in ["cd ", "cd", "disc ", "disc", "disk ", "disk"] {
        if let Some(rest) = lower.strip_prefix(prefix) {
            let digits = rest.trim();
            if !digits.is_empty() && digits.len() <= 2 && digits.chars().all(|c| c.is_ascii_digit())
            {
                return digits.parse::<i64>().ok().filter(|&n| n > 0);
            }
        }
    }
    None
}

fn strip_trailing_year(folder: &str) -> (String, Option<i64>) {
    let s = folder.trim();
    for (open, close) in [('(', ')'), ('[', ']')] {
        if let Some(without_close) = s.strip_suffix(close)
            && let Some((head, tail)) = without_close.rsplit_once(open)
        {
            let y = tail.trim();
            if y.len() == 4
                && y.chars().all(|c| c.is_ascii_digit())
                && let Ok(year) = y.parse::<i64>()
                && (1900..=2100).contains(&year)
            {
                let clean = head.trim();
                if !clean.is_empty() {
                    return (clean.to_owned(), Some(year));
                }
            }
        }
    }
    (s.to_owned(), None)
}

/// Infers missing metadata from both the filename stem and the parent folder
/// hierarchy relative to `folder_root` (e.g. `Artist/Album (1997)/CD1/01 - Title.mp3`).
/// Never overrides embedded tags.
pub(crate) fn parse_path_fallback(path: &Path, folder_root: Option<&Path>) -> PathFallback {
    let stem = path
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let normalized_stem = if !stem.contains(' ') && stem.contains('_') {
        stem.replace('_', " ")
    } else {
        stem.clone()
    };
    let (mut disc_no, track_no, _) = parse_leading_track_no(&normalized_stem);
    let (mut artist, title) = parse_filename_fallback(&stem);

    // Collect parent directory names under `folder_root` (or up to 3 levels).
    let mut parents: Vec<String> = Vec::new();
    let mut cur = path.parent();
    while let Some(dir) = cur {
        if let Some(root) = folder_root
            && dir == root
        {
            break;
        }
        if let Some(name) = dir.file_name().and_then(|s| s.to_str()) {
            let trimmed = name.trim();
            if !trimmed.is_empty() {
                parents.push(trimmed.to_owned());
            }
        }
        if parents.len() >= 3 {
            break;
        }
        cur = dir.parent();
    }

    // Step past an optional "CD1" / "Disc 2" folder.
    let mut idx = 0;
    if let Some(first) = parents.first()
        && let Some(d) = parse_disc_folder(first)
    {
        if disc_no.is_none() {
            disc_no = Some(d);
        }
        idx = 1;
    }

    let mut album: Option<String> = None;
    let mut year: Option<i64> = None;

    if let Some(album_dir) = parents.get(idx)
        && !is_generic_folder_name(album_dir)
    {
        let (clean_album, parsed_year) = strip_trailing_year(album_dir);
        year = parsed_year;
        let has_grandparent_artist = parents
            .get(idx + 1)
            .is_some_and(|g| !is_generic_folder_name(g));
        if !has_grandparent_artist {
            // Support "Artist - Album" single-level folders.
            let mut split_found = false;
            for sep in [" - ", " – ", " — "] {
                if let Some((a, b)) = clean_album.split_once(sep) {
                    let a = a.trim();
                    let b = b.trim();
                    if !a.is_empty() && !b.is_empty() && !is_generic_folder_name(a) {
                        if artist.is_none() {
                            artist = Some(a.to_owned());
                        }
                        album = Some(b.to_owned());
                        split_found = true;
                        break;
                    }
                }
            }
            if !split_found {
                album = Some(clean_album);
            }
        } else {
            album = Some(clean_album);
        }
    }

    if artist.is_none()
        && let Some(artist_dir) = parents.get(idx + 1)
        && !is_generic_folder_name(artist_dir)
    {
        artist = Some(artist_dir.clone());
    }

    PathFallback {
        artist,
        album,
        title,
        track_no,
        disc_no,
        year,
    }
}

pub fn read_track_meta(path: &Path) -> Option<super::TrackMeta> {
    let tags = read_tags(path, false).ok()?;
    let stem = path
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let (inferred_artist, inferred_title) = parse_filename_fallback(&stem);
    let artist = tags
        .artist
        .or_else(|| {
            if tags.title.is_none() {
                inferred_artist
            } else {
                None
            }
        })
        .unwrap_or_default();
    let title = tags.title.unwrap_or(inferred_title);
    Some(super::TrackMeta {
        title,
        artist,
        album: tags.album.unwrap_or_default(),
        duration_ms: tags.duration_ms.and_then(|ms| u64::try_from(ms).ok()),
    })
}

struct Scanner<'a> {
    lib: &'a Library,
    folder_id: i64,
    folder: String,
    /// Albums (lowercased title, album artist, year) that already have a cover file.
    covered: HashSet<(String, String, Option<i64>)>,
    dir_cover_cache: HashMap<PathBuf, Option<PathBuf>>,
    /// Album groups that already hold a picture in the current batch.
    pictured: HashSet<GroupKey>,
    /// Directories whose tracks were written or removed; their album groups
    /// are re-derived once the scan is done.
    touched_dirs: HashSet<PathBuf>,
    now: i64,
    stats: ScanStats,
    last_progress: Instant,
}

impl Scanner<'_> {
    fn album_key(
        album: &str,
        album_artist: &str,
        year: Option<i64>,
    ) -> (String, String, Option<i64>) {
        (album.to_lowercase(), album_artist.to_lowercase(), year)
    }

    /// Writes the cover of an album; returns the cover path if a file was
    /// written. `picture` comes from the tags; without one, `cover.jpg` & co.
    /// next to the files are used.
    fn write_cover(
        &mut self,
        dir: &Path,
        album: &str,
        album_artist: &str,
        year: Option<i64>,
        picture: Option<&Picture>,
    ) -> Option<String> {
        let covers_dir = self.lib.covers_dir();
        if let Some(pic) = picture {
            let ext = pic
                .mime_type()
                .and_then(|m| m.ext())
                .unwrap_or_else(|| sniff_image_ext(pic.data()));
            let dest = covers_dir.join(cover_file_name(album_artist, album, year, ext));
            match write_atomic(&dest, pic.data()) {
                Ok(()) => return Some(display_path(&dest)),
                Err(e) => log::warn!("failed to write cover {}: {e}", dest.display()),
            }
        }
        let src = self
            .dir_cover_cache
            .entry(dir.to_path_buf())
            .or_insert_with(|| find_cover_file(dir))
            .clone()?;
        let ext = src
            .extension()
            .and_then(|e| e.to_str())
            .map(str::to_lowercase)
            .unwrap_or_else(|| "jpg".into());
        let dest = covers_dir.join(cover_file_name(album_artist, album, year, &ext));
        match std::fs::copy(&src, &dest) {
            Ok(_) => Some(display_path(&dest)),
            Err(e) => {
                log::warn!("failed to copy cover {}: {e}", src.display());
                None
            }
        }
    }

    fn parse(&mut self, path: &Path, path_str: String, mtime: i64, size: i64) -> Parsed {
        let tags = match read_tags(path, true) {
            Ok(t) => t,
            Err(e) => {
                log::warn!("failed to read tags of {}: {e}", path.display());
                Tags::default()
            }
        };
        let folder_root = (!self.folder.is_empty()).then(|| Path::new(self.folder.as_str()));
        let fb = parse_path_fallback(path, folder_root);
        let artist = tags.artist.clone().or(fb.artist).unwrap_or_default();
        let title = tags.title.unwrap_or(fb.title);
        let album = tags.album.clone().or(fb.album).unwrap_or_default();
        let album_artist = tags.album_artist.clone().unwrap_or_else(|| artist.clone());
        let track_no = tags.track_no.or(fb.track_no);
        let disc_no = tags.disc_no.or(fb.disc_no);
        let year = tags.year.or(fb.year);

        // Keep at most one picture per album group and batch; the cover is
        // written in `flush` once the album year is known.
        let mut picture = None;
        if !album.is_empty() && tags.picture.is_some() {
            let key = group_key(&path_str, &album, &album_artist);
            if self.pictured.insert(key) {
                picture = tags.picture;
            }
        }

        Parsed {
            path: path_str,
            mtime,
            size,
            title,
            artist,
            album,
            album_artist,
            track_no,
            disc_no,
            year,
            genre: tags.genre,
            duration_ms: tags.duration_ms,
            quality: tags.quality,
            picture,
        }
    }

    fn flush(&mut self, batch: &mut Vec<Parsed>) -> Result<()> {
        if batch.is_empty() {
            return Ok(());
        }
        // Album year and cover per album group of this batch. Tracks of the
        // same group already in the database are re-grouped after the scan
        // (`db::regroup_albums_in_dirs`).
        let mut groups: HashMap<GroupKey, Vec<usize>> = HashMap::new();
        for (i, t) in batch.iter().enumerate() {
            self.touched_dirs.insert(
                Path::new(&t.path)
                    .parent()
                    .map(Path::to_path_buf)
                    .unwrap_or_default(),
            );
            if !t.album.is_empty() {
                groups
                    .entry(group_key(&t.path, &t.album, &t.album_artist))
                    .or_default()
                    .push(i);
            }
        }
        let mut album_of: Vec<Option<(Option<i64>, Option<String>)>> = vec![None; batch.len()];
        for ((dir, album_lc, artist_lc), members) in &groups {
            let year = db::pick_album_year(members.iter().map(|&i| batch[i].year));
            let first = &batch[members[0]];
            let covered_key = (album_lc.clone(), artist_lc.clone(), year);
            let mut cover = None;
            if !self.covered.contains(&covered_key) {
                let picture = members.iter().find_map(|&i| batch[i].picture.as_ref());
                let (album, album_artist) = (first.album.clone(), first.album_artist.clone());
                cover = self.write_cover(dir, &album, &album_artist, year, picture);
                if cover.is_some() {
                    self.covered.insert(covered_key);
                }
            }
            for &i in members {
                album_of[i] = Some((year, cover.clone()));
            }
        }
        {
            let mut conn = self.lib.conn();
            let tx = conn.transaction()?;
            {
                let mut upsert_album = tx.prepare_cached(
                    "INSERT INTO albums(title, album_artist, year, cover) VALUES (?1, ?2, ?3, ?4)
                     ON CONFLICT(title, album_artist, COALESCE(year, -1)) DO UPDATE SET
                        cover = CASE WHEN cover IS NOT NULL AND (cover LIKE '%/custom_%' OR cover LIKE '%\\custom_%') THEN cover ELSE COALESCE(excluded.cover, cover) END
                     RETURNING id",
                )?;
                let mut upsert_track = tx.prepare_cached(
                    "INSERT INTO tracks(folder_id, path, mtime, size, title, artist, album_id,
                        track_no, disc_no, year, duration_ms, genre, added_at,
                        codec, bitrate_kbps, sample_rate_hz, bit_depth, channels, quality_score)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13,
                             ?14, ?15, ?16, ?17, ?18, ?19)
                     ON CONFLICT(path) DO UPDATE SET
                        folder_id = excluded.folder_id, mtime = excluded.mtime,
                        size = excluded.size, title = excluded.title, artist = excluded.artist,
                        album_id = excluded.album_id, track_no = excluded.track_no,
                        disc_no = excluded.disc_no, year = excluded.year,
                        duration_ms = excluded.duration_ms, genre = excluded.genre,
                        codec = excluded.codec, bitrate_kbps = excluded.bitrate_kbps,
                        sample_rate_hz = excluded.sample_rate_hz, bit_depth = excluded.bit_depth,
                        channels = excluded.channels, quality_score = excluded.quality_score
                     RETURNING id",
                )?;
                for (t, album) in batch.iter().zip(&album_of) {
                    let album_id = match album {
                        None => None,
                        Some((year, cover)) => {
                            let id: i64 = upsert_album
                                .query_row(params![t.album, t.album_artist, year, cover], |r| {
                                    r.get(0)
                                })?;
                            Some(id)
                        }
                    };
                    let track_id: i64 = upsert_track.query_row(
                        params![
                            self.folder_id,
                            t.path,
                            t.mtime,
                            t.size,
                            t.title,
                            t.artist,
                            album_id,
                            t.track_no,
                            t.disc_no,
                            t.year,
                            t.duration_ms,
                            t.genre,
                            self.now,
                            t.quality.codec,
                            t.quality.bitrate_kbps.map(i64::from),
                            t.quality.sample_rate_hz.map(i64::from),
                            t.quality.bit_depth.map(i64::from),
                            t.quality.channels.map(i64::from),
                            t.quality.quality_score.map(i64::from),
                        ],
                        |r| r.get(0),
                    )?;
                    db::sync_track_artists_with_title(&tx, track_id, &t.artist, &t.title)?;
                }
            }
            tx.commit()?;
        }
        batch.clear();
        self.pictured.clear();
        self.lib.bump();
        Ok(())
    }

    fn emit_progress(&mut self, force: bool, done: bool) {
        if force || self.last_progress.elapsed() >= PROGRESS_INTERVAL {
            self.last_progress = Instant::now();
            self.lib.progress(ScanProgress {
                folder: self.folder.clone(),
                scanned: self.stats.scanned,
                done,
            });
        }
    }
}

/// Albums (lowercased title, album artist, year) whose cover file still exists.
fn load_covered(conn: &rusqlite::Connection) -> Result<HashSet<(String, String, Option<i64>)>> {
    let mut covered = HashSet::new();
    let mut st = conn
        .prepare("SELECT title, album_artist, year, cover FROM albums WHERE cover IS NOT NULL")?;
    for row in st.query_map([], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, Option<i64>>(2)?,
            r.get::<_, String>(3)?,
        ))
    })? {
        let (title, artist, year, cover) = row?;
        if Path::new(&cover).is_file() {
            covered.insert(Scanner::album_key(&title, &artist, year));
        }
    }
    Ok(covered)
}

fn unix_secs(t: SystemTime) -> i64 {
    t.duration_since(UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

/// Scans one folder synchronously. Unchanged files (same mtime and size) are
/// skipped, vanished files are deleted, and albums left without tracks are
/// removed together with their cover files.
pub fn scan_folder(lib: &Library, folder_id: i64, root: &Path) -> Result<ScanStats> {
    if !root.is_dir() {
        // Never delete anything when the folder is unreachable (unplugged drive).
        return Err(LibraryError::Other(format!(
            "folder is not accessible: {}",
            root.display()
        )));
    }

    let (mut existing, covered) = {
        let conn = lib.conn();
        let mut existing: HashMap<String, (i64, i64, i64)> = HashMap::new();
        let mut st =
            conn.prepare("SELECT path, mtime, size, id FROM tracks WHERE folder_id = ?1")?;
        for row in st.query_map([folder_id], |r| {
            Ok((r.get::<_, String>(0)?, (r.get(1)?, r.get(2)?, r.get(3)?)))
        })? {
            let (p, v) = row?;
            existing.insert(p, v);
        }
        let covered = load_covered(&conn)?;
        (existing, covered)
    };

    let mut sc = Scanner {
        lib,
        folder_id,
        folder: display_path(root),
        covered,
        dir_cover_cache: HashMap::new(),
        pictured: HashSet::new(),
        touched_dirs: HashSet::new(),
        now: unix_secs(SystemTime::now()),
        stats: ScanStats::default(),
        last_progress: Instant::now(),
    };
    let mut batch: Vec<Parsed> = Vec::with_capacity(BATCH_SIZE);
    let mut walk_failed = false;

    for entry in WalkDir::new(root).follow_links(false) {
        let entry = match entry {
            Ok(e) => e,
            Err(e) => {
                log::warn!("walk error: {e}");
                walk_failed = true;
                continue;
            }
        };
        if !entry.file_type().is_file() || !is_audio_file(entry.path()) {
            continue;
        }
        let meta = match entry.metadata() {
            Ok(m) => m,
            Err(e) => {
                log::warn!("cannot stat {}: {e}", entry.path().display());
                walk_failed = true;
                continue;
            }
        };
        sc.stats.scanned += 1;
        let path_str = display_path(entry.path());
        let mtime = meta.modified().map(unix_secs).unwrap_or(0);
        let size = i64::try_from(meta.len()).unwrap_or(i64::MAX);
        let unchanged = existing
            .remove(&path_str)
            .is_some_and(|(m, s, _)| m == mtime && s == size);
        if !unchanged {
            let parsed = sc.parse(entry.path(), path_str, mtime, size);
            batch.push(parsed);
            sc.stats.updated += 1;
            if batch.len() >= BATCH_SIZE {
                sc.flush(&mut batch)?;
            }
        }
        sc.emit_progress(false, false);
    }
    sc.flush(&mut batch)?;

    // Whatever is left in `existing` was not seen on disk. Only trust that
    // when the whole walk succeeded.
    let keep_missing = lib.take_keep_missing(folder_id);
    let stale: Vec<i64> = if walk_failed {
        log::warn!("walk had errors, not removing missing tracks");
        Vec::new()
    } else if keep_missing {
        log::info!("first scan after an import, not removing missing tracks");
        Vec::new()
    } else {
        for path in existing.keys() {
            if let Some(dir) = Path::new(path).parent() {
                sc.touched_dirs.insert(dir.to_path_buf());
            }
        }
        existing.values().map(|(_, _, id)| *id).collect()
    };
    let orphan_covers = {
        let mut conn = lib.conn();
        let tx = conn.transaction()?;
        {
            let mut del = tx.prepare("DELETE FROM tracks WHERE id = ?1")?;
            for id in &stale {
                del.execute([id])?;
            }
        }
        db::regroup_albums_in_dirs(&tx, &sc.touched_dirs)?;
        let covers = db::delete_empty_albums(&tx)?;
        tx.commit()?;
        covers
    };
    remove_cover_files(&orphan_covers);
    sc.stats.removed = stale.len() as u64;

    lib.bump();
    sc.emit_progress(true, true);
    Ok(sc.stats)
}

/// Re-reads the given library files (e.g. after a tag edit) through the same
/// per-file path as the scanner, so album grouping and covers follow the new
/// tags. Files that are not in the library are ignored. Returns the number
/// of files updated.
pub fn rescan_files(lib: &Library, files: &[(String, i64)]) -> Result<usize> {
    let mut by_folder: Vec<(i64, Vec<&str>)> = Vec::new();
    for (path, folder_id) in files {
        match by_folder.iter_mut().find(|(id, _)| id == folder_id) {
            Some((_, list)) => list.push(path),
            None => by_folder.push((*folder_id, vec![path])),
        }
    }
    let covered = load_covered(&lib.conn())?;
    let now = unix_secs(SystemTime::now());
    let mut updated = 0;
    for (folder_id, paths) in by_folder {
        let mut sc = Scanner {
            lib,
            folder_id,
            folder: String::new(),
            covered: covered.clone(),
            dir_cover_cache: HashMap::new(),
            pictured: HashSet::new(),
            touched_dirs: HashSet::new(),
            now,
            stats: ScanStats::default(),
            last_progress: Instant::now(),
        };
        let mut batch = Vec::with_capacity(paths.len());
        for path_str in paths {
            let path = Path::new(path_str);
            let meta = std::fs::metadata(path)?;
            let mtime = meta.modified().map(unix_secs).unwrap_or(0);
            let size = i64::try_from(meta.len()).unwrap_or(i64::MAX);
            batch.push(sc.parse(path, path_str.to_owned(), mtime, size));
        }
        updated += batch.len();
        sc.flush(&mut batch)?;
        let orphan_covers = {
            let mut conn = lib.conn();
            let tx = conn.transaction()?;
            db::regroup_albums_in_dirs(&tx, &sc.touched_dirs)?;
            let covers = db::delete_empty_albums(&tx)?;
            tx.commit()?;
            covers
        };
        remove_cover_files(&orphan_covers);
    }
    lib.bump();
    Ok(updated)
}

#[cfg(test)]
mod filename_fallback_tests {
    use super::parse_filename_fallback;

    #[test]
    fn parses_artist_and_title_from_common_messy_filenames() {
        assert_eq!(
            parse_filename_fallback("Kaan Tangöze - Bekle Dedi Gitti"),
            (Some("Kaan Tangöze".into()), "Bekle Dedi Gitti".into())
        );
        assert_eq!(
            parse_filename_fallback("01 - Daft Punk - Too Long"),
            (Some("Daft Punk".into()), "Too Long".into())
        );
        assert_eq!(
            parse_filename_fallback("1-04. Radiohead – Creep"),
            (Some("Radiohead".into()), "Creep".into())
        );
        assert_eq!(
            parse_filename_fallback("Kaan_Tangoze_-_Haslayin_Beni"),
            (Some("Kaan Tangoze".into()), "Haslayin Beni".into())
        );
        assert_eq!(
            parse_filename_fallback("03. Untitled Demo"),
            (None, "Untitled Demo".into())
        );
        assert_eq!(
            parse_filename_fallback("Track - 01"),
            (None, "Track - 01".into())
        );
    }

    #[test]
    fn parses_artist_album_year_disc_and_track_from_folder_hierarchy() {
        use std::path::Path;
        let root = Path::new("/library/Music");

        let fb = super::parse_path_fallback(
            Path::new("/library/Music/Radiohead/OK Computer (1997)/01 - Airbag.flac"),
            Some(root),
        );
        assert_eq!(fb.artist.as_deref(), Some("Radiohead"));
        assert_eq!(fb.album.as_deref(), Some("OK Computer"));
        assert_eq!(fb.title, "Airbag");
        assert_eq!(fb.track_no, Some(1));
        assert_eq!(fb.disc_no, None);
        assert_eq!(fb.year, Some(1997));

        let multi_disc = super::parse_path_fallback(
            Path::new("/library/Music/Pink Floyd/The Wall [1979]/CD2/04. Comfortably Numb.mp3"),
            Some(root),
        );
        assert_eq!(multi_disc.artist.as_deref(), Some("Pink Floyd"));
        assert_eq!(multi_disc.album.as_deref(), Some("The Wall"));
        assert_eq!(multi_disc.title, "Comfortably Numb");
        assert_eq!(multi_disc.disc_no, Some(2));
        assert_eq!(multi_disc.track_no, Some(4));
        assert_eq!(multi_disc.year, Some(1979));

        let single_level = super::parse_path_fallback(
            Path::new("/library/Music/Daft Punk - Discovery (2001)/03 Digital Love.mp3"),
            Some(root),
        );
        assert_eq!(single_level.artist.as_deref(), Some("Daft Punk"));
        assert_eq!(single_level.album.as_deref(), Some("Discovery"));
        assert_eq!(single_level.title, "Digital Love");
        assert_eq!(single_level.track_no, Some(3));
        assert_eq!(single_level.year, Some(2001));

        let generic = super::parse_path_fallback(
            Path::new("/home/user/Downloads/Kaan Tangöze - Bekle Dedi Gitti.m4a"),
            None,
        );
        assert_eq!(generic.artist.as_deref(), Some("Kaan Tangöze"));
        assert_eq!(generic.album, None);
        assert_eq!(generic.title, "Bekle Dedi Gitti");
    }
}
