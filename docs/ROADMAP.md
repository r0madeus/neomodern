# NeoModern – status and roadmap

Last updated: 2026-12-03. The owner's decision notes live in the 2ncibeyn
vault (`projects/muzik-calar/`); this file is the in-repo summary for
contributors and agents.

## Done

### v0 scope (decisions document, section 6)
- [x] Folder selection and scanning: tags and covers (SQLite, incremental, cover cache)
- [x] Song list with virtual scrolling
- [x] Album grid with covers and album detail
- [x] Play / pause / seek / next / previous
- [x] Queue (single queue owned by Rust; mpv holds only current + next)
- [x] Gapless playback and ReplayGain
- [x] Synced lyrics panel: local `.lrc` first, then LRCLIB
- [x] Media keys, Windows SMTC, Linux MPRIS

### Beyond v0
- Shuffle and repeat (off / all / one)
- Library search (songs and albums)
- Session persistence: volume, shuffle/repeat, ReplayGain, queue, current track and position
- Settings view: ReplayGain mode, file extension badge, keep playing in the tray, version
- Playlists (schema v2): create, rename, delete, add tracks/albums, reorder, play, save queue as playlist
- Tag editing: single and multiple tracks, only changed fields are written, the loaded file is refused
- System tray: Show, Play/Pause, Next, Previous, Quit; close-to-tray
- Attach a local `.lrc` file manually
- Windows release workflow (`v*` tags) building the NSIS installer
- Turkish UI (`t()` dictionary; follows the system or Settings)
- Single instance: a second launch shows the existing window

### v0.5 (desktop unless noted)
- **Online search and download** (`src-tauri/src/online`): one Search
  view for the library and online results. Albums come from the iTunes
  Search API, tracks and streams from `yt-dlp` (YouTube). Album tracks
  are matched to a recording by ranking the top five hits (length,
  official "Artist - Topic" uploads, no live/cover/remix variants).
  Playing a track queues the rest of its list; stream URLs are resolved
  just in time and never saved with the session. Downloads are tagged,
  get the album cover, land in the library and can be cancelled; every
  `yt-dlp` run has a time limit. Needs `yt-dlp` (one-click setup, PATH
  or a path set in Settings); `ffmpeg` is optional (converts to m4a).
- **Favourites** (schema v4): star tracks, a Favourites list.
- **Playlist covers** (schema v5): automatic 2×2 collage, gradient+icon
  presets or a custom image.
- **Listening history and stats** (schema v6): one row per finished,
  skipped or interrupted listen (≥ 3 s); a stats view with periods, top
  tracks/artists/albums/genres and listening rhythm.
- **Artists** (schema v7): compound tags are split into artists
  (`feat.`/`ft.`, `,` and `;`; `&`/`+`, "Tyler, The Creator" and
  "Earth, Wind & Fire" stay whole; rules shared by Rust and the UI via
  `fixtures/artist-split-cases.json`), an artist directory and profiles
  with portrait (Deezer), bio (Wikipedia) and missing albums (iTunes),
  cached locally.
- **Albums** (schema v8): an album is one (folder, album, album artist)
  group; its year is the most common track year (latest on a tie).
  Same-titled albums in different folders with different years stay
  separate; disc folders of one album merge.
- Sidebar pins for albums and playlists; queue toggle in the player bar.

### Metadata matching (decision K10)
- "Find info" on an album (desktop album view, phone album page) and on a
  single track (tag editor): searches MusicBrainz, ranks releases by track
  count, durations (±3 s), titles and album/artist (0–100; ≥ 85
  recommended, < 50 hidden), shows old → new per field and writes only
  after "Apply". A single track gets the recording's first official studio
  album, else single.
- Writes through the tag editor path (temp file + replace, playing file
  refused) and adds MusicBrainz release / release-group / recording /
  track ids. Old values go to `tag_history` (schema v9); "Undo" restores
  them. Albums without a cover get the Cover Art Archive front cover.
- MusicBrainz: ≤ 1 request per 1.1 s, one retry on HTTP 503, descriptive
  User-Agent. AcoustID fingerprinting for untagged files followed in v0.20.0.
