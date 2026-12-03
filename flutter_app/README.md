# NeoModern – Flutter app

The Flutter UI for [NeoModern](../README.md). It renders state and sends
commands; queue, playback and library live in the Rust core
(`crates/neomodern-core`), bridged through `flutter_rust_bridge` (`rust/`).

```bash
flutter pub get
flutter run -d linux      # or: windows, <android device>
flutter analyze && flutter test
```

Platform prerequisites, architecture rules and release notes are in the
[root README](../README.md), [AGENTS.md](../AGENTS.md) and
[docs/ROADMAP.md](../docs/ROADMAP.md).
