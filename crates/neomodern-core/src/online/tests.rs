use super::*;
use hound::{SampleFormat, WavSpec, WavWriter};
use lofty::file::TaggedFileExt;
use lofty::picture::PictureType;
use lofty::prelude::{Accessor, ItemKey};

#[test]
fn parses_itunes_album_search_and_upgrades_artwork() {
    let json = r#"{
        "resultCount": 2,
        "results": [
            {
                "wrapperType": "collection",
                "collectionId": 42,
                "collectionName": "Discovery",
                "artistName": "Daft Punk",
                "trackCount": 14,
                "releaseDate": "2001-03-12T08:00:00Z",
                "artworkUrl100": "https://example.com/100x100bb.jpg"
            },
            {
                "wrapperType": "collection",
                "collectionId": 43,
                "collectionName": "  "
            }
        ]
    }"#;
    let albums = parse_itunes_albums(json).unwrap();
    assert_eq!(albums.len(), 1);
    assert_eq!(albums[0].id, "itunes:42");
    assert_eq!(albums[0].title, "Discovery");
    assert_eq!(albums[0].artist, "Daft Punk");
    assert_eq!(albums[0].year, Some(2001));
    assert_eq!(albums[0].track_count, 14);
    assert_eq!(
        albums[0].cover_url.as_deref(),
        Some("https://example.com/1000x1000bb.jpg")
    );
}

#[test]
fn parses_itunes_album_lookup_and_sorts_discs_and_tracks() {
    let fallback = OnlineAlbum {
        id: "itunes:99".into(),
        title: "Fallback".into(),
        artist: "Band".into(),
        year: None,
        track_count: 0,
        cover: None,
        cover_url: None,
        source_url: None,
    };
    let json = r#"{
        "results": [
            {
                "wrapperType": "collection",
                "collectionId": 99,
                "collectionName": "Real Album",
                "artistName": "Album Artist",
                "releaseDate": "2015-06-01T00:00:00Z",
                "trackCount": 2,
                "artworkUrl100": "https://cdn/100x100bb.jpg"
            },
            {
                "wrapperType": "track",
                "trackId": 200,
                "trackName": "Disc Two",
                "artistName": "Guest",
                "discNumber": 2,
                "trackNumber": 1,
                "trackTimeMillis": 185000
            },
            {
                "wrapperType": "track",
                "trackId": 100,
                "trackName": "Opening",
                "artistName": "Album Artist",
                "discNumber": 1,
                "trackNumber": 1,
                "trackTimeMillis": 210500
            }
        ]
    }"#;
    let detail = parse_itunes_album_detail(json, &fallback).unwrap();
    assert_eq!(detail.album.title, "Real Album");
    assert_eq!(detail.album.artist, "Album Artist");
    assert_eq!(detail.album.year, Some(2015));
    assert_eq!(detail.tracks.len(), 2);
    assert_eq!(detail.tracks[0].title, "Opening");
    assert_eq!(detail.tracks[0].duration_seconds, Some(210.5));
    assert_eq!(detail.tracks[1].title, "Disc Two");
    assert_eq!(detail.tracks[1].artist, "Guest");
    assert_eq!(detail.tracks[1].album_artist, "Album Artist");
}

#[test]
fn parses_ytdlp_flat_search_and_playlist_json() {
    let search_json = r#"{
        "_type": "playlist",
        "title": "ytsearch12:duman",
        "entries": [
            {
                "id": "abc123",
                "title": "Seni Kendime Sakladim",
                "uploader": "Duman - Topic",
                "duration": 244.0,
                "thumbnails": [{"url": "https://img/hq.jpg"}]
            }
        ]
    }"#;
    let res = parse_ytdlp_flat_json(search_json, None).unwrap();
    assert!(res.albums.is_empty());
    assert_eq!(res.tracks.len(), 1);
    assert_eq!(res.tracks[0].artist, "Duman");
    assert_eq!(
        res.tracks[0].source_url.as_deref(),
        Some("https://www.youtube.com/watch?v=abc123")
    );

    let playlist_url = "https://youtube.com/playlist?list=PL1";
    let playlist_json = r#"{
        "_type": "playlist",
        "id": "PL1",
        "title": "My Album",
        "channel": "Artist Name - Topic",
        "entries": [
            {"id": "t1", "title": "First", "duration": 100},
            {"id": "t2", "title": "Second", "duration": 200}
        ]
    }"#;
    let pl = parse_ytdlp_flat_json(playlist_json, Some(playlist_url)).unwrap();
    assert_eq!(pl.albums.len(), 1);
    assert_eq!(pl.albums[0].id, format!("ytpl:{playlist_url}"));
    assert_eq!(pl.albums[0].artist, "Artist Name");
    assert_eq!(pl.tracks.len(), 2);
    assert_eq!(pl.tracks[0].album, "My Album");
    assert_eq!(pl.tracks[0].track_no, Some(1));
    assert_eq!(pl.tracks[1].track_no, Some(2));
}

#[test]
fn sanitizes_paths_and_formats_album_and_single_destinations() {
    assert_eq!(safe_segment("A/B:C?*  D."), "A_B_C__ D");
    assert_eq!(safe_segment("...   "), "Unknown");

    let album_track = OnlineTrack {
        id: "1".into(),
        title: "Track: One".into(),
        artist: "Song Artist".into(),
        album: "Record/Name".into(),
        album_artist: "Album:Artist".into(),
        track_no: Some(3),
        disc_no: Some(2),
        year: Some(2021),
        duration_seconds: None,
        source_url: None,
        cover: None,
        cover_url: None,
        genre: None,
    };
    let (dirs, stem) = target_track_stem(&album_track);
    assert_eq!(dirs, ["Album_Artist", "Record_Name (2021)"]);
    assert_eq!(stem, "2-03 - Track_ One");

    let single = OnlineTrack {
        album: String::new(),
        album_artist: String::new(),
        artist: "Solo Artist".into(),
        track_no: None,
        disc_no: None,
        ..album_track
    };
    let (dirs, stem) = target_track_stem(&single);
    assert_eq!(dirs, ["Solo Artist"]);
    assert_eq!(stem, "Track_ One");
}

