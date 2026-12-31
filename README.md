<p align="center">
  <img src="assets/icons/icon-256.png" alt="NeoModern" width="96">
</p>

# NeoModern

**Serious audio features, a calm modern interface.**  
A free, open-source music player for Windows, Linux and Android — gapless playback, ReplayGain, a 10-band EQ and no cloud account required. Built for people who own their music, whether it's meticulously tagged FLAC or a messy folder of MP3s.

**Status:** Beta (0.25.0) — usable day to day; expect rough edges and changes between releases.<br>
**Platforms:** Windows · Linux · Android  
**License:** GPL-3.0-only

---

## Highlights

### Playback
- **Native audio engines:** `libmpv` on Windows and Linux, ExoPlayer / Media3 on Android.
- **Audiophile essentials:** gapless playback, ReplayGain (track / album), 10-band EQ, crossfade, WASAPI exclusive mode on Windows.
- **Every format FFmpeg decodes:** FLAC, ALAC, WAV, AIFF, Opus, Vorbis, MP3, AAC/M4A, WavPack, APE and more.
- **System integration:** media keys (Windows SMTC, Linux MPRIS), tray, global shortcuts, Android lockscreen and notification controls.

### Library
- **Songs, albums, artists — and your real folders.** A folder browser works even for untagged collections.
- **Smart filename fallback:** untagged files are read as `Artist - Title`; embedded tags always win.
- **Tag editor** with safe atomic writes and undo, **MusicBrainz** matching with cover art, and **AcoustID** fingerprinting to identify untagged files by sound.
- **Quality & duplicate manager:** spots lossless vs lossy copies and duplicates, keeps remasters separate.
- **Recoverable trash:** deletes can be undone or restored; trash auto-empties after 30 days (configurable).
- **Search, daylists, listening stats & recap**, multiple profiles with optional PIN, English and Turkish UI.

### Playlists & import
- Import **CSV** (Exportify, Google Takeout), **M3U/M3U8**, Exportify/Takeout `.zip` archives and Spotify / YouTube Music / Deezer playlist links into playlists or favorites.
- Tracks you don't have yet are kept as placeholders. If you have enabled an [external source](docs/SOURCE-PROVIDERS.md), they can be streamed or downloaded into your library.

### Podcasts
- Subscribe from **RSS feeds, OPML, Apple Podcasts links** or directory search, with a dedicated Podcasts filter in the global Search.
- Show pages with paged episodes, show notes, episode search/filters, chapters, transcripts, alternative audio sources, downloads with auto-download and storage summary, plus resume/completed state.
- Podcast subscriptions and episode progress sync over encrypted LAN sync when enabled. → [docs/PODCASTS.md](docs/PODCASTS.md)

### PC ↔ phone *(optional, off by default)*
- **Encrypted LAN sync** of favorites, playlists, history and podcast subscriptions/episode state — pair by QR or 6-digit code, no account, no internet. Never touches your audio files. → [docs/SYNC.md](docs/SYNC.md)
- **Remote control** of desktop playback from your phone.
- **Wi-Fi track transfer** between paired devices (manual copy only).
- **Local Jam:** friends listen in sync on their own headphones and add songs to the host's queue. → [docs/JAM.md](docs/JAM.md)

### External sources *(optional, off by default)*
- Connect **Subsonic / Navidrome**, a custom **HTTP JSON** API or a desktop **CLI** tool in Settings → Sources. Without one, NeoModern is a purely local player.
- Downloads get cleaned titles, tags, covers and synced lyrics (LRCLIB); an offline cache keeps streamed tracks playable.

### Updates
- In-app updater with signed checksum verification (Minisign Ed25519) and small delta patches on every platform. → [docs/UPDATE-SIGNING.md](docs/UPDATE-SIGNING.md)

