# Security policy

## Supported versions

Only the latest release of NeoModern receives security fixes. Older releases
are not patched.

## Reporting a vulnerability

Please do not open a public issue, PR or discussion for a security problem.

Report it privately through GitHub's security advisory form:

https://github.com/r0madeus/neomodern/security/advisories/new

Include, when possible:

- Affected version and platform (Windows, Linux, Android)
- A description of the issue and its impact
- Steps to reproduce or a proof of concept
- Any suggested fix

You can expect an acknowledgement within a few days. If the report is valid,
a fix is prepared and a new release is published before the advisory is
disclosed. Credit is given in the advisory unless you prefer otherwise.

## Scope

In scope:

- `crates/neomodern-core` (library, tag writes, parsers, network clients, sync/Jam, updater)
- `flutter_app` (UI and the Rust bridge)
- Release artifacts and the update signing pipeline
- The GitHub workflows in `.github/workflows/`

Out of scope:

- Issues that require a compromised device or local attacker with the same user privileges
- Third-party services (Subsonic/Navidrome servers, RSS feeds, MusicBrainz, LRCLIB, podcast hosts)
- Missing hardening features with no concrete attack path

## What the project already does

- Updates are signed and verified: `SHA256SUMS.txt` is checked against the Minisign public key before any download is trusted (see `docs/UPDATE-SIGNING.md`).
- LAN sync, remote control and Jam use SPAKE2 pairing and Noise-encrypted sessions, are off by default and only bind on the local network.
- External input is treated as untrusted: URL schemes are restricted, response sizes are capped, and archive entries are never written to disk by path.
- CI runs gitleaks, `cargo-deny` and CodeQL on every change.
