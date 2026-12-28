//! Autoplay service (decision K18): when the last song of the queue starts
//! and nothing would follow, a background thread picks fitting songs from
//! the library (`library::autoplay`) and appends them, so playback goes on
//! without a gap. Songs played in this session or still queued are not
//! picked again; when the whole library has been played, the session's
//! played set starts over.

use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use crate::library::Library;
use crate::player::{Player, PlayerSnapshot, Status};
use crate::queue::{RepeatMode, Track};

/// How many songs one top-up adds.
const BATCH: usize = 5;
/// How many of the last queued songs describe "what was playing".
const SEEDS: usize = 5;

/// RAII guard that pauses autoplay top-ups while a multi-track external batch
/// (such as an online album) is still resolving and queuing its remaining items.
pub struct AutoplayHold {
    autoplay: Arc<Autoplay>,
}

impl Drop for AutoplayHold {
    fn drop(&mut self) {
        self.autoplay.holds.fetch_sub(1, Ordering::SeqCst);
    }
}

#[derive(Default)]
pub struct Autoplay {
    busy: AtomicBool,
    holds: AtomicUsize,
    played: Mutex<HashSet<String>>,
    /// Queue version for which nothing could be found (do not retry it).
    gave_up: Mutex<Option<u64>>,
}

impl Autoplay {
    /// Temporarily defers autoplay top-ups until the returned guard is dropped.
    pub fn hold(self: &Arc<Self>) -> AutoplayHold {
        self.holds.fetch_add(1, Ordering::SeqCst);
        AutoplayHold {
            autoplay: Arc::clone(self),
        }
    }

    /// Called with every player state; starts a top-up when needed.
    pub fn on_state(
        self: &Arc<Self>,
        snap: &PlayerSnapshot,
        enabled: bool,
        player: Arc<Player>,
        lib: Arc<Library>,
    ) {
        let Some(current) = &snap.current else {
            return;
        };
        self.played
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(current.path.clone());
        let needed = enabled
            && self.holds.load(Ordering::SeqCst) == 0
            && snap.next_track.is_none()
            && snap.repeat == RepeatMode::Off
            && snap.status != Status::Stopped;
        if !needed
            || *self.gave_up.lock().unwrap_or_else(|e| e.into_inner()) == Some(snap.queue_version)
            || self.busy.swap(true, Ordering::SeqCst)
        {
            return;
        }
        let this = Arc::clone(self);
        let version = snap.queue_version;
        std::thread::spawn(move || {
            if !this.top_up(&player, &lib) {
                *this.gave_up.lock().unwrap_or_else(|e| e.into_inner()) = Some(version);
            }
            this.busy.store(false, Ordering::SeqCst);
        });
    }

