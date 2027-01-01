# Release notes style

Every GitHub release uses English first and Turkish second, so both UI
languages are covered. Keep notes short: 3–6 bullets per language, grouped by
theme, describing user-visible changes only. Mention breaking changes or
required manual steps explicitly.

Template:

```markdown
## NeoModern vX.Y.Z — Short title (English)

- **Theme:** one-line outcome-oriented bullet with the concrete behavior.
- **Theme:** ...
- **Stability and security:** fixes and dependency updates worth knowing.
- **CI / build:** only if release or build behavior changed.

<details>
<summary>Türkçe</summary>

## NeoModern vX.Y.Z — Kısa başlık

- **Tema:** kullanıcıya yansıyan sonucu anlatan tek satır.
- **Tema:** ...
- **Kararlılık ve güvenlik:** bilinmesi gereken düzeltmeler ve bağımlılık güncellemeleri.
- **CI / derleme:** yalnız release veya derleme davranışı değiştiyse.

</details>
```

Rules:

- `vX.Y.Z` in the heading matches the release tag and `pubspec.yaml` version.
- No hype words or unverified claims; every bullet must be backed by a change in
  this release.
- Screenshots or before/after notes go in the release body only if the release
  is a notable UX change.