#[test]
fn yt_search_query_prefers_source_url_else_artist_title() {
    let mut track = OnlineTrack {
        id: "1".into(),
        title: "Aman Aman".into(),
        artist: "Duman".into(),
        album: String::new(),
        album_artist: String::new(),
        track_no: None,
        disc_no: None,
        year: None,
        duration_seconds: None,
        source_url: Some("https://www.youtube.com/watch?v=xyz".into()),
        cover: None,
        cover_url: None,
        genre: None,
    };
    assert_eq!(
        yt_search_query(&track),
        "https://www.youtube.com/watch?v=xyz"
    );
    track.source_url = None;
    assert_eq!(yt_search_query(&track), "ytsearch1:Duman - Aman Aman");
}

#[test]
fn writes_tags_and_cover_to_downloaded_audio_file() {
    let tmp = tempfile::tempdir().unwrap();
    let wav = tmp.path().join("song.wav");
    let spec = WavSpec {
        channels: 1,
        sample_rate: 8000,
        bits_per_sample: 16,
        sample_format: SampleFormat::Int,
    };
    let mut writer = WavWriter::create(&wav, spec).unwrap();
    for _ in 0..800 {
        writer.write_sample(0i16).unwrap();
    }
    writer.finalize().unwrap();

    let png = [&[0x89u8, b'P', b'N', b'G'][..], b"fake cover"].concat();
    let track = OnlineTrack {
        id: "1".into(),
        title: "Downloaded Song".into(),
        artist: "Singer".into(),
        album: "New Record".into(),
        album_artist: "Band".into(),
        track_no: Some(4),
        disc_no: Some(1),
        year: Some(2024),
        duration_seconds: Some(10.0),
        source_url: None,
        cover: None,
        cover_url: None,
        genre: Some("  rock  ".into()),
    };
    write_downloaded_tags(&wav, &track, Some(&png)).unwrap();

    let tagged = lofty::read_from_path(&wav).unwrap();
    let tag = tagged.primary_tag().or_else(|| tagged.first_tag()).unwrap();
    assert_eq!(tag.title().as_deref(), Some("Downloaded Song"));
    assert_eq!(tag.artist().as_deref(), Some("Singer"));
    assert_eq!(tag.album().as_deref(), Some("New Record"));
    assert_eq!(tag.get_string(ItemKey::AlbumArtist), Some("Band"));
    assert_eq!(tag.track(), Some(4));
    assert_eq!(tag.disk(), Some(1));
    assert_eq!(tag.date().map(|d| d.year), Some(2024));
    assert_eq!(tag.genre().as_deref(), Some("Rock"));
    assert_eq!(tag.pictures().len(), 1);
    assert_eq!(tag.pictures()[0].pic_type(), PictureType::CoverFront);
}

#[test]
fn audio_download_args_remux_without_reencoding() {
    // ffmpeg available: prefer the Opus stream and remux it to .opus.
    let opus = audio_download_args(true, false);
    assert!(
        opus.contains(&"bestaudio[acodec=opus]/bestaudio"),
        "{opus:?}"
    );
    assert!(opus.contains(&"--audio-format") && opus.contains(&"opus"));
    assert!(opus.contains(&"--audio-quality") && opus.contains(&"0"));
    assert!(!opus.contains(&"m4a"));

    // No ffmpeg: fetch an m4a stream directly (no AAC re-encode).
    let no_ffmpeg = audio_download_args(false, false);
    assert_eq!(no_ffmpeg, vec!["-f", "bestaudio[ext=m4a]/bestaudio"]);

    // Explicit m4a preference: direct m4a stream, remuxed when ffmpeg exists.
    let m4a = audio_download_args(true, true);
    assert!(m4a.contains(&"bestaudio[ext=m4a]/bestaudio"));
    assert!(m4a.contains(&"--audio-format") && m4a.contains(&"m4a"));
    assert_eq!(
        audio_download_args(false, true),
        vec!["-f", "bestaudio[ext=m4a]/bestaudio"]
    );
    // Never the old lossy Opus -> AAC default.
    assert!(!m4a.contains(&"bestaudio/best"));
    assert!(!opus.contains(&"bestaudio/best"));
}

#[test]
fn parses_deezer_artist_and_filters_wikipedia_bio() {
    let dz = r#"{
        "data": [
            {"name": "Someone Else", "picture_xl": "https://img/other.jpg"},
            {"name": "Duman", "picture_xl": "https://img/duman.jpg"}
        ]
    }"#;
    assert_eq!(
        parse_deezer_artist_image(dz, "duman").as_deref(),
        Some("https://img/duman.jpg")
    );

    let non_music = r#"{
        "type": "standard",
        "description": "Chemical element",
        "extract": "Mercury is a chemical element with symbol Hg."
    }"#;
    assert_eq!(parse_wikipedia_bio(non_music), None);

    let band = r#"{
        "type": "standard",
        "description": "Turkish rock band",
        "extract": "Duman is a Turkish rock band formed in 1999 in Istanbul."
    }"#;
    assert!(parse_wikipedia_bio(band).is_some());
}

#[cfg(unix)]
mod ytdlp_process {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    /// A stand-in `yt-dlp` that runs `body` as a shell script.
    fn fake_ytdlp(dir: &Path, body: &str) -> String {
        let path = dir.join("yt-dlp");
        std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        path.to_string_lossy().into_owned()
    }

    #[test]
    fn passes_utf8_flags_and_reads_large_output() {
        let tmp = tempfile::tempdir().unwrap();
        // Echo the arguments and the UTF-8 env, then 1 MB more than a pipe holds.
        let bin = fake_ytdlp(
            tmp.path(),
            r#"echo "$@ $PYTHONUTF8"; head -c 1048576 /dev/zero | tr '\0' 'x'"#,
        );
        let out = run_ytdlp_bytes(&bin, &["-g", "q"], Duration::from_secs(10), &|| false).unwrap();
        let text = String::from_utf8(out).unwrap();
        assert!(
            text.starts_with("--encoding utf-8 -g q 1\n"),
            "{}",
            &text[..40]
        );
        assert_eq!(text.len(), "--encoding utf-8 -g q 1\n".len() + 1_048_576);
    }