- Phone UI parity: favourites, artists, stats; swipe-back sheets;
  `prefers-reduced-motion` aware animations.

### Android (same app, decision K7)
- Audio through Media3/ExoPlayer behind `AudioEngine`, in a local Tauri
  plugin (`src-tauri/plugins/android-audio`). ExoPlayer holds only
  current + next, like mpv; the queue stays in Rust.
- Background playback via a `MediaSessionService` with a media
  notification; its next/previous go to the Rust queue.
- Engine commands go through a worker thread: mobile plugin calls run on
  the Android main thread and block.
- Desktop-only parts are gated (libmpv, souvlaki, tray menu); lyrics use
  rustls (ring + webpki roots) on Android.
- Library: asks for `READ_MEDIA_AUDIO` and adds the shared `Music` folder.
- CI builds an aarch64 debug APK (artifact `neomodern-android-debug-apk`).

### Look and feel (phone and desktop)
- Phone UI (`src/lib/mobile`, below 640 px): Home / Search / Library tabs
  over a floating frosted gradient bar (with an Albums tile inside Library),
  a mini player, a full-screen player tinted with the cover's colour, the
  line being sung under the cover, a lyrics card and full-screen lyrics
  (follow playback, tap a line to seek), album and playlist pages, cover
  thumbnails, Android back button closes screens, always dark, edge-to-edge
  insets.
- Desktop: light / dark / system-default appearance theme (`theme.svelte.ts`),
  collapsible sidebar with `Ctrl+K` quick-search hint, a now-playing view
  (large cover + synced lyrics) opened from the player bar (with cover-tinted
  ambient sheen), the lyrics panel in the same tinted style, covers in
  song/playlist rows and in the player bar, sidebar icons, album headers
  on the cover's colour.
- Categorised grouped Settings (`All` / `General` / `Playback` / `Library` /
  `Internet` / `About`) with shared `ToggleSwitch` and segmented pill
  controls.

### Home & playback controls (decisions K12, K13)
- **Home & local dynamic mixes (decision K13)**: Home view on both desktop
  and phone powered by local SQLite listening history (`library_home`,
  `library_home_mix`, `library_play_mix`, `library_save_mix_playlist`): up to
  four dynamic mixes (`Weekly Favorites`, `On Repeat`, `Rediscover`, top
  artist/genre mix) plus `Recently played` and `Quick access`, with cold-start
  handling and one-click saving of any mix as a playlist.
- **Playback settings (decision K12)**: persisted `Gapless playback` toggle
  (`weak` / `no` in mpv on desktop; clears engine next-track preloading and
  advances via `Idle` on both platforms when turned off) and Windows-only
  `WASAPI exclusive mode` toggle (`audio-exclusive` with `ao-reload` while
  actively playing).
- The cover's dominant colour is computed in Rust (`library::cover_color`).

