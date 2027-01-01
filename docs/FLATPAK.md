# Flatpak packaging

NeoModern is packaged as `io.github.r0madeus.neomodern` for Flathub. The
Flatpak metadata lives in
[`packaging/linux/flatpak/`](../packaging/linux/flatpak/):

- `flatpak-flutter.yml` — source manifest template (hand-edited when metadata,
  permissions or build commands change).
- `foreign.json` — sources for native dependencies outside `pubspec.lock`:
  the Rust workspace (`Cargo.lock`) and the cargokit offline patch.
- `generated/` — outputs of `flatpak-flutter` (Flutter SDK module, Rustup
  module, pub/cargo offline sources, cargokit/flutter patches) plus the
  `mpv` module tree needed because `libmpv` is not in the freedesktop runtime:
  `libdisplay-info`/`hwdata` → `libass`, `libplacebo` → `mpv` (`libmpv` only,
  pulse audio output, runtime ffmpeg).
- `io.github.r0madeus.neomodern.yml` — generated offline manifest used by
  local builds and Flathub.
- `flathub.json` — limits Flathub builds to x86_64 for now.

The shared desktop entry and AppStream metadata are in
[`packaging/linux/`](../packaging/linux/):
`io.github.r0madeus.neomodern.desktop`, `io.github.r0madeus.neomodern.metainfo.xml`.
Screenshots used by AppStream are in [`docs/screenshots/`](../docs/screenshots/).

## Regenerating the manifest

The generated files are committed. Regenerate after changing `pubspec.lock`,
`Cargo.lock`, the Flutter version in `pubspec.yaml`, or the app's Flatpak
permissions:

```bash
# One-time: flatpak-flutter (requirements: packaging, PyYAML, tomlkit)
python3 -m venv /tmp/flatpak-flutter-venv
/tmp/flatpak-flutter-venv/bin/pip install packaging==25.0 PyYAML==6.0.3 tomlkit==0.13.3
git clone --depth 1 https://github.com/TheAppgineer/flatpak-flutter /tmp/flatpak-flutter

cd packaging/linux/flatpak
/tmp/flatpak-flutter-venv/bin/python /tmp/flatpak-flutter/flatpak-flutter.py flatpak-flutter.yml
```

Set the upstream `tag:` in `flatpak-flutter.yml` to the release tag (or the
commit being worked on) before regenerating. The generator rewrites the app
source with both `tag` and `commit`; keep the pinned `commit` and remove the
`tag` line in `io.github.r0madeus.neomodern.yml` if the linter complains.
`flatpak-flutter` does not generate the `mpv` module tree; keep those files in
`generated/modules/`.

The Flutter SDK (`3.50.4`) and Rust (`1.100.1`) modules are pinned. Flutter's
Linux build tool selects `clang`/`clang++`, hence the
`org.freedesktop.Sdk.Extension.llvm22` extension in the manifest.

## Local build

```bash
flatpak install -y flathub org.flatpak.Builder
flatpak remote-add --if-not-exists --user flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak run org.flatpak.Builder --force-clean --sandbox --user --install \
  --install-deps-from=flathub --ccache \
  --repo="$HOME/.cache/neomodern-flatpak/repo" \
  "$HOME/.cache/neomodern-flatpak/build" \
  packaging/linux/flatpak/io.github.r0madeus.neomodern.yml
flatpak run io.github.r0madeus.neomodern
```

The manifest is offline: all Dart/Cargo/Flutter SDK/mpv sources are
pinned in `generated/`. If a build fails because a package tries to download
something, follow the `flatpak-flutter` troubleshooting flow and add the
missing source to `foreign.json` or the manifest.

Lint checks used by Flathub:

```bash
flatpak run --command=flatpak-builder-lint org.flatpak.Builder manifest \
  packaging/linux/flatpak/io.github.r0madeus.neomodern.yml
flatpak run --command=flatpak-builder-lint org.flatpak.Builder appstream \
  packaging/linux/io.github.r0madeus.neomodern.metainfo.xml
```

## Flathub submission

1. Push the repository so the pinned commit in
   `io.github.r0madeus.neomodern.yml` exists on GitHub.
2. Fork `flathub/flathub` with **Copy the master branch only** unchecked.
3. Branch from `new-pr`, add `io.github.r0madeus.neomodern.yml`,
   `flathub.json` and the `generated/` directory next to it.
4. Open the PR against `new-pr` titled `Add io.github.r0madeus.neomodern`.
   In the description explain permissions:
   - `--filesystem=home`, `/run/media`, `/media`, `/mnt`: the music library is
     an arbitrary folder of audio files watched, scanned and tag-edited
     directly by the Rust core; external drives may hold the library too.
   - `--share=network`: optional online metadata/lyrics/podcast services,
     Subsonic and other external sources, encrypted LAN sync/Jam, release
     update checks and runtime tool setup outside Flatpak.
   - `--socket=pulseaudio`: libmpv audio output through the runtime's Pulse
     compat layer.
   - `--talk-name=org.kde.StatusNotifierWatcher`: StatusNotifierItem tray
     icon on Wayland/X11 hosts.
   - `--device=dri`, `--socket=wayland`, `--socket=fallback-x11`,
     `--share=ipc`: Flutter/GTK rendering.
   The in-app GitHub updater and managed yt-dlp/ffmpeg downloads are disabled
   when `FLATPAK_ID` or `/.flatpak-info` is present; the UI points to Flathub
   and the runtime provides `ffmpeg`.
5. Reply `bot, build` if the bot has not started a build, address review
   comments, and ask for `io.github.r0madeus.neomodern` verification through
   the Flathub developer portal (GitHub login for `io.github.r0madeus`).

   **Flathub Generative AI policy (read before submitting):** Flathub requires
   disclosure of AI-generated/AI-assisted application code, documentation and
   packaging, and states that Flathub manifests must not contain AI-generated
   or AI-assisted content. Submission PRs, their commit messages, descriptions
   and review replies must be written and opened by a human, not by an AI
   agent. The manifest/metainfo in this repository were prepared with AI
   assistance: a human maintainer must review/rewrite the submitted manifest
   and metadata, and write the disclosure and PR text personally.
6. After acceptance, updates go through the `flathub/io.github.r0madeus.neomodern`
   repository; the generated manifest in this repo is still the source of
   truth for regenerating offline sources.