### Security & privacy
- **Local-first, no account required:** no telemetry, analytics or ads; Offline Mode and per-feature network switches stop optional network features.
- **Encrypted device links:** LAN sync, remote control and Jam use SPAKE2 pairing and Noise-encrypted sessions, off by default and local-network only.
- **Verified releases and checks:** signed `SHA256SUMS.txt`, delta patches with checksum verification, and CI checks including `cargo-deny`, gitleaks and CodeQL.
- See the [privacy policy](PRIVACY.md) for what is stored locally and what optional services can receive.

---

## Download

Get the latest builds from [GitHub Releases](https://github.com/r0madeus/neomodern/releases/latest):

| Platform | File |
|---|---|
| Windows | `NeoModern_x.y.z_x64-setup.exe` (per-user installer) or `NeoModern_x.y.z_windows-x64-portable.zip` |
| Linux | `NeoModern-x.y.z-linux-x86_64.AppImage` |
| Android | `NeoModern-x.y.z-android-arm64.apk` |

> **Windows:** SmartScreen may warn on first launch because the installer is not code-signed.

```bash
# Linux
chmod +x NeoModern-*.AppImage
./NeoModern-*.AppImage
```

---

## Documentation

| Topic | Doc |
|---|---|
| Roadmap and status | [ROADMAP.md](docs/ROADMAP.md) |
| Podcasts | [PODCASTS.md](docs/PODCASTS.md) |
| LAN sync and remote | [SYNC.md](docs/SYNC.md) |
| Local Jam | [JAM.md](docs/JAM.md) |
| External sources | [SOURCE-PROVIDERS.md](docs/SOURCE-PROVIDERS.md) |
| Profiles | [PROFILES.md](docs/PROFILES.md) |
| Backup and restore | [BACKUP.md](docs/BACKUP.md) |
| Data layout | [DATA-LAYOUT.md](docs/DATA-LAYOUT.md) |
| Privacy policy | [PRIVACY.md](PRIVACY.md) |
| Update signing | [UPDATE-SIGNING.md](docs/UPDATE-SIGNING.md) |
| Performance | [PERFORMANCE.md](docs/PERFORMANCE.md) |

---

## Architecture

- **Core — `crates/neomodern-core`:** Rust (edition 2024), the single source of truth for playback state, queue, SQLite library, tags, trash, podcasts, sync/Jam and updates.
- **Bridge — `flutter_app/rust`:** `flutter_rust_bridge` FFI (paged queries, covers passed as file paths, throttled playback ticks).
- **UI — `flutter_app`:** Flutter.
- **Audio:** `libmpv2` on desktop, ExoPlayer / Media3 on Android.

---

## Development

Common prerequisites: Rust (stable) and the Flutter SDK.

### Windows
Also needed: Visual Studio C++ build tools (MSVC toolchain).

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

### Android
Also needed: Android SDK and NDK (`ANDROID_NDK_HOME` set).

```bash
rustup target add aarch64-linux-android
cd flutter_app
flutter pub get
flutter run -d <device>                                   # debug on a connected phone
flutter build apk --release --target-platform android-arm64
```

### Checks
```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cd flutter_app && flutter pub get && flutter analyze && flutter test
```

Audio tests run headless (`ao=null`) and need no sound card. CI also runs `cargo-deny`, gitleaks, CodeQL (Rust + Actions) and the parser property tests (`cargo test -p neomodern-core --test parser_properties`).

---

## Contributing

Bug reports and pull requests are welcome via [GitHub Issues](https://github.com/r0madeus/neomodern/issues). Please run the checks above before opening a PR. Architecture rules and conventions (for humans and AI agents) are in [AGENTS.md](AGENTS.md); new features are discussed before they land, see the [roadmap](docs/ROADMAP.md).

---

## License

NeoModern is licensed under [GPL-3.0-only](LICENSE).

`libmpv` is used in its LGPL configuration and linked dynamically (`libmpv-2.dll` on Windows, `libmpv.so.2` inside the Linux AppImage), so it can be replaced by the user.