    #[test]
    fn kills_a_hung_process_after_the_timeout() {
        let tmp = tempfile::tempdir().unwrap();
        let bin = fake_ytdlp(tmp.path(), "sleep 30");
        let started = std::time::Instant::now();
        let err = run_ytdlp_bytes(&bin, &[], Duration::from_millis(300), &|| false).unwrap_err();
        assert!(err.to_string().contains("timed out"), "{err}");
        assert!(started.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn stops_when_cancelled() {
        let tmp = tempfile::tempdir().unwrap();
        let bin = fake_ytdlp(tmp.path(), "sleep 30");
        let started = std::time::Instant::now();
        let cancel_after = started + Duration::from_millis(200);
        let err = run_ytdlp_bytes(&bin, &[], Duration::from_secs(60), &|| {
            std::time::Instant::now() >= cancel_after
        })
        .unwrap_err();
        assert!(matches!(err, OnlineError::Cancelled), "{err}");
        assert!(started.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn reports_stderr_of_a_failed_run() {
        let tmp = tempfile::tempdir().unwrap();
        let bin = fake_ytdlp(tmp.path(), "echo 'ERROR: no video' >&2; exit 1");
        let err = run_ytdlp_bytes(&bin, &[], Duration::from_secs(10), &|| false).unwrap_err();
        assert_eq!(err.to_string(), "ERROR: no video");
    }

    #[test]
    fn finds_the_download_when_the_printed_path_is_unusable() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("Şebnem Ferah").join("Kelebek (1996)");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("01 - Çakıl Taşları.m4a.part"), b"partial").unwrap();
        std::fs::write(dir.join("01 - Çakıl Taşları.webp"), b"thumb").unwrap();
        std::fs::write(dir.join("01 - Çakıl Taşları.m4a"), b"audio").unwrap();
        // The printed path came back mangled; the download still succeeds.
        let bin = fake_ytdlp(tmp.path(), "echo '/garbled/01 - ??ak?l Ta?lar?.m4a'");
        let track = OnlineTrack {
            id: "itunes:1".into(),
            title: "Çakıl Taşları".into(),
            artist: "Şebnem Ferah".into(),
            album: "Kelebek".into(),
            album_artist: "Şebnem Ferah".into(),
            track_no: Some(1),
            disc_no: Some(1),
            year: Some(1996),
            duration_seconds: None,
            source_url: None,
            cover: None,
            cover_url: None,
            genre: None,
        };
        let path =
            download_one_track(&track, tmp.path(), &bin, true, None, None, &|| false).unwrap();
        assert_eq!(path, dir.join("01 - Çakıl Taşları.m4a"));
    }
}

fn album_track(title: &str, artist: &str, seconds: f64) -> OnlineTrack {
    OnlineTrack {
        id: "itunes:1".into(),
        title: title.into(),
        artist: artist.into(),
        album: "Album".into(),
        album_artist: artist.into(),
        track_no: Some(1),
        disc_no: Some(1),
        year: Some(1996),
        duration_seconds: Some(seconds),
        source_url: None,
        cover: None,
        cover_url: None,
        genre: None,
    }
}

fn hit(url: &str, title: &str, channel: &str, seconds: f64) -> YtCandidate {
    YtCandidate {
        url: url.into(),
        title: title.into(),
        channel: channel.into(),
        duration_seconds: Some(seconds),
    }
}

#[test]
fn chooses_the_album_recording_over_live_and_wrong_length_hits() {
    let track = album_track("Bu Akşam", "Duman", 245.0);
    let hits = [
        hit("u/live", "Duman - Bu Akşam (Live)", "Duman", 251.0),
        hit(
            "u/clip",
            "Duman - Bu Akşam (Official Video)",
            "DumanVEVO",
            290.0,
        ),
        hit("u/topic", "Bu Akşam", "Duman - Topic", 246.0),
        hit("u/cover", "Bu Akşam cover", "Someone", 244.0),
    ];
    assert_eq!(choose_candidate(&track, &hits).as_deref(), Some("u/topic"));

    // Without a Topic upload the closest plain upload wins, not the live one.
    let hits = [
        hits[0].clone(),
        hits[1].clone(),
        hit("u/plain", "Duman - Bu Akşam", "x", 247.0),
    ];
    assert_eq!(choose_candidate(&track, &hits).as_deref(), Some("u/plain"));
}

#[test]
fn a_live_track_may_pick_a_live_upload_and_bad_hits_fall_back() {
    let track = album_track("Hayatı Tespih Yapmışım (Live)", "Barış Manço", 300.0);
    let hits = [hit("u/live", "Hayatı Tespih Yapmışım (Live)", "x", 301.0)];
    assert_eq!(choose_candidate(&track, &hits).as_deref(), Some("u/live"));

    // Every hit is far too short or long: no pick, the caller falls back.
    let track = album_track("Song", "Band", 200.0);
    let hits = [
        hit("u/a", "Song", "x", 60.0),
        hit("u/b", "Song", "x", 600.0),
    ];
    assert_eq!(choose_candidate(&track, &hits), None);
}

#[test]
fn whole_words_only_for_variant_markers() {
    let track = album_track("Oliver", "Band", 200.0);
    let hits = [hit("u/a", "Band - Oliver", "x", 200.0)];
    assert_eq!(choose_candidate(&track, &hits).as_deref(), Some("u/a"));
}

#[test]
fn parses_search_hits_with_channel_and_duration() {
    let json = r#"{"_type":"playlist","entries":[
        {"id":"abc","title":"Bu Akşam","channel":"Duman - Topic","duration":246.0},
        {"id":"def","title":"Other","uploader":"Up","url":"https://www.youtube.com/watch?v=def"}
    ]}"#;
    let hits = parse_yt_candidates(json).unwrap();
    assert_eq!(hits.len(), 2);
    assert_eq!(hits[0].url, "https://www.youtube.com/watch?v=abc");
    assert_eq!(hits[0].channel, "Duman - Topic");
    assert_eq!(hits[1].channel, "Up");
    assert_eq!(hits[1].duration_seconds, None);
}

