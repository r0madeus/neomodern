# Accessibility

**Last reviewed:** 2027-01-01

NeoModern is a local-first music player for Windows, Linux and Android. This
document records the accessibility work that is already in place, the known
limitations, and how to report a barrier. It is an honest status report, not a
claim of full conformance.

## Commitment

We treat accessibility barriers as bugs. Reports are welcome, and fixes are
made where the project can verify and test them. NeoModern has not yet been
audited against WCAG 2.1 or 2.2, so no conformance level is claimed.

## Supported environments

NeoModern is published for Windows, Linux (x86_64) and Android (arm64) on the
[GitHub Releases page](https://github.com/r0madeus/neomodern/releases). The
Linux build is developed and tested on Fedora with GNOME Wayland.

## What is in place

- **Keyboard shortcuts on desktop:** play/pause (`Space`), seek (`←`/`→`),
  previous/next track (`Ctrl+←`/`Ctrl+→`), volume (`Ctrl+↑`/`Ctrl+↓`), mute
  (`M`), shuffle (`S`), repeat (`R`), focus search (`Ctrl+K`), open an audio
  file or folder (`Ctrl+O`), multi-select in Songs (`Shift`/`Ctrl`+click) and
  the shortcuts guide (`?` or `F1`).
- **High-contrast visual language:** the interface uses the Monochrome + REC
  palette (`#09090B`, `#FAFAFA`, `#E5484D`) with 2–4px corner radii and no
  decorative shadows.
- **Labels and tooltips:** most icon-only controls expose a tooltip or text
  label, and core playback controls include Flutter semantics annotations.
- **Localization:** the interface is available in English and Turkish.
- **Reduced motion:** several mobile sheets and transitions respect the
  system's animation-disable setting (`MediaQuery.disableAnimations`).

## Known limitations

- No formal WCAG 2.1/2.2 audit has been performed. Focus order, focus
  indicators and target sizes have not been checked screen by screen.
- **Screen readers:** support is partial. Orca, NVDA, Narrator and TalkBack
  have not been systematically tested. Dynamic changes such as track changes,
  queue updates and dialogs may not be announced reliably, and some
  custom-drawn controls may lack useful labels or state.
- **Keyboard navigation:** shortcuts cover playback and a few navigation
  actions, but not every view or dialog can be fully operated from the
  keyboard; some track actions use right-click or touch long-press.
- **Text scaling and display settings:** large font sizes, display scaling and
  OS high-contrast themes have not been audited and may cause overflow or
  clipped layouts.
- **Reduced motion coverage:** not every animation and transition yet honors
  the system setting.
- **Android and Windows:** assistive technology testing on Android (TalkBack)
  and Windows (Narrator, High Contrast themes) is still missing.

## Reporting an accessibility barrier

Open an issue on the [issue tracker](https://github.com/r0madeus/neomodern/issues)
with `[Accessibility]` in the title; there is an `accessibility` label for these
reports. Please include:

- NeoModern version and platform (Windows, Linux distribution, or Android
  version and device)
- The assistive technology or input method you use (screen reader, keyboard,
  zoom level, high-contrast theme)
- What you tried to do, what happened, and what you expected
- Whether it still happens with only local files (no external sources or LAN
  sync)

If the report contains private information, contact the maintainer at
r0mad3us@gmail.com instead of opening a public issue.
