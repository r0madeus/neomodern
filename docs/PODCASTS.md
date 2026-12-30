# Podcasts (core)

The podcast core lives in `crates/neomodern-core/src/podcast/` and stores
its data in the library database (schema v23, `library::podcast`). It is
network-gated by `Feature::Podcasts`; Offline Mode blocks feed refresh,
directory search, artwork and downloads.

## Sources and discovery

- Direct RSS/Atom URL (Atom is refused with a clear error; RSS 2.0 with the
  iTunes namespace is the target format).
- HTML `<link rel="alternate" type="application/rss+xml">` discovery and
  `podcasts.apple.com/.../id<collectionId>` links.
- OPML 2.0 import/export (`opml::parse_opml`, `opml::write_opml`).
- Directory search (`directory::DirectoryClient`): Apple iTunes Search API
  first (~20 requests/minute, cached for 6 h), falling back to Podcast
  Index's keyless Apple-compatible `/search` and `/lookup` endpoints. The
  full Podcast Index API is not embedded: its terms forbid keys in
  open-source clients. `tests` use local mock servers only.

## Feed parsing and refresh

- `feed::parse_feed` is bounded (16 MiB input, 20 000 episodes, capped
  titles/descriptions/URLs) and rejects any `<!DOCTYPE>` event. quick-xml
  is pinned to a version with the 2026 quadratic-parsing advisories fixed.
- `service::PodcastService::subscribe` resolves links/pages, parses, upserts
  the feed and episodes and fetches artwork best-effort into the cache.
- `refresh_feed` sends `If-None-Match`/`If-Modified-Since`; `304` updates
  bookkeeping only. Failures back off 5 min doubling to 24 h and never
  delete existing episodes. `refresh_due` checks due feeds with bounded
  concurrency (default limit 20, concurrency 4 at startup).

## Data and user state

- Global: `podcast_feeds`, `podcast_episodes` (with shared download fields).
- Per profile: `podcast_subscriptions` (auto-download, pinned) and
  `podcast_episode_state` (position, completed, last played, played at).
- Progress is saved from the player observer at most every 5 s and on
  pause/track change; an episode counts as completed at 90 % (or the last
  30 s for long episodes). Explicit playback starts at the stored position
  (`PodcastPlayback::start_position_ms`). Completing or skipping a podcast
  episode never writes to the music `listen_events` table.
- Queue entries use `Track::keep_on_restore = true` for episode URLs so
  session normalization keeps them across restarts (ephemeral online
  streams are still dropped). Restore upgrades an entry to its downloaded
  local file when present.
- Artwork is cached under `<cache>/covers/podcasts/feed-<id>.<ext>` and
  resolved by `Library::podcast_cover_for_path` for player/notification
  covers.

## Downloads, auto-download and episode search

`PodcastService::download_episode` writes to `<data_dir>/podcasts/feed-<id>/`
with an atomic `.part` rename, 2 GiB cap, HTML-response rejection, per-episode
cancellation and error state tracking. Deleted or cancelled episodes get
`download_state = 'removed'` so auto-download does not fetch them again.
Files are never added to the music `tracks` table and never go through the
music metadata/lyrics post-download pipeline.

- `auto_download_feed` downloads up to the newest two unplayed episodes of a
  feed whose subscription has `auto_download` enabled. The API triggers it on
  toggle, after manual refresh and after the periodic (15 min) refresh loop.
- `podcast_search_episodes` searches episode titles and show notes with the
  Turkish-aware `neofold` collation, scoped to one feed or all subscriptions.
- `podcast_downloads` lists downloading/downloaded/error episodes, and
  `podcast_storage_info` (FRB) sums the files on disk for the Downloads tab.

## Phase 3 — Podcasting 2.0 extras and BYOK

- **Chapters:** `feed` parses `<podcast:chapters>`; `service::fetch_chapters`
  fetches the JSON (≤ 2 MiB, ≤ 500 chapters, validated image/page URLs, sorted,
  bounded text, cached in memory for 6 h with an 8-entry cache) and the UI
  shows a chapters dialog where tapping a chapter seeks the episode.
- **Transcripts:** `<podcast:transcript>` references (≤ 8 per episode) are
  stored on the episode. `service::fetch_transcript` fetches one declared
  transcript (≤ 2 MiB, ≤ 20 000 cues) and parses VTT, SRT, Podcasting 2.0
  JSON, plain text or HTML into plain-text cues. The UI picks the UI-language
  transcript when available, highlights the current cue and seeks on tap.
  JSON arrays use bounded serde visitors so oversized segment/chapter lists
  fail before allocating unbounded values; malformed/unsafe URLs are dropped.
- **Alternate enclosures:** `<podcast:alternateEnclosure>` + nested
  `<podcast:source>` are stored per episode (≤ 8, http/https only). The
  profile's `selected_enclosure_url` is validated against the episode's own
  list before playback; downloads and progress/cover lookups follow the
  selected stream. The UI offers an "Audio sources" dialog; downloads use the
  selected source, and an existing downloaded file always takes priority over
  a remote stream for offline playback.
- **BYOK Podcast Index:** Settings/dialog accepts a user-supplied API key and
  secret (never embedded in the app; secret never returned by the API or
  logged). `search_with_credentials` signs `search/byterm` with SHA-1
  (`X-Auth-Key`, `X-Auth-Date`, `Authorization`) and falls back to the keyless
  search on failure. Credentials live in `session.json` which is written
  owner-only (`0600` on Unix); backups exclude secrets and restore strips
  them.