// ---- offline mode and the per-feature internet switches ----

fn net_block_on<F: std::future::Future>(fut: F) -> F::Output {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(fut)
}

fn test_library(dir: &Path) -> Arc<Library> {
    Arc::new(
        Library::open(
            &dir.join("lib.sqlite3"),
            &dir.join("covers"),
            crate::library::Hooks::none(),
        )
        .unwrap(),
    )
}

fn test_service(dir: &Path, policy: &Arc<NetPolicy>) -> OnlineService {
    OnlineService::new(
        dir.join("online-covers"),
        dir.join("downloads"),
        Arc::new(|_| {}),
        Arc::clone(policy),
    )
}

/// A "yt-dlp" that records every start in `marker`.
#[cfg(unix)]
fn marker_ytdlp(dir: &Path) -> (PathBuf, PathBuf) {
    use std::os::unix::fs::PermissionsExt;
    let marker = dir.join("ytdlp-started");
    let script = dir.join("yt-dlp");
    std::fs::write(
        &script,
        format!(
            "#!/bin/sh\necho started >> '{}'\necho 2099.01.01\n",
            marker.display()
        ),
    )
    .unwrap();
    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).unwrap();
    (script, marker)
}

#[test]
fn online_entry_points_are_refused_when_online_is_off() {
    let dir = tempfile::tempdir().unwrap();
    let lib = test_library(dir.path());
    let store = SessionStore::new(dir.path().join("session.json"));
    let policy = store.net_policy();
    let svc = test_service(dir.path(), &policy);
    let track = album_track("Song", "Artist", 100.0);
    let album = OnlineAlbum {
        id: "itunes:1".into(),
        title: "Album".into(),
        artist: "Artist".into(),
        year: None,
        track_count: 1,
        cover: None,
        cover_url: None,
        source_url: None,
    };
    let request = || DownloadRequest {
        kind: DownloadKind::Track,
        title: "Song".into(),
        artist: "Artist".into(),
        cover: None,
        tracks: vec![album_track("Song", "Artist", 100.0)],
    };

    type TurnOff = Box<dyn Fn(&NetPolicy)>;
    let cases: [(&str, TurnOff); 3] = [
        ("offline mode", Box::new(|p| p.set_offline(true))),
        (
            "online switch",
            Box::new(|p| p.set_feature(Feature::Online, false)),
        ),
        (
            "both",
            Box::new(|p| {
                p.set_offline(true);
                p.set_feature(Feature::Online, false);
            }),
        ),
    ];
    for (name, off) in cases {
        policy.set_offline(false);
        policy.set_feature(Feature::Online, true);
        off(&policy);
        let msg = |e: OnlineError| e.to_string();
        assert_eq!(
            net_block_on(svc.search("some query", "yt-dlp")).map_err(msg),
            Err("disabled in Settings".to_string()),
            "{name}"
        );
        assert_eq!(
            net_block_on(svc.album_detail(&album, "yt-dlp")).map_err(msg),
            Err("disabled in Settings".to_string()),
            "{name}"
        );
        assert_eq!(
            net_block_on(svc.resolve_stream(&track, "yt-dlp")).map_err(msg),
            Err("disabled in Settings".to_string()),
            "{name}"
        );
        assert_eq!(
            svc.enqueue_download(request(), &store, &lib).map_err(msg),
            Err("disabled in Settings".to_string()),
            "{name}"
        );
        assert!(svc.downloads().is_empty(), "{name}");
    }
}

#[cfg(unix)]
#[test]
fn status_does_not_run_ytdlp_when_online_is_off() {
    let dir = tempfile::tempdir().unwrap();
    let lib = test_library(dir.path());
    let store = SessionStore::new(dir.path().join("session.json"));
    let (script, marker) = marker_ytdlp(dir.path());
    store.set_ytdlp_path(Some(script));
    let policy = store.net_policy();
    let svc = test_service(dir.path(), &policy);

    policy.set_offline(true);
    let status = svc.status(&store, &lib);
    assert!(!status.ytdlp_available && status.ytdlp_version.is_none());
    assert!(!status.ffmpeg_available);
    policy.set_offline(false);
    policy.set_feature(Feature::Online, false);
    assert!(!svc.status(&store, &lib).ytdlp_available);
    assert!(!marker.exists(), "yt-dlp must not be started");

    // Other switches off, online on: the tool is probed as before.
    policy.set_feature(Feature::Online, true);
    for f in [Feature::Lyrics, Feature::ArtistInfo, Feature::Metadata] {
        policy.set_feature(f, false);
    }
    let status = svc.status(&store, &lib);
    assert!(status.ytdlp_available);
    assert!(marker.exists());
}

#[cfg(unix)]
#[test]
fn queued_downloads_are_skipped_without_starting_ytdlp() {
    let dir = tempfile::tempdir().unwrap();
    let lib = test_library(dir.path());
    let (script, marker) = marker_ytdlp(dir.path());
    let policy = Arc::new(NetPolicy::default());
    policy.set_offline(true);

    let job = |id| DownloadJob {
        id,
        kind: DownloadKind::Track,
        title: "Song".into(),
        artist: "Artist".into(),
        cover: None,
        state: DownloadState::Queued,
        done_tracks: 0,
        total_tracks: 1,
        current_track: None,
        error: None,
        output_dir: None,
    };
    let jobs = Arc::new(Mutex::new(vec![job(1), job(2)]));
    let (tx, rx) = mpsc::channel();
    for id in [1, 2] {
        tx.send(DownloadWork {
            job_id: id,
            tracks: vec![album_track("Song", "Artist", 100.0)],
            download_dir: dir.path().join("out"),
            ytdlp_bin: script.to_string_lossy().into_owned(),
            ffmpeg_bin: "ffmpeg".into(),
            lib: Arc::clone(&lib),
        })
        .unwrap();
    }
    drop(tx);
    download_worker(
        rx,
        Arc::clone(&jobs),
        Arc::new(Mutex::new(HashSet::new())),
        Arc::new(|_| {}),
        Arc::new(Mutex::new(None)),
        dir.path().join("covers"),
        reqwest::Client::new(),
        Arc::clone(&policy),
    );
    let jobs = jobs.lock().unwrap();
    assert!(jobs.iter().all(|j| j.state == DownloadState::Failed));
    assert!(
        jobs.iter()
            .all(|j| j.error.as_deref() == Some("disabled in Settings"))
    );
    assert!(!marker.exists(), "yt-dlp must not be started");
    assert!(!dir.path().join("out").exists());
}

