# NeoModern Privacy Policy

**Effective date:** 2026-12-31  
**Applies to:** NeoModern for Windows, Linux and Android, and the source repository at <https://github.com/r0madeus/neomodern>.

NeoModern is a local-first, open-source music player. It does not require an account and the developer does not run a server that collects your data. This policy explains what is stored on your device, when the app contacts the internet, and how you control or delete your data.

## 1. Information stored on your device

NeoModern keeps your library and preferences in its local app data and cache folders. This includes:

- **Library database:** music folder paths, track metadata and tags, playlists, favorites, listening history and stats, profiles (including optional PINs), scan indexes, tag undo history, podcast subscriptions and episode progress, and paired-device records/pairing secrets.
- **Session and settings:** playback queue, player and UI settings, feature switches, and optional credentials you enter (for example an AcoustID API key, Podcast Index key/secret, or credentials for a self-hosted OpenSubsonic/Navidrome server).
- **User files and fetched data:** playlist and album covers you choose or download, artist pictures, lyrics, podcast downloads/metadata, sync backups (`sync-backups`, up to five recent copies) and locally kept logs/diagnostics.
- **Caches and tools:** regenerable cover/lyrics caches, downloaded update packages, and optional `yt-dlp`/`ffmpeg` tools.

Your music files stay in your own folders. NeoModern only changes them when you explicitly edit tags, move them, trash/delete them or download new files. The full storage layout is documented in [`docs/DATA-LAYOUT.md`](docs/DATA-LAYOUT.md).

## 2. Information we collect

**None.** NeoModern has no telemetry, analytics, crash reporting, advertising, tracking identifiers or user accounts. The developer does not receive your library, listening history, settings, credentials or device identifiers.

## 3. When NeoModern connects to the internet

NeoModern works offline. Network access is controlled by **Offline Mode** and per-feature switches in Settings. Requests are sent directly from your device to the service involved; the developer does not proxy them. Depending on the features you use, the app may send:

- **Update checks (on by default, can be disabled):** a quiet startup check and manual checks request the latest release metadata from the GitHub Releases API. Downloading an update fetches release assets from GitHub and verifies the signed checksum list before installing. GitHub receives standard request data such as your IP address and user agent.
- **Lyrics:** track metadata (such as title, artist, album and duration) is sent to LRCLIB to look up synced lyrics. Sharing lyrics on LRCLIB is only done when you choose it.
- **Metadata and artist info:** search/match terms and track metadata may be sent to MusicBrainz, Cover Art Archive, the iTunes Search API, Deezer and Wikipedia. If you configure an AcoustID API key and run fingerprint matching, the audio fingerprint and duration of the selected file are sent to AcoustID.
- **Online search, streaming and downloads:** queries you enter may be sent to the built-in online sources (for example YouTube/YouTube Music endpoints via `yt-dlp`, the iTunes Search API and Deezer). If you enable automatic tool setup, `yt-dlp` and `ffmpeg` builds are downloaded from their GitHub release pages. Downloaded tracks and metadata are stored locally.
- **Podcasts:** subscribed feed URLs, episode media/artwork/chapters/transcripts, and directory search queries. Directory search uses Apple's iTunes Search API and Podcast Index (keyless endpoints, or the API key you provide).
- **External sources you configure:** requests go only to the endpoint you add (HTTP/JSON server, OpenSubsonic/Navidrome server or a local CLI adapter). Credentials for those services are stored locally and sent only to that service.
- **Links you open:** opening a project link, documentation page or the "Report issue" action opens GitHub (or another link you click) in your browser. A diagnostic report is only submitted if you choose to attach it.

These third-party services receive standard technical data (such as IP address, request headers, and the query or identifiers described above) and handle it under their own privacy policies. The developer does not sell, rent or share personal information, and there are no ads.

## 4. Paired devices and local network features

PC ↔ phone sync, phone remote control, Wi-Fi track transfer and Local Jam are **experimental and off by default**. They communicate directly over your local network; there is no cloud relay and no internet connection is used.

- **Pairing and encryption:** devices pair with a QR code or 6-digit code using SPAKE2, then sessions use Noise encryption. Pairing secrets and paired-device records are stored only on your devices.
- **Synced data:** favorites, playlists, listening history, podcast subscriptions/episode state (per profile) and remote-control state. Audio files, settings, tags and covers are not synced. Wi-Fi transfer copies a track only when you choose it on a paired device.
- **Local Jam:** runs in memory on the host desktop. Guests can see the host's current/upcoming queue, search the host's library and add songs; guest keys are dropped when the Jam ends, the switch is turned off or the app quits. Guest records are not saved as paired devices.
- **Controls:** turning off "Allow phone connections", the Jam switch, or removing a pairing ends the corresponding access; deleting app data removes stored pairing records and keys.

## 5. Retention, deletion and your choices

All data is kept on your device until you delete it. You can:

- Turn on **Offline Mode** or turn off individual network feature switches (Updates, Lyrics, Metadata, Artist Info, Online, Podcasts) to stop the corresponding requests.
- Remove an external source or API key in Settings; delete library items, playlists, history or profiles inside the app; empty the trash; or clear caches.
- Delete the app's data and cache folders to remove everything NeoModern stores. On Windows these are `%APPDATA%\io.github.r0madeus.neomodern` (data) and `%LOCALAPPDATA%\io.github.r0madeus.neomodern` (cache). On Linux and Android they are the app's standard application data/cache directories (Android app storage; on Linux typically `~/.local/share/io.github.r0madeus.neomodern` and `~/.cache/io.github.r0madeus.neomodern`). Uninstalling the app may leave these folders behind.
- Delete exported backup files yourself; backups are written only to a location you choose. Imported data replaces local data only after confirmation, and a pre-import copy is kept locally.

## 6. Changes to this policy

Changes will be published in this file with an updated effective date. Material changes will also be noted in release notes.

## 7. Contact

For privacy questions or requests, open an issue at <https://github.com/r0madeus/neomodern/issues> or contact the maintainer through GitHub (<https://github.com/r0madeus>). NeoModern's source code is available under GPL-3.0-only at <https://github.com/r0madeus/neomodern>.