- **Chapter/directory images** are fetched through the core's bounded image
  cache (`fetch_cached_image`: 5 MiB body cap, 4096 px / 64 MiB decode limits,
  format allow-list) instead of loading arbitrary remote URLs in Flutter.

## Security audit notes (phases 1–3)

- XML feed/OPML parsing rejects DOCTYPE, caps input bytes, nesting depth (64),
  event count (2M/500k), items, text and URL lengths; quick-xml 0.43 fixes the
  2026 quadratic parsing advisories.
- Every network request goes through `Feature::Podcasts` and bounded body
  reads; URLs must be `http(s)` without embedded credentials; redirects end at
  a validated URL. Error strings drop URLs so tracking/signed tokens do not
  leak into logs, DB error columns or UI.
- Downloads and artwork use fresh `.part` files (`create_new`, no symlink
  following) and only delete files under the app's own podcasts/artwork
  folders. Artwork/chapter images have dimension/allocation limits against
  decompression bombs.
- Directory/transcript/chapter input is treated as untrusted: artwork URLs
  validated, transcripts rendered as plain text, no HTML execution, image
  previews cached rather than loaded directly from feed URLs.
- Credentials: `session.json` and `source_providers.json` are written
  atomically with owner-only permissions on Unix; existing loose files are
  tightened on load. Problem reports include only non-secret settings; logs
  never contain auth headers or secrets. Session/queue restore drops unknown
  remote URLs.
- OPML import is capped (200 feeds, 60 s budget; export escapes XML); fetch
  concurrency is bounded (4) and error backoff caps at 24 h.

## API and UI (Phase 1 & 2)

`flutter_app/rust/src/api/neomodern.rs` exposes the podcast core over FRB
(`podcast_*` functions). The Flutter UI lives in `lib/ui/podcasts_view.dart`:
desktop Library › Podcasts sub-tab (with followed show count) and mobile
Library "Podcasts" chip, directory search / RSS / Apple link subscribe, OPML
import/export, show pages with paged episode lists, episode search and filters
(All / Unplayed / In Progress / Downloaded), episode action menu (play, play
next, add to queue, mark played/unplayed, download / cancel / delete, show
notes), Downloads tab with total storage, and -15 s / +30 s seek controls in
the desktop player bar and mobile now-playing sheet for podcast episodes. The
Settings › Modules panel has a Podcasts network toggle; Offline Mode disables
all podcast networking and shows a notice on the Podcasts screen.

### Spotify-style integration

- **Home shelves:** `lib/ui/widgets/podcast_home_section.dart` renders
  "Continue listening" (resumable episodes with progress and one-tap play),
  "Latest episodes" (newest episodes across followed shows) and "Your shows"
  (followed show grid) on both desktop Home and mobile Home, with "See all"
  linking to the Podcasts screen. Podcasts appear on Home even when the local
  music library is empty.
- **Search:** the global Search screen (desktop and mobile) has a Podcasts
  filter and shows a "Podcasts & Shows" block alongside music results:
  followed shows match instantly, the directory is queried with Turkish-aware
  folding, and RSS / Apple Podcast links can be subscribed directly.
  Subscribing opens the show. The Podcasts screen no longer has a second
  directory search: its input only accepts RSS / Apple Podcast links and
  hands show-name queries over to the global Search with the Podcasts filter
  selected.
- **Quality info:** episode rows and the show-notes/source dialogs show the
  active source's codec, bitrate (declared alternate bitrate or estimated
  from enclosure size and duration) and file size; podcast audio is never
  transcoded.
- **Navigation:** mobile show pages push as a sheet with back swipe; desktop
  opens the show inline inside Library › Podcasts. The home chips on mobile
  include a Podcasts shortcut.
- **Controller state:** `PlayerController` caches subscriptions, continue
  listening and latest episodes, refreshes them on init, library-change events
  and podcast mutations so Home/Search stay in sync without extra FFI calls.

## LAN sync of podcast subscriptions and episode state (schema v25)

Podcast data now travels over the existing encrypted PC ↔ phone sync
(`docs/SYNC.md`, `SYNC_VERSION = 2`, schema v25):

- **Subscriptions:** `sync_podcast_subs` replicates followed show metadata
  (feed URL, title, author, artwork/homepage URL, language, explicit) plus
  separate LWW flags for `subscribed`, `auto_download` and `pinned`.
  Unsubscribing writes a tombstone; the receiving device removes only its
  local subscription row. Feeds, episodes, downloaded files and episode state
  are never deleted by sync. A show not yet fetched on the receiving device
  gets a minimal `podcast_feeds` stub and is refreshed by the normal
  background refresh (episode downloads stay per device).
- **Episode state:** `sync_podcast_states` replicates per-profile progress,
  completion, played timestamps and the selected alternate stream, keyed by
  `(feed_url, guid_key)` rather than local row ids. If the episode has not
  been fetched yet the state stays pending in the sync table and is
  materialised as soon as a refresh adds it (also resolved on the next
  capture). An unknown `selected_enclosure_url` is ignored unless it matches
  the episode's original or alternate source.
- **Profiles:** rows carry `profile_id` and only sync into the profile bound
  to the pairing, exactly like favourites/playlists/history.
- **UX fix (2026-12-30):** subscribing in Podcasts directory search now
  switches the row to a green "Following" state immediately instead of
  flashing back to Subscribe; global Search updates its followed set
  optimistically and waits for the controller's podcast snapshot refresh, so
  a followed show never briefly shows the white Subscribe button again.