#[test]
fn artist_info_returns_the_cache_only_when_off_and_keeps_it_untouched() {
    let dir = tempfile::tempdir().unwrap();
    let lib = test_library(dir.path());
    let policy = Arc::new(NetPolicy::default());
    let svc = test_service(dir.path(), &policy);
    let image = dir.path().join("portrait.jpg");
    std::fs::write(&image, b"jpg").unwrap();
    let image = image.to_string_lossy().into_owned();
    lib.save_artist_meta("Nadia Okafor", Some(&image), Some("Cached bio."))
        .unwrap();
    let before = lib.artist_meta("Nadia Okafor").unwrap().unwrap();

    for off in [
        (|p: &NetPolicy| p.set_offline(true)) as fn(&NetPolicy),
        |p: &NetPolicy| p.set_feature(Feature::ArtistInfo, false),
    ] {
        let policy = Arc::new(NetPolicy::default());
        off(&policy);
        let svc = test_service(dir.path(), &policy);
        let info = net_block_on(svc.artist_info(&lib, "Nadia Okafor", false)).unwrap();
        assert_eq!(info.image.as_deref(), Some(image.as_str()));
        assert_eq!(info.bio.as_deref(), Some("Cached bio."));
        assert!(info.albums.is_empty());
        // Unknown artist: nothing, and nothing stored.
        let none = net_block_on(svc.artist_info(&lib, "Nobody", false)).unwrap();
        assert_eq!(none, ArtistOnlineInfo::default());
        assert!(lib.artist_meta("Nobody").unwrap().is_none());
        assert_eq!(lib.artist_meta("Nadia Okafor").unwrap().unwrap(), before);
    }

    // The low-level fetch also returns nothing without asking anyone.
    policy.set_feature(Feature::ArtistInfo, false);
    let fetched = net_block_on(svc.enrich_artist("Nadia Okafor", false, true, true, true));
    assert_eq!(fetched, ArtistOnlineInfo::default());
}

#[test]
fn yt_search_query_rejects_non_http_source_url() {
    let mut track = album_track("Aman Aman", "Duman", 200.0);
    track.source_url = Some("--exec=calc.exe".into());
    assert_eq!(yt_search_query(&track), "ytsearch1:Duman - Aman Aman");

    track.source_url = Some("file:///etc/passwd".into());
    assert_eq!(yt_search_query(&track), "ytsearch1:Duman - Aman Aman");

    track.source_url = Some("  https://www.youtube.com/watch?v=abc  ".into());
    assert_eq!(
        yt_search_query(&track),
        "https://www.youtube.com/watch?v=abc"
    );
}

#[test]
fn rank_and_clean_online_tracks_boosts_official_and_demotes_noise() {
    let mk = |id: &str, title: &str, artist: &str, dur: f64| OnlineTrack {
        id: id.into(),
        title: title.into(),
        artist: artist.into(),
        album: String::new(),
        album_artist: String::new(),
        track_no: None,
        disc_no: None,
        year: None,
        duration_seconds: Some(dur),
        source_url: None,
        cover: None,
        cover_url: None,
        genre: None,
    };

    let raw = vec![
        mk("1", "Aman Aman (slowed + reverb)", "Random Edit", 240.0),
        mk("2", "Aman Aman (Official Video)", "Duman - Topic", 215.0),
        mk("3", "Aman Aman", "Duman", 215.0), // duplicate of #2 after Topic strip + title clean
        mk(
            "4",
            "Aman Aman karaoke instrumental",
            "Karaoke Channel",
            215.0,
        ),
    ];
    let ranked = rank_and_clean_online_tracks("Duman Aman Aman", raw);
    assert_eq!(ranked.len(), 3);
    assert_eq!(ranked[0].id, "2");
    assert_eq!(ranked[0].artist, "Duman");
    assert_eq!(ranked[0].title, "Aman Aman");
    // Explicit "slowed" query keeps slowed track unpenalized.
    let explicit = rank_and_clean_online_tracks(
        "Aman Aman slowed",
        vec![mk("1", "Aman Aman (slowed + reverb)", "Edit", 240.0)],
    );
    assert_eq!(explicit.len(), 1);
}

#[cfg(not(target_os = "android"))]
#[test]
fn resolve_cover_bytes_rejects_paths_outside_covers_dir() {
    let tmp = tempfile::tempdir().unwrap();
    let covers_dir = tmp.path().join("covers");
    std::fs::create_dir_all(&covers_dir).unwrap();

    let outside = tmp.path().join("secret.txt");
    std::fs::write(&outside, b"top-secret").unwrap();

    let inside = covers_dir.join("cover.jpg");
    std::fs::write(&inside, b"jpeg-bytes").unwrap();

    let client = reqwest::Client::new();
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let mut cache = HashMap::new();

    let mut track = album_track("Aman Aman", "Duman", 200.0);
    track.cover = Some(outside.to_string_lossy().into_owned());
    assert_eq!(
        resolve_cover_bytes(&track, &covers_dir, &client, &rt, &mut cache),
        None
    );

    track.cover = Some(inside.to_string_lossy().into_owned());
    assert_eq!(
        resolve_cover_bytes(&track, &covers_dir, &client, &rt, &mut cache),
        Some(b"jpeg-bytes".to_vec())
    );
}

