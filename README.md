<p align="center">
  <img src="assets/icons/icon-256.png" alt="NeoModern" width="96">
</p>

# NeoModern

A local-first music player for Windows, Linux and Android, built for people who
own their music: gapless playback, ReplayGain, a 10-band EQ and no cloud account
required.

**Status:** Beta (0.25.1). Usable day to day; expect rough edges between releases.  
**Platforms:** Windows · Linux · Android  
**License:** GPL-3.0-only

---

<!-- Screenshots: add the images from docs/screenshots/ here once captured (see docs/SCREENSHOTS.md). -->

## Features

### Playback
- Native audio engines: `libmpv` on Windows and Linux, ExoPlayer / Media3 on Android.
- Gapless playback, ReplayGain (track and album), 10-band EQ with preamp, crossfade, and WASAPI exclusive mode on Windows.
- Plays what FFmpeg decodes: FLAC, ALAC, WAV, AIFF, Opus, Vorbis, MP3, AAC/M4A, WavPack, APE and more.
- System integration: media keys, Windows SMTC, Linux MPRIS, system tray, global shortcuts, Android lockscreen and notification controls.

### Library
- Songs, albums and artists, plus a folder browser for untagged collections.
- Untagged files fall back to `Artist - Title` from the file name; embedded tags always win.
- Tag editor with atomic writes and undo; MusicBrainz matching with cover art; AcoustID fingerprinting to identify untagged files.
- Quality and duplicate manager: spots lossless vs lossy copies and duplicates while keeping remasters separate.
- Recoverable trash: delete with undo, restore individual tracks, auto-empty after 30 days (configurable).
- Search, daylists, listening stats and recap, multiple profiles with an optional PIN, English and Turkish UI.

### Playlists & import
- Import CSV (Exportify, Google Takeout), M3U/M3U8, Exportify/Takeout `.zip` archives and Spotify / YouTube Music / Deezer playlist links into playlists or favourites.
- Tracks you do not have yet are kept as placeholders; with an [external source](docs/SOURCE-PROVIDERS.md) enabled they can be streamed or downloaded into your library.
- Imports only use playlist data you export or that your own account can access; the terms of those services still apply. NeoModern is not affiliated with Spotify, YouTube Music or Deezer, and those names are trademarks of their respective owners.

### Podcasts
- Subscribe from RSS feeds, OPML, Apple Podcasts links or directory search, with a dedicated Podcasts filter in global Search.
- Show pages with paged episodes, show notes, episode search and filters, chapters, transcripts, alternative audio sources, downloads with auto-download and storage summary, plus resume/completed state.
- Podcast subscriptions and episode progress sync over the optional encrypted LAN sync. See [docs/PODCASTS.md](docs/PODCASTS.md).

### Optional features (off by default)

These are opt-in and can be disabled in Settings, so a purely local setup never
touches the network or other devices.

- **PC ↔ phone (experimental):** encrypted LAN sync of favourites, playlists, history and podcast state, remote control of desktop playback, Wi-Fi track transfer between paired devices, and Local Jam (shared listening with queue adds). Pair by QR or 6-digit code; no account or internet involved; audio files are never modified. See [docs/SYNC.md](docs/SYNC.md) and [docs/JAM.md](docs/JAM.md).
- **External sources (experimental):** Subsonic / Navidrome, a custom HTTP JSON API or a desktop CLI tool. Downloaded tracks get cleaned titles, tags, covers and synced lyrics (LRCLIB); an offline LRU cache keeps streamed tracks playable. See [docs/SOURCE-PROVIDERS.md](docs/SOURCE-PROVIDERS.md).
- **Online metadata:** MusicBrainz, AcoustID, Cover Art Archive, artist info and lyrics lookups are per-feature switches. There is no telemetry, analytics or ads.

### Updates
- In-app updater with signed checksum verification (Minisign Ed25519) and small delta patches. See [docs/UPDATE-SIGNING.md](docs/UPDATE-SIGNING.md).

---

## Security & privacy

- **Local-first:** no account, no telemetry, no ads. Offline Mode and per-feature network switches stop all optional network access.
- **Encrypted device links:** LAN sync, remote control and Jam use SPAKE2 pairing and Noise-encrypted sessions, are off by default and stay on the local network.
- **Verified releases:** signed `SHA256SUMS.txt`, delta patches verified against it, and CI checks including `cargo-deny`, gitleaks and CodeQL.
- See [PRIVACY.md](PRIVACY.md) for what is stored locally and what optional services can receive.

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
| Roadmap and status | [docs/ROADMAP.md](docs/ROADMAP.md) |
| Contributing | [CONTRIBUTING.md](CONTRIBUTING.md) |
| Code of conduct | [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) |
| Accessibility | [ACCESSIBILITY.md](ACCESSIBILITY.md) |
| Security policy | [SECURITY.md](SECURITY.md) |
| Screenshot capture list | [docs/SCREENSHOTS.md](docs/SCREENSHOTS.md) |
| Release notes template | [docs/RELEASE-NOTES.md](docs/RELEASE-NOTES.md) |
| Podcasts | [docs/PODCASTS.md](docs/PODCASTS.md) |
| LAN sync and remote | [docs/SYNC.md](docs/SYNC.md) |
| Local Jam | [docs/JAM.md](docs/JAM.md) |
| External sources | [docs/SOURCE-PROVIDERS.md](docs/SOURCE-PROVIDERS.md) |
| Profiles | [docs/PROFILES.md](docs/PROFILES.md) |
| Backup and restore | [docs/BACKUP.md](docs/BACKUP.md) |
| Data layout | [docs/DATA-LAYOUT.md](docs/DATA-LAYOUT.md) |
| Privacy policy | [PRIVACY.md](PRIVACY.md) |
| Update signing | [docs/UPDATE-SIGNING.md](docs/UPDATE-SIGNING.md) |
| Performance | [docs/PERFORMANCE.md](docs/PERFORMANCE.md) |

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

Audio tests run headless (`ao=null`) and need no sound card. CI also runs `cargo-deny`, gitleaks, CodeQL (Rust and Actions) and the parser property tests (`cargo test -p neomodern-core --test parser_properties`).

---

## Contributing

Bug reports and pull requests are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md). Please run the checks above before opening a PR. Architecture rules and conventions are in [AGENTS.md](AGENTS.md); new features are discussed before they land, see the [roadmap](docs/ROADMAP.md).

Some code and documentation in this repository is written with AI coding agents under the maintainer's direction and review. The maintainer reviews every change and is responsible for each release.

---

## License

NeoModern is licensed under [GPL-3.0-only](LICENSE).

`libmpv` is used in its LGPL configuration and linked dynamically (`libmpv-2.dll` on Windows, `libmpv.so.2` inside the Linux AppImage), so it can be replaced by the user.