### Colours (decision K14)
- The experience stays close to Spotify on purpose. Only the identity layer
  changes: soft blue `accent` (#7CAAFF) instead of teal, and a neutral
  grey with a slight cool tint (`zinc` overridden in `src/app.css`).

### Library navigation and desktop controls (v0.8)
- Sortable columns: Songs sorts in the backend (`SortSpec`, ascending or
  descending, including duration); playlists sort the loaded list.
- Track menu (right-click or the row's "more" button): play, play next
  (`Queue::insert_next`, also under shuffle), add to queue, favourite, add to
  playlist, go to artist or album, edit tags, show in folder.
- Artist and album names are links in every list, the player bar and the
  now-playing screens.
- Settings > Internet: scan all artists for photos and biographies, with
  progress and cancel; respects offline mode and the artist-info switch.
- Sidebar: collapsible, with download progress above Settings; desktop theme
  switch (system / dark / light).
- Desktop keyboard: Space (play/pause), Left/Right (seek 5 s), Ctrl+Left/Right
  (previous/next), Ctrl+Up/Down (volume), M (mute), S (shuffle), R (repeat), Ctrl+K (search). Media keys stay with the
  OS integration in Rust.

### Sharing readiness (2026-11-14)
- **First-run welcome**: on desktop it suggests the OS Music folder with
  a song count, then offers the online tool setup; on Android it asks for
  music access and opens the folder picker. Shown once.
- **One-click yt-dlp / ffmpeg** (`src-tauri/src/online/tools.rs`):
  official builds for Windows and Linux (x86-64, ARM64), checked against
  the published SHA-256 lists, kept in the local app data `tools`
  folder. Lookup: path from Settings, then the downloaded copy, then PATH.
- **Problem report** (Settings → About): version, system, settings and
  the last 400 log lines with the home folder hidden; copy, save, or
  open a GitHub issue.
- **In-app update on Android** (arm64): the update banner's Update
  downloads the release APK, checks it against `SHA256SUMS-android.txt`
  and opens the system installer (one-time "install unknown apps"
  permission). Desktop still opens the release page; the Windows updater
  needs an updater signing key first.
- **Content Security Policy** instead of `csp: null`.
- Genre pages load tracks in pages; Linux MPRIS updates without delay
  (souvlaki's zbus backend).

### v0.9 distribution
- **Linux AppImage** next to the Windows installer and the APK.
- **In-app updates everywhere**: Windows and the AppImage through the
  Tauri updater (signed `latest.json`, key in `TAURI_SIGNING_PRIVATE_KEY`),
  Android through the system installer.

### Listening features (K16, 2026-11-14; desktop and Android)
- **Sleep timer**: 15 min to 2 h or "end of this song" from the moon
  button; the volume fades over the last 10 s, then playback pauses.
- **Equalizer**: ten octave bands and a preamp (±12 dB) with presets, in
  Settings > Playback. mpv uses peaking filters; Android maps the curve
  onto the system equalizer's bands.
- **Crossfade**: 0–12 s. The old track's tail plays on a second player
  (mpv instance / ExoPlayer) while the next one fades in. Not with
  WASAPI exclusive, streams or repeat-one.
- **Multi-select**: Ctrl/Cmd-click and Shift-click (Ctrl+A, Esc) in the
  song, favourite, album, genre and artist lists; long press on phones.
  Bulk play, play next, add to queue, favourite and add to playlist.

### v0.9.1 (2026-11-15, Spotify-style polish)
- **Phones**: song swipes follow the finger (previous / current / next);
  repeated taps no longer stack screens; pushed pages cover the screen
  below; Library tab without the bottom list (import under "+", music
  folders in Settings); pin on album and playlist pages; lyrics card is a
  preview that follows the song (tap for full screen).
- **Desktop**: Spotify-like sidebar (bigger rows, playing list marked, "+"
  menu), album and playlist headers (big title, details line, round play,
  pin, "…" for the rest), simpler playlist rows, "Next in queue" card in the
  now-playing panel, sleep timer in the song menu (bar icon only while it
  runs), no duplicate recent tracks on Home.
- **Everywhere**: plays column in albums and playlists; save button (+ /
  check) with an "Add to playlist" menu; sleep menu no longer hidden.
- **Data**: downloaded album covers, artist pictures and lyrics are kept
  in the data folder (docs/DATA-LAYOUT.md), not lost with the cache.

### PC ↔ phone sync and remote control (K21, experimental)

- Same Wi-Fi only, off by default (desktop Settings › Phone). Pair once
  with a 6-digit code (SPAKE2), then Noise-encrypted sessions per device.
- Syncs favourites, playlists (order, date added) and listening history;
  songs are matched by artist/album/title, missing songs are kept until
  they appear. Per-field last-writer-wins on hybrid logical clocks,
  validation, one transaction per page, backups, mass-delete question.
- The phone controls the PC: play/pause, seek, volume, shuffle/repeat,
  "Up next". Design and limits: `docs/SYNC.md`.
- Tried on real devices by the owner (2026-11-20): works.
- Pairing by QR code (K23): the PC shows the code as a QR code with its
  LAN addresses; the phone scans it (Android, camera asked when scanning).
  Typing the address and code still works.
- "Next up" follows the shuffle order (desktop, phone, remote).

### Profiles (K24, K25; v0.9.6)
- Several people on one device, each with their own favourites, playlists,
  history and stats, home feed, pins and queue (`docs/PROFILES.md`).
  Switch from the sidebar (desktop) or the Home header (phone); optional
  4–8 digit PIN with a "Who is listening?" lock screen.
- Sync is per profile: each pairing binds one profile on each side; each
  phone profile can have its own pairing. The phone finds the computer on
  the Wi-Fi by itself (LAN discovery), or pairs by QR code.
- Large libraries: stats, home feed, artist directory and deep song pages
  are fast again (`docs/PERFORMANCE.md`).
- The Windows libmpv build is pinned and its SHA-256 checked.

### Desktop stability (K22: keep the system webview)
- No high-rate events while the page is hidden (WebView2 freezes it);
  a UI watchdog logs stalls; on Windows a failed or hung page renderer is
  reloaded; on Linux the DMA-BUF renderer is off with the NVIDIA driver.
- Library commands run off the main thread.
- HTTP responses are size-capped; at most 2 sync connections per address.

### Flutter + `neomodern-core` migration & K30 Editorial Catalog (v0.12.0–v0.14.0)
- Migrated UI from Tauri/Svelte to **Flutter** bridged via `flutter_rust_bridge` to `crates/neomodern-core` (K28); removed legacy `src-tauri/` and `src/`.
- **K30 Editorial Catalog visual language**: warm ink/paper palette, bundled SIL OFL `Lora` / `Plus Jakarta Sans` / `JetBrains Mono`, Lucide `AppIcons`, unified `AppTheme`.
- **K29 neutral `SourceProvider` boundary**: `HttpJson`, `Subsonic` (salted MD5 token auth), and desktop `Cli` (AppImage `LD_LIBRARY_PATH` sanitization & Windows `CREATE_NO_WINDOW`); legacy `online` isolated behind opt-in `legacy-online` Cargo feature.
- **Verified `NMD1` binary delta updates** + `SHA256SUMS.txt` verification across Windows NSIS, Linux AppImage, and Android arm64 APK.
- **Modern Android & battery/UX**: Media3 notification click → Now Playing, 5 selectable K30 launcher icons, 16 KB page alignment, R8, `allowBackup=false`, background `positionTick` throttling, lazy `SliverList`, `RepaintBoundary`, infinite `Autoplay` after external streams/albums.

### v0.15.0–v0.18.0 (stability, library tools, messy-archive UX, Trash & Wi-Fi transfer)
- **v0.15.0**: Android app-switch audio glitch fix (`DefaultLoadControl`), HiDPI covers, mobile queue covers & drag-reorder, mobile playlist edit/cover editor, overwrite-guarded custom album/artist covers, audio format badges, startup incremental scan, title `feat.` parsing, Android SAF backup import/export, floating error toasts.
- **v0.16.0**: Local time-of-day **Daylist** (`MIX_DAYLIST`), **Audio Quality Scoring & Duplicates Manager** (schema v18, reversible hide + explicit delete confirmation), **CSV / M3U Playlist Importer** (Spotify/Exportify, YouTube Music/Takeout, M3U/M3U8).
- **v0.17.0**: **Offline LRU Stream Cache** (256 MB–5 GB, offline-first playback, save-to-library), native desktop **Close-to-Tray** (Windows Win32 `Shell_NotifyIconW`, Linux GTK), **LAN Listen Together (Jam v2)** (NTP clock sync + soft PLL drift control + encrypted audio chunk fallback).
- **v0.17.1 (parity & delta update pack)**: **Party Queue / Listen Together Guest UI** (join via QR or IP:port + 6-digit code, view host now playing & queue, search host library & add tracks), **LAN Remote Control sheet**, **automatic LAN computer discovery**, **Sync mass-delete guard confirmation**, **Diagnostics / Problem Report** dialog (`Settings → System`), full **desktop keyboard shortcuts** (`Ctrl+Left/Right`, `Ctrl+Up/Down`, `M`, `S`, `R`, `Ctrl+O`), **direct audio file opening** (`Ctrl+O` on desktop / `Open files` in mobile queue), and **cross-platform NMD1 delta update fixes** (Android `applicationInfo.sourceDir` + `/proc/self/maps` fix, Windows per-file LZMA NSIS + Downloads base fallback, 3-release delta generation window, stale update pruning, and delta savings notice).
- **v0.18.0 (messy-archive UX, Trash & Wi-Fi transfer)**: **Folder Browser** (`FoldersView` on desktop sidebar & mobile Library chip), **untagged filename `Artist - Title` fallback** (`scan.rs`), **recoverable cross-platform Trash** (schema v19, instant Undo, Restore / Delete Permanently / Empty Trash, configurable **Auto-empty** default 30 days, plus **Hidden tracks / Unhide** tab), **one-way Wi-Fi PC → Phone track transfer** over the existing Noise-encrypted LAN sync link (`WifiTransferSheet`), **Android Media3 5-button notification controls** (Shuffle & Favorite), Android SAF audio file staging, audio quality scoring refinements (ALAC channel guard, equalized 16/44.1 & 16/48 lossless, remaster separation), and rewritten `README.md`.
- **v0.19.x (downloads, offline cache, polish)**: cross-platform Downloads tracker, Play next / Add to queue for online and external tracks, swipe gestures in the mobile queue, hardened Android streaming and offline cache, per-track lyrics timing offset, folder-hierarchy tag inference and batch missing-tag enricher, auto-cleaned downloads with tag/cover/lyrics completion, profile photos and first-run intro, keyboard shortcuts dialog, complete Turkish localization, Android Jam host with guest uploads.
- **v0.20.x (fingerprinting & import)**: genre browse cards and search history, pure-Rust **Chromaprint / AcoustID** fingerprinting (v0.20.0), Spotify / YouTube Music import into Favorites and playlists with tap-to-play/download cloud rows (v0.20.1), Android AcoustID TLS fix (v0.20.2).
- **v0.21.0 (Online Search 2.0)**: online artists, noise ranking, autocomplete, TTL cache, filters and "In Library" badge; artist online albums persisted in SQLite (schema v21).
- **v0.22.0 (Monochrome + REC visual language, search & playlist import)**: full desktop + mobile migration to **Sharp High-Contrast Tool (Monochrome + REC)** visual language (`#09090B` / `#FAFAFA` / `#E5484D`, `2–4px` radii, zero decorative shadows), local + Deezer playlist search, Turkish/diacritic SQLite folding (`neofold`) and merged iTunes + Deezer album ranking, Exportify / Google Takeout `.zip` bulk playlist import, direct Spotify / YouTube / Deezer playlist URL import, and idle sync round `plan()` skip.
- **v0.22.1 (PCM lossless verification, HiDPI & auto covers, decluttered desktop sidebar)**: pure-Rust **PCM audio quality verification & Mini-Spek** (schema v22, Symphonia + 4096-pt FFT spectral cutoff/transcode detection, 24→16-bit LSB padding check, DR/clipping), 100% local autocomplete (dropped Google Suggest), removed NetEase lyrics fallback, desktop + mobile HiDPI artwork fixes (`1000–1200px` sources, DPR-aware `cacheWidth`, `FilterQuality.medium`), automatic missing album cover backfill (`metadata.apply` fix + iTunes/Deezer fallback + background scan hook), and decluttered 4-item desktop sidebar with top Library sub-tab bar and single-row footer.

## Next

1. **Real-device verification**: delta updates (`NMD1`), Android audio/notification/icon selector, PC ↔ Phone Sync + Remote Control + Listen Together, and desktop Close-to-Tray.
2. **WinGet**: new-package PR (microsoft/winget-pkgs#487424, now at 0.21.0) awaits moderator review. After it merges, the `winget` job in `release.yml` opens an update PR for every stable release (needs the `WINGET_TOKEN` secret).
3. **Large-library leftovers** (`docs/PERFORMANCE.md`): 90-day / all-time stats optimization.
4. **Later, not decided**: K29 `SourceProvider` optional auth headers & `/playlists` endpoints for external bridges (e.g. `ytmusicapi`).

## Known limitations
- Metadata matching has only been tested against recorded MusicBrainz responses, not the live service.
- Artist splitting is heuristic: a lone "A & B" stays one name (it may be a duo or a band); in a comma list the last `&` splits, except for a short list of known comma bands and tails such as "& Sons" or "& The …".
- Android: "Open files" plays files that expose a local filesystem path; cloud-only document URIs without a local path are skipped with a notice.