#[test]
fn is_valid_ytdlp_binary_path_accepts_ytdlp_and_rejects_others() {
    let tmp = tempfile::tempdir().unwrap();

    let ytdlp_unix = tmp.path().join("yt-dlp");
    std::fs::write(&ytdlp_unix, b"").unwrap();
    assert!(is_valid_ytdlp_binary_path(&ytdlp_unix));

    let ytdlp_win = tmp.path().join("yt-dlp.exe");
    std::fs::write(&ytdlp_win, b"").unwrap();
    assert!(is_valid_ytdlp_binary_path(&ytdlp_win));

    let other_exe = tmp.path().join("calc.exe");
    std::fs::write(&other_exe, b"").unwrap();
    assert!(!is_valid_ytdlp_binary_path(&other_exe));

    let dir = tmp.path().join("yt-dlp-dir");
    std::fs::create_dir_all(&dir).unwrap();
    assert!(!is_valid_ytdlp_binary_path(&dir));
}

#[test]
fn ensure_cached_cover_rejects_oversized_content_length() {
    use std::io::{Read, Write};
    use std::net::TcpListener;

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    let server = std::thread::spawn(move || {
        if let Ok((mut stream, _)) = listener.accept() {
            let mut buf = [0u8; 512];
            let _ = stream.read(&mut buf);
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                MAX_COVER_DOWNLOAD_BYTES + 1
            );
            let _ = stream.write_all(resp.as_bytes());
        }
    });

    let tmp = tempfile::tempdir().unwrap();
    let covers_dir = tmp.path().join("covers");
    let client = crate::net::client_builder().build().unwrap();
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let url = format!("http://{addr}/cover.jpg");
    let cached = rt.block_on(ensure_cached_cover(&client, &covers_dir, &url));
    assert_eq!(cached, None);
    let _ = server.join();
}

#[test]
fn parses_innertube_search_candidates_and_skips_live_and_duplicates() {
    let json = r#"{
        "contents": {
            "twoColumnSearchResultsRenderer": {
                "primaryContents": {
                    "sectionListRenderer": {
                        "contents": [
                            {
                                "itemSectionRenderer": {
                                    "contents": [
                                        {
                                            "videoRenderer": {
                                                "videoId": "dQw4w9WgXcQ",
                                                "title": { "runs": [{ "text": "Artist - " }, { "text": "First Song" }] },
                                                "ownerText": { "runs": [{ "text": "Artist - Topic" }] },
                                                "lengthText": { "simpleText": "4:28" },
                                                "thumbnail": {
                                                    "thumbnails": [
                                                        { "url": "https://img/small.jpg" },
                                                        { "url": "https://img/large.jpg" }
                                                    ]
                                                }
                                            }
                                        },
                                        {
                                            "videoRenderer": {
                                                "videoId": "dQw4w9WgXcQ",
                                                "title": { "simpleText": "Duplicate" },
                                                "shortBylineText": { "runs": [{ "text": "Other" }] },
                                                "lengthText": { "simpleText": "3:00" }
                                            }
                                        },
                                        {
                                            "videoRenderer": {
                                                "videoId": "live1234567",
                                                "title": { "simpleText": "24/7 Live Radio" },
                                                "ownerText": { "runs": [{ "text": "Radio" }] }
                                            }
                                        },
                                        {
                                            "videoRenderer": {
                                                "videoId": "abc_DEF-123",
                                                "title": { "simpleText": "Long Mix" },
                                                "longBylineText": { "runs": [{ "text": "DJ Mix" }] },
                                                "lengthText": { "simpleText": "1:02:03" },
                                                "thumbnail": { "thumbnails": [{ "url": "https://img/mix.jpg" }] }
                                            }
                                        }
                                    ]
                                }
                            }
                        ]
                    }
                }
            }
        }
    }"#;

    let hits = parse_innertube_search_candidates(json, 10);
    assert_eq!(hits.len(), 2);

    assert_eq!(hits[0].0.url, "https://www.youtube.com/watch?v=dQw4w9WgXcQ");
    assert_eq!(hits[0].0.title, "Artist - First Song");
    assert_eq!(hits[0].0.channel, "Artist - Topic");
    assert_eq!(hits[0].0.duration_seconds, Some(268.0));
    assert_eq!(hits[0].1.as_deref(), Some("https://img/large.jpg"));

    assert_eq!(hits[1].0.url, "https://www.youtube.com/watch?v=abc_DEF-123");
    assert_eq!(hits[1].0.title, "Long Mix");
    assert_eq!(hits[1].0.channel, "DJ Mix");
    assert_eq!(hits[1].0.duration_seconds, Some(3723.0));
    assert_eq!(hits[1].1.as_deref(), Some("https://img/mix.jpg"));

    let capped = parse_innertube_search_candidates(json, 1);
    assert_eq!(capped.len(), 1);
}

#[test]
fn extracts_youtube_video_id_from_urls_and_bare_ids() {
    assert_eq!(
        extract_youtube_video_id("dQw4w9WgXcQ").as_deref(),
        Some("dQw4w9WgXcQ")
    );
    assert_eq!(
        extract_youtube_video_id("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42").as_deref(),
        Some("dQw4w9WgXcQ")
    );
    assert_eq!(
        extract_youtube_video_id("https://music.youtube.com/watch?feature=share&v=abc_DEF-123")
            .as_deref(),
        Some("abc_DEF-123")
    );
    assert_eq!(
        extract_youtube_video_id("https://youtu.be/dQw4w9WgXcQ?si=xyz").as_deref(),
        Some("dQw4w9WgXcQ")
    );
    assert_eq!(
        extract_youtube_video_id("https://www.youtube.com/shorts/abc_DEF-123").as_deref(),
        Some("abc_DEF-123")
    );
    assert_eq!(
        extract_youtube_video_id("https://example.com/watch?v=dQw4w9WgXcQ"),
        None
    );
    assert_eq!(extract_youtube_video_id("too-short"), None);
}

