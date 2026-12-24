# Update signing

Every release publishes `SHA256SUMS.txt` together with its detached Minisign
signature `SHA256SUMS.txt.minisig`. The in-app updater verifies that signature
against a public key compiled into `crates/neomodern-core/src/update.rs`
(`UPDATE_PUBLIC_KEY`) before it trusts any checksum, downloads an installer or
applies a delta patch. A compromised GitHub account alone therefore cannot
ship an update this app would install.

The signing algorithm is Ed25519 in Minisign's pre-hashed mode (the default of
`minisign -S` with an Ed25519 key). Legacy (unhashed) signatures are rejected.

## Keys

- **Public key** (also the `-P` value in `.github/workflows/release.yml` and
  the `UPDATE_PUBLIC_KEY` constant):

  ```
  RWSPJSbadTp/0WY156M5N0VuYyCMYHtGjODjx6BAX0OlSqkajdoMYQrY
  ```

- **Secret key**: `MINISIGN_SECRET_KEY` repository secret (the full text of the
  `neomodern-update.key` file, including its comment line). It was generated
  once, offline, with Minisign 2.0.1:

  ```sh
  minisign -G -E -W -p neomodern-update.pub -s neomodern-update.key
  ```

  Keep a copy somewhere safe outside GitHub. Do not commit it, paste it into
  issues or store it in the vault. If it is lost, rotate (below).

The release workflow fails when the secret is missing; an unsigned release is
never published.

## Manual verification

```sh
# Minisign 2.0.1 (the release workflow uses this exact version)
minisign -Vm SHA256SUMS.txt -P 'RWSPJSbadTp/0WY156M5N0VuYyCMYHtGjODjx6BAX0OlSqkajdoMYQrY'
sha256sum -c SHA256SUMS.txt
```

## Rotating the key

1. Generate a new pair with the command above.
2. Replace `UPDATE_PUBLIC_KEY` in `crates/neomodern-core/src/update.rs` and the
   `-P` value in `.github/workflows/release.yml` with the new public key.
3. Update `MINISIGN_SECRET_KEY` in the repository secrets.
4. Ship a release; copies still carrying the old public key will not install
   releases signed with the new key, so users update to this version first.
   Update `docs/UPDATE-SIGNING.md` with the new public key.
