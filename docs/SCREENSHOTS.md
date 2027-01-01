# README screenshots

The README has a placeholder comment where screenshots belong. Capture the
following images from a release build with a demo library (no personal paths,
usernames, real listening history or private notes visible) and save them as
PNG under `docs/screenshots/`:

| File | Screen | What it should show |
|---|---|---|
| `desktop-library.png` | Desktop, library / now playing | Dark Sharp High-Contrast UI, album grid or song list, player bar, cover art, sidebar visible |
| `desktop-now-playing.png` | Desktop, now-playing view | Large cover, synced lyrics, queue or "Next in queue" |
| `mobile-home.png` | Android, Home | Home feed with mixes, mini player, bottom tab bar |
| `mobile-player.png` | Android, full-screen player | Cover-tinted player, lyrics line, transport controls |

Capture notes:

- Native window sizes: desktop around 1280×800 (not maximized on a huge monitor), phone portrait without status-bar notifications or personal info.
- Use the app's built-in screenshot output or GNOME's screenshot tool; avoid desktop background and other windows.
- Keep each file under ~500 KB (PNG, 8-bit; no retina upscaling).
- After the files exist, replace the placeholder comment in `README.md` with:

```html
<p align="center">
  <img src="docs/screenshots/desktop-library.png" alt="NeoModern desktop library" width="720"><br>
  <img src="docs/screenshots/mobile-home.png" alt="NeoModern Android home" width="240">
  <img src="docs/screenshots/mobile-player.png" alt="NeoModern Android player" width="240">
</p>
```