#[test]
fn parses_innertube_player_m4a_prefers_itag_140_and_reports_errors() {
    let ok_json = r#"{
        "playabilityStatus": { "status": "OK" },
        "streamingData": {
            "adaptiveFormats": [
                {
                    "itag": 251,
                    "mimeType": "audio/webm; codecs=\"opus\"",
                    "url": "https://rr1.googlevideo.com/videoplayback?itag=251",
                    "contentLength": "3000000",
                    "approxDurationMs": "200000"
                },
                {
                    "itag": 140,
                    "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                    "url": "https://rr1.googlevideo.com/videoplayback?itag=140",
                    "contentLength": "4194304",
                    "approxDurationMs": "255500"
                }
            ]
        }
    }"#;
    let (url, len, dur) = parse_innertube_player_m4a(ok_json).unwrap();
    assert_eq!(url, "https://rr1.googlevideo.com/videoplayback?itag=140");
    assert_eq!(len, Some(4_194_304));
    assert_eq!(dur, Some(255.5));

    let fallback_json = r#"{
        "streamingData": {
            "adaptiveFormats": [
                {
                    "itag": 251,
                    "mimeType": "audio/webm; codecs=\"opus\"",
                    "url": "https://rr2.googlevideo.com/videoplayback?itag=251",
                    "contentLength": 123456,
                    "approxDurationMs": 90000
                }
            ]
        }
    }"#;
    let (url2, len2, dur2) = parse_innertube_player_m4a(fallback_json).unwrap();
    assert_eq!(url2, "https://rr2.googlevideo.com/videoplayback?itag=251");
    assert_eq!(len2, Some(123_456));
    assert_eq!(dur2, Some(90.0));

    let err_json = r#"{
        "playabilityStatus": {
            "status": "LOGIN_REQUIRED",
            "reason": "Sign in to confirm your age"
        }
    }"#;
    let err = parse_innertube_player_m4a(err_json).unwrap_err();
    assert_eq!(err.to_string(), "Sign in to confirm your age");
}

#[cfg(not(target_os = "android"))]
#[test]
fn resolve_stream_args_includes_ipv4_and_shared_stream_user_agent() {
    let args = resolve_stream_args("https://www.youtube.com/watch?v=dQw4w9WgXcQ");
    assert_eq!(
        args,
        [
            "-4",
            "--no-playlist",
            "--user-agent",
            STREAM_USER_AGENT,
            "-f",
            "bestaudio/best",
            "-g",
            "--",
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        ]
    );
}

#[test]
fn parses_deezer_albums_playlists_and_details() {
    let albums_json = r#"{
        "data": [
            {
                "id": 302127,
                "title": "Discovery",
                "link": "https://www.deezer.com/album/302127",
                "cover_big": "https://cdn.deezer.com/discovery.jpg",
                "nb_tracks": 14,
                "artist": { "name": "Daft Punk" }
            }
        ]
    }"#;
    let albums = parse_deezer_albums(albums_json).unwrap();
    assert_eq!(albums.len(), 1);
    assert_eq!(albums[0].id, "deezer-album:302127");
    assert_eq!(albums[0].title, "Discovery");
    assert_eq!(albums[0].artist, "Daft Punk");
    assert_eq!(albums[0].track_count, 14);

    let playlists_json = r#"{
        "data": [
            {
                "id": 908622995,
                "title": "Turkish Rock Classics",
                "link": "https://www.deezer.com/playlist/908622995",
                "picture_big": "https://cdn.deezer.com/pl.jpg",
                "nb_tracks": 40,
                "user": { "name": "Deezer Rock Editor" }
            },
            {
                "id": 111,
                "title": "Empty Playlist",
                "nb_tracks": 0
            }
        ]
    }"#;
    let playlists = parse_deezer_playlists(playlists_json).unwrap();
    assert_eq!(playlists.len(), 1);
    assert_eq!(playlists[0].id, "deezer-playlist:908622995");
    assert_eq!(playlists[0].artist, "Deezer Rock Editor");
    assert_eq!(playlists[0].track_count, 40);

    let pl_detail_json = r#"{
        "title": "Turkish Rock Classics",
        "nb_tracks": 2,
        "creator": { "name": "Deezer Rock Editor" },
        "picture_big": "https://cdn.deezer.com/pl.jpg",
        "tracks": {
            "data": [
                {
                    "id": 1001,
                    "title": "Cambaz",
                    "duration": 230,
                    "artist": { "name": "Mor ve Ötesi" },
                    "album": { "title": "Dünya Yalan Söylüyor", "cover_big": "https://cdn.deezer.com/d.jpg" }
                }
            ]
        }
    }"#;
    let detail = parse_deezer_playlist_detail(pl_detail_json, &playlists[0]).unwrap();
    assert_eq!(detail.tracks.len(), 1);
    assert_eq!(detail.tracks[0].title, "Cambaz");
    assert_eq!(detail.tracks[0].artist, "Mor ve Ötesi");
    assert_eq!(detail.tracks[0].album, "Dünya Yalan Söylüyor");
    assert_eq!(detail.tracks[0].duration_seconds, Some(230.0));
}

#[test]
fn extracts_deezer_url_targets() {
    assert_eq!(
        extract_deezer_url_target("https://www.deezer.com/tr/playlist/908622995?utm=1"),
        Some(("playlist", "908622995".into()))
    );
    assert_eq!(
        extract_deezer_url_target("https://www.deezer.com/album/302127"),
        Some(("album", "302127".into()))
    );
    assert_eq!(
        extract_deezer_url_target("https://open.spotify.com/playlist/123"),
        None
    );
}

#[test]
fn ranks_and_deduplicates_online_albums_demoting_singles_and_noise() {
    let mk = |id: &str, title: &str, artist: &str, tracks: u32, year: Option<i32>| OnlineAlbum {
        id: id.into(),
        title: title.into(),
        artist: artist.into(),
        year,
        track_count: tracks,
        cover: None,
        cover_url: Some("https://img/c.jpg".into()),
        source_url: None,
    };

    let itunes = vec![
        mk("itunes:1", "Discovery - Single", "Daft Punk", 1, Some(2001)),
        mk(
            "itunes:2",
            "Discovery (Karaoke Tribute)",
            "Various Artists",
            12,
            Some(2015),
        ),
        mk(
            "itunes:3",
            "Discovery (Deluxe Edition)",
            "Daft Punk",
            14,
            Some(2001),
        ),
    ];
    let deezer = vec![mk(
        "deezer-album:302127",
        "Discovery",
        "Daft Punk",
        14,
        None,
    )];

    let ranked = rank_and_clean_online_albums("Daft Punk Discovery", itunes, deezer);
    // Exact studio album comes first and deduplicates with Deluxe Edition while keeping year.
    assert_eq!(ranked[0].title, "Discovery");
    assert_eq!(ranked[0].year, Some(2001));
    assert_eq!(ranked.len(), 2);
    assert_eq!(ranked[1].title, "Discovery (Karaoke Tribute)");
}