    /// Appends fitting songs; false when nothing could be found.
    fn top_up(&self, player: &Player, lib: &Library) -> bool {
        let items = player.queue_page(0, usize::MAX);
        let queued: Vec<String> = items.iter().map(|t| t.path.clone()).collect();
        let tail: Vec<_> = items.iter().rev().take(SEEDS).rev().collect();
        let seeds: Vec<String> = tail.iter().map(|t| t.path.clone()).collect();
        let artist_hints: Vec<String> = tail
            .iter()
            .map(|t| t.artist.trim())
            .filter(|a| !a.is_empty())
            .map(str::to_owned)
            .collect();
        let mut exclude: HashSet<String> = queued.iter().cloned().collect();
        exclude.extend(
            self.played
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .iter()
                .cloned(),
        );
        let mut picks = lib
            .autoplay_picks_with_artists(&seeds, &artist_hints, &exclude, BATCH)
            .unwrap_or_else(|e| {
                log::warn!("autoplay: {e}");
                Vec::new()
            });
        if picks.is_empty() {
            // Everything was played: start over (still not what is queued).
            self.played
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clear();
            let exclude: HashSet<String> = queued.iter().cloned().collect();
            picks = lib
                .autoplay_picks_with_artists(&seeds, &artist_hints, &exclude, BATCH)
                .unwrap_or_default();
        }
        if picks.is_empty() {
            return false;
        }
        log::info!("autoplay: adding {} songs", picks.len());
        let tracks: Vec<Track> = picks
            .into_iter()
            .map(|t| Track {
                path: PathBuf::from(t.path),
                title: Some(t.title),
                artist: Some(t.artist),
                keep_on_restore: false,
            })
            .collect();
        if let Err(e) = player.append(tracks) {
            log::warn!("autoplay: {e}");
            return false;
        }
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::library::Hooks;
    use crate::player::bulk_tests::Silent;
    use std::time::{Duration, Instant};

    fn setup() -> (tempfile::TempDir, Arc<Library>, Arc<Player>) {
        let tmp = tempfile::tempdir().unwrap();
        let lib = Library::open(
            &tmp.path().join("db.sqlite3"),
            &tmp.path().join("covers"),
            Hooks::none(),
        )
        .unwrap();
        let folder = lib.add_folder(tmp.path().to_str().unwrap()).unwrap();
        for (path, artist) in [("a", "X"), ("b", "X"), ("c", "Y"), ("d", "Z")] {
            lib.conn()
                .execute(
                    "INSERT INTO tracks(folder_id, path, mtime, size, title, artist, added_at)
                     VALUES (?1, ?2, 0, 0, ?2, ?3, 0)",
                    rusqlite::params![folder, path, artist],
                )
                .unwrap();
        }
        let player = Arc::new(Player::new(Box::new(Silent), Box::new(|_| {})));
        (tmp, Arc::new(lib), player)
    }

    fn wait_idle(auto: &Autoplay) {
        let start = Instant::now();
        while auto.busy.load(Ordering::SeqCst) && start.elapsed() < Duration::from_secs(5) {
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    #[test]
    fn the_last_song_gets_fitting_songs_after_it() {
        let (_tmp, lib, player) = setup();
        let auto = Arc::new(Autoplay::default());
        let snap = player.replace_queue(vec![PathBuf::from("a")], 0).unwrap();
        assert!(snap.next_track.is_none());
        auto.on_state(&snap, true, Arc::clone(&player), Arc::clone(&lib));
        wait_idle(&auto);
        let queue: Vec<String> = player
            .queue_page(0, 10)
            .into_iter()
            .map(|t| t.path)
            .collect();
        assert_eq!(queue.len(), 4, "{queue:?}");
        assert_eq!(queue[0], "a");
        assert_eq!(queue[1], "b", "the same artist comes first");
        assert!(
            player.snapshot().next_track.is_some(),
            "no gap: the next song is set"
        );
    }

    #[test]
    fn nothing_is_added_when_off_or_repeating() {
        let (_tmp, lib, player) = setup();
        let auto = Arc::new(Autoplay::default());
        let snap = player.replace_queue(vec![PathBuf::from("a")], 0).unwrap();
        auto.on_state(&snap, false, Arc::clone(&player), Arc::clone(&lib));
        wait_idle(&auto);
        assert_eq!(player.queue_page(0, 10).len(), 1);
        let snap = player.set_repeat(RepeatMode::All).unwrap();
        auto.on_state(&snap, true, Arc::clone(&player), Arc::clone(&lib));
        wait_idle(&auto);
        assert_eq!(player.queue_page(0, 10).len(), 1);
    }

    #[test]
    fn external_stream_track_seeds_similar_local_artist_tracks() {
        let (_tmp, lib, player) = setup();
        let auto = Arc::new(Autoplay::default());
        let stream = Track {
            path: PathBuf::from("https://stream.example.invalid/robot-rock.mp3"),
            title: Some("Robot Rock".to_owned()),
            artist: Some("X".to_owned()),
            keep_on_restore: false,
        };
        let snap = player.replace_queue(vec![stream], 0).unwrap();
        assert!(snap.next_track.is_none());
        auto.on_state(&snap, true, Arc::clone(&player), Arc::clone(&lib));
        wait_idle(&auto);
        let queue: Vec<String> = player
            .queue_page(0, 10)
            .into_iter()
            .map(|t| t.path)
            .collect();
        assert_eq!(queue.len(), 5, "{queue:?}");
        assert_eq!(queue[0], "https://stream.example.invalid/robot-rock.mp3");
        // Artist "X" owns local tracks "a" and "b"; both should be prioritized ahead of Y/Z.
        assert!(
            (queue[1] == "a" || queue[1] == "b") && (queue[2] == "a" || queue[2] == "b"),
            "expected matching local artist tracks first, got {queue:?}"
        );
        assert!(player.snapshot().next_track.is_some());
    }

    #[test]
    fn external_stream_unknown_artist_still_continues_with_local_tracks() {
        let (_tmp, lib, player) = setup();
        let auto = Arc::new(Autoplay::default());
        let stream = Track {
            path: PathBuf::from("https://stream.example.invalid/brand-new.mp3"),
            title: Some("Brand New".to_owned()),
            artist: Some("Totally Unknown Artist".to_owned()),
            keep_on_restore: false,
        };
        let snap = player.replace_queue(vec![stream], 0).unwrap();
        auto.on_state(&snap, true, Arc::clone(&player), Arc::clone(&lib));
        wait_idle(&auto);
        let queue = player.queue_page(0, 10);
        assert_eq!(queue.len(), 5, "should still continue with local library");
        assert!(player.snapshot().next_track.is_some());
    }

    #[test]
    fn autoplay_hold_waits_for_online_album_to_queue_before_topping_up() {
        let (_tmp, lib, player) = setup();
        let auto = Arc::new(Autoplay::default());
        let hold = auto.hold();

        let track1 = Track {
            path: PathBuf::from("https://stream.example.invalid/album-1.mp3"),
            title: Some("Track 1".to_owned()),
            artist: Some("X".to_owned()),
            keep_on_restore: false,
        };
        let track2 = Track {
            path: PathBuf::from("https://stream.example.invalid/album-2.mp3"),
            title: Some("Track 2".to_owned()),
            artist: Some("X".to_owned()),
            keep_on_restore: false,
        };
        let snap = player.replace_queue(vec![track1], 0).unwrap();
        auto.on_state(&snap, true, Arc::clone(&player), Arc::clone(&lib));
        wait_idle(&auto);
        assert_eq!(
            player.queue_page(0, 10).len(),
            1,
            "autoplay must wait while online album is still queuing"
        );

        let anchor = snap.current.as_ref().unwrap().id;
        player.insert_after(anchor, track2).unwrap();
        drop(hold);

        // Still on track 1 with track 2 queued next -> album plays uninterrupted.
        let snap = player.snapshot();
        assert!(snap.next_track.is_some());
        auto.on_state(&snap, true, Arc::clone(&player), Arc::clone(&lib));
        wait_idle(&auto);
        assert_eq!(player.queue_page(0, 10).len(), 2);

        // Advance to the last track of the online album -> now autoplay appends local similar tracks.
        let snap = player.next().unwrap();
        assert!(snap.next_track.is_none());
        auto.on_state(&snap, true, Arc::clone(&player), Arc::clone(&lib));
        wait_idle(&auto);
        let queue: Vec<String> = player
            .queue_page(0, 10)
            .into_iter()
            .map(|t| t.path)
            .collect();
        assert_eq!(queue.len(), 6, "{queue:?}");
        assert_eq!(queue[0], "https://stream.example.invalid/album-1.mp3");
        assert_eq!(queue[1], "https://stream.example.invalid/album-2.mp3");
        assert!(
            queue[2] == "a" || queue[2] == "b",
            "local tracks by same artist should follow the online album: {queue:?}"
        );
    }
}
