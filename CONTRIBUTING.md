# Contributing to NeoModern

Thanks for taking a look. This document covers how to report bugs, propose
features and send pull requests.

All participation in this project is covered by the
[Code of Conduct](CODE_OF_CONDUCT.md). Accessibility barriers are treated as
bugs; see [ACCESSIBILITY.md](ACCESSIBILITY.md) for the current status and how to
report one.

## Reporting bugs

Open an issue with the bug report template. Include:

- NeoModern version and platform (Windows, Linux distro, Android version and device)
- Exact steps to reproduce, what you expected and what happened
- Logs or a problem report if possible (Settings → System → Problem Report; home folder paths are redacted)
- Whether the bug happens with only local files (no external sources, no LAN sync)

## Proposing features

NeoModern intentionally keeps a small, local-first scope. Open a feature request
issue and describe the problem you want solved before sending code — large
features need the maintainer's decision first (tracked in the roadmap and the
maintainer's notes). Ideas that are not accepted go to the roadmap's "later"
list instead of the code.

## Pull requests

1. Keep each PR focused on one change and use English for code, comments,
   commit messages and the PR description.
2. Follow the architecture and security rules in [AGENTS.md](AGENTS.md). In
   short: Rust (`crates/neomodern-core`) owns the queue, playback state and
   library; Flutter only renders and sends commands; libmpv is only called from
   the audio module; external input is untrusted.
3. Add or update tests for behavior changes. Tests must not need a sound card
   (`ao=null`).
4. Run the checks before pushing:

```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cargo deny check
cd flutter_app && flutter pub get && flutter analyze && flutter test
```

5. One open PR per repository at a time: put follow-up commits on the same
   branch/PR instead of opening a new PR for every change. Wait for the
   maintainer's review before merging.

## Security

Do not open public issues for security problems. Follow [SECURITY.md](SECURITY.md).

## Licensing

By contributing, you agree that your contributions are licensed under
GPL-3.0-only (the repository's license). Only submit code and assets you have
the right to contribute; third-party assets must have a compatible free license
and their source, author and license must be recorded.