#[test]
fn extracts_and_parses_spotify_embed_playlist() {
    assert_eq!(
        extract_spotify_playlist_id(
            "https://open.spotify.com/intl-tr/playlist/37i9dQZF1DXcBWIGoYBM5M?si=xyz"
        )
        .as_deref(),
        Some("37i9dQZF1DXcBWIGoYBM5M")
    );
    assert_eq!(
        extract_spotify_playlist_id("https://open.spotify.com/track/1234567890"),
        None
    );

    let html = r#"<html><head><script id="__NEXT_DATA__" type="application/json">{
        "props": {
            "pageProps": {
                "state": {
                    "data": {
                        "entity": {
                            "name": "Night Drive",
                            "subtitle": "Melih",
                            "coverArt": { "sources": [{ "url": "https://i.scdn.co/cover.jpg" }] },
                            "trackList": [
                                { "uid": "t1", "title": "Nightcall", "subtitle": "Kavinsky", "duration": 258000 },
                                { "uid": "t2", "title": "Resonance", "subtitle": "HOME", "duration": 212000 }
                            ]
                        }
                    }
                }
            }
        }
    }</script></head></html>"#;
    let detail = parse_spotify_embed_playlist(
        html,
        "37i9dQZF1DXcBWIGoYBM5M",
        "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M",
    )
    .unwrap();
    assert_eq!(detail.album.id, "spotify-playlist:37i9dQZF1DXcBWIGoYBM5M");
    assert_eq!(detail.album.title, "Night Drive");
    assert_eq!(detail.album.artist, "Melih");
    assert_eq!(detail.tracks.len(), 2);
    assert_eq!(detail.tracks[0].title, "Nightcall");
    assert_eq!(detail.tracks[0].artist, "Kavinsky");
    assert_eq!(detail.tracks[0].duration_seconds, Some(258.0));
}

#[test]
fn extracts_and_parses_youtube_innertube_playlist() {
    assert_eq!(
        extract_youtube_playlist_id(
            "https://music.youtube.com/playlist?list=PL1234567890_abc-XYZ&si=1"
        )
        .as_deref(),
        Some("PL1234567890_abc-XYZ")
    );
    assert_eq!(
        extract_youtube_playlist_id("https://example.com/playlist?list=PL1234567890"),
        None
    );

    let json = r#"{
        "metadata": { "playlistMetadataRenderer": { "title": "Turkish Indie" } },
        "contents": {
            "items": [
                {
                    "playlistVideoRenderer": {
                        "videoId": "abc12345678",
                        "title": { "runs": [{ "text": "Kış Güneşi" }] },
                        "shortBylineText": { "runs": [{ "text": "Tarkan - Topic" }] },
                        "lengthSeconds": "255",
                        "thumbnail": { "thumbnails": [{ "url": "https://i.ytimg.com/1.jpg" }] }
                    }
                }
            ]
        }
    }"#;
    let detail = parse_innertube_playlist(
        json,
        "https://music.youtube.com/playlist?list=PL1234567890_abc-XYZ",
    )
    .unwrap();
    assert_eq!(detail.album.title, "Turkish Indie");
    assert_eq!(detail.tracks.len(), 1);
    assert_eq!(detail.tracks[0].title, "Kış Güneşi");
    assert_eq!(detail.tracks[0].artist, "Tarkan");
    assert_eq!(detail.tracks[0].duration_seconds, Some(255.0));
}

#[test]
fn album_folder_segments_match_the_download_layout() {
    assert_eq!(
        album_folder_segments("Pink Floyd", "", "The Wall", Some(1979)),
        ["Pink Floyd", "The Wall (1979)"]
    );
    assert_eq!(
        album_folder_segments("Daft Punk", "", "Discovery", None),
        ["Daft Punk", "Discovery"]
    );
    // Album artist wins over track artist when present.
    assert_eq!(
        album_folder_segments("Sanatçı", "Albüm Sanatçısı", "Albüm", Some(2020)),
        ["Albüm Sanatçısı", "Albüm (2020)"]
    );
    // No album: just the artist folder (Singles when the artist is empty).
    assert_eq!(album_folder_segments("Solo", "", "", None), ["Solo"]);
    assert_eq!(album_folder_segments("", "", "", None), ["Singles"]);
    assert_eq!(
        album_folder_segments("", "", "Albüm", None),
        ["Unknown", "Albüm"]
    );
    // Unsafe characters are replaced by the shared segment sanitizer.
    assert_eq!(
        album_folder_segments("AC/DC", "", "Back: In Black", Some(1980)),
        ["AC_DC", "Back_ In Black (1980)"]
    );
}

#[test]
fn prune_cache_dir_drops_old_and_oversized_files() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    let old = dir.join("old.jpg");
    let fresh = dir.join("fresh.jpg");
    std::fs::write(&old, vec![1u8; 100]).unwrap();
    std::fs::write(&fresh, vec![2u8; 1000]).unwrap();
    let f = std::fs::File::options().write(true).open(&old).unwrap();
    f.set_modified(std::time::SystemTime::now() - std::time::Duration::from_secs(100 * 24 * 3600))
        .unwrap();
    drop(f);
    // The old file goes by age, the fresh one by the byte cap.
    assert_eq!(
        prune_cache_dir(dir, 500, std::time::Duration::from_secs(90 * 24 * 3600)),
        2
    );
    assert!(!old.exists() && !fresh.exists());
    // Within both limits nothing is removed.
    let ok = dir.join("ok.jpg");
    std::fs::write(&ok, vec![3u8; 50]).unwrap();
    assert_eq!(
        prune_cache_dir(dir, 500, std::time::Duration::from_secs(90 * 24 * 3600)),
        0
    );
    assert!(ok.exists());
}
