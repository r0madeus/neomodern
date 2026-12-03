# NeoModern

A free, open-source, cross-platform music player combining **foobar2000-level audio fidelity** with a calm, modern **Editorial Catalog** interface. Built for people who own their music — whether your library is meticulously tagged FLAC or a messy folder of MP3s.

**Platforms:** Windows · Linux · Android  
**License:** GPL-3.0-only  
**Docs:** [Roadmap](docs/ROADMAP.md) · [LAN Sync & Remote](docs/SYNC.md) · [Local Jam](docs/JAM.md) · [External Source Providers](docs/SOURCE-PROVIDERS.md) · [Contributor & Agent Rules](AGENTS.md)

---

## Highlights

### Audio Engine & Playback
- **Native playback everywhere:** `libmpv` (LGPL) on Windows & Linux; `ExoPlayer` / Media3 on Android — never web audio.
- **Audiophile essentials:** True gapless playback, ReplayGain (track & album modes), 10-band graphic equalizer, configurable crossfade, and WASAPI exclusive mode on Windows.
- **Every format FFmpeg decodes:** FLAC, ALAC, WAV, AIFF, Opus, Ogg Vorbis, MP3, AAC/M4A, WV, APE, and more.
- **System integration:** Windows SMTC & Linux MPRIS media keys, close-to-tray, global keyboard shortcuts (`Ctrl+O` to open files directly), and Android Media3 5-button lockscreen/notification controls (Shuffle, Previous, Play/Pause, Next, Favorite).

### Library, Smart Tagging & Messy Archive Friendly
- **Folder Browser:** Browse your actual filesystem hierarchy alongside Songs, Albums, and Artists — ideal for folder-organized or untagged collections.
- **Smart filename fallback:** Untagged audio files automatically parse `Artist - Title` (stripping leading track numbers) without ever overriding embedded tags.
- **Tag Editor, MusicBrainz Matcher & Audio Fingerprinting (AcoustID):** Edit metadata in-place with atomic copy-then-rename writes and full undo history, match tracks/albums against MusicBrainz + Cover Art Archive, or identify completely untagged files by sound using pure-Rust **Chromaprint + AcoustID** (Windows, Linux & Android).
- **Spotify, YouTube Music & M3U Importer:** Import CSV (Exportify / Google Takeout) or M3U playlists directly into **Playlists or Favorites**. Tracks not yet on your device are preserved as cloud rows — tap any missing track to automatically search, stream, and download it into your permanent local library, or click **Download missing** to queue them all.
- **Audio Quality & Duplicate Manager:** Scores lossless/hi-res vs lossy files, detects duplicates (keeping remasters separate from originals), and lets you hide or clean up lower-quality copies.
- **Recoverable Trash:** Deleting a track moves it to NeoModern's cross-platform Trash with instant **Undo**, one-click **Restore**, and configurable **Auto-empty** (default 30 days). You can also **Hide from Library** without touching files on disk.
- **Search, Daylist, Recap & Multi-Profile:** Spotify-style genre browse cards with persistent search history, automatic time-of-day Daylists, listening stats & Recap, full **English & Turkish** localization, and multi-profile support with profile photos, onboarding, and optional PIN lock.

### Private LAN Sync, Wi-Fi Transfer & Local Jam *(Optional, Off by Default)*
- **Encrypted PC ↔ Phone Sync:** Pair over local Wi-Fi via QR code or 6-digit SPAKE2 code (Noise-encrypted, no cloud account, no internet). Syncs favorites, playlists, and listening history with a mass-delete guard — never deletes or modifies your audio files.
- **LAN Remote Control:** Control desktop playback, queue, volume, shuffle, and repeat directly from your phone.
- **Manual Wi-Fi Track Transfer (PC ↔ Phone):** Pull tracks from your paired computer or send tracks from your phone straight into your PC's library over encrypted Wi-Fi (manual copy only — never auto-deletes files).
- **Local Jam / Listen Together (PC & Android Host):** Host a Jam over Wi-Fi or a phone hotspot so friends can listen in sync on their own headphones using a single device's data, search the host's library or online catalog, or upload tracks from their own phone to the host queue.

### Optional External Sources, Smart Downloads & Offline Cache
- Plug in **Subsonic / Navidrome**, custom **HTTP JSON**, or desktop **CLI** providers in Settings → Sources (completely opt-in; pure local player by default).
- **Auto-processed downloads:** Downloaded tracks automatically get cleaned titles, high-confidence (≥85%) MusicBrainz / AcoustID tag & cover completion, and pre-fetched LRCLIB synced lyrics.
- Built-in **LRU offline stream cache** so streamed tracks remain playable offline.

### Fast Delta Updates
- In-app updater with `SHA256SUMS.txt` verification and pure-Rust `NMD1` binary delta patches on Android, Linux, and Windows (automatic fallback to full download if needed).

---

## Download

Get the latest builds from [GitHub Releases](https://github.com/r0madeus/neomodern/releases/latest):

- **Windows:** `NeoModern-x.y.z-windows-x64-setup.exe` (per-user installer) or portable `.zip`  
  *(Note: Windows SmartScreen may show a warning because the installer is not code-signed.)*
- **Linux:** `NeoModern-x.y.z-linux-x86_64.AppImage`
  ```bash
  chmod +x NeoModern-*.AppImage
  ./NeoModern-*.AppImage
  ```
- **Android:** `NeoModern-x.y.z-android-arm64.apk`

---

## Architecture & Stack

- **Core (`crates/neomodern-core`):** Rust (edition 2024) single source of truth — owns playback state, queue, SQLite library, tag editor, Trash, LAN sync/transfer, and delta updater.
- **Bridge (`flutter_app/rust`):** `flutter_rust_bridge` FFI layer (paged queries, file-path covers, throttled playback ticks).
- **UI (`flutter_app`):** Flutter with the Editorial Catalog visual language (`Lora`, `Plus Jakarta Sans`, `JetBrains Mono`, `lucide_icons_flutter`).
- **Audio:** `libmpv2` (desktop) · `ExoPlayer` / Media3 (Android).

---

## Development

### Windows
Prerequisites: Rust (MSVC toolchain), Flutter SDK, Visual Studio C++ build tools.

```powershell
powershell -ExecutionPolicy Bypass -File scripts/fetch-libmpv.ps1   # once
cd flutter_app
flutter pub get
flutter run -d windows
```

`fetch-libmpv.ps1` downloads the LGPL `libmpv` build ([zhongfly/mpv-winbuild](https://github.com/zhongfly/mpv-winbuild)) into `vendor/libmpv/` and generates the import library.

### Linux
```bash
sudo apt install libssl-dev libmpv-dev libasound2-dev libdbus-1-dev
cd flutter_app
flutter pub get
flutter run -d linux
```

### Verification Checks
```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cd flutter_app && flutter pub get && flutter analyze && flutter test
```

All audio engine tests run headless (`ao=null`) and require no sound card.

---

## Licensing Note

`libmpv` is used in its LGPL configuration and linked dynamically (`libmpv-2.dll` on Windows, `libmpv.so.2` inside the Linux AppImage), so it can be replaced by the user.
