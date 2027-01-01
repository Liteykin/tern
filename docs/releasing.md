# Releasing Tern

Push a tag such as `v0.2.0`. GitHub then tests, builds, signs and publishes that version, and running copies change over to it by themselves.

## How an update reaches people

1. Once a day, Tern reads `update.json` from the newest GitHub release. It sends nothing about the Mac or its user.
2. The file is signed. Tern compares the signature with the public key built into it, and ignores anything that does not match.
3. If the version is newer, Tern downloads the ZIP and checks its size, its SHA-256, the app inside, its version and its code signature. Once Tern is signed by an Apple team, only that team's apps are accepted.
4. The sidebar says "Update ready". Old and new trade places when Tern quits, in one step, so there is a whole app at every moment.

Copies built from source look for nothing, because `release.conf` names no repository. The repository has to be public: copies fetch updates without signing in, and GitHub does not serve them from a private one.

## Before the first release

These choices are hard to undo, so make them first.

1. **Verify `LICENSE` and `release.conf`** (`TERN_ID = com.liteykin.tern`, `TERN_REPO = Liteykin/tern`). macOS ties permissions, website logins and saved passwords to `TERN_ID`, so do not change it after shipping.
2. **Make the update key.** This prints the public half, which goes in `release.conf` as `TERN_PUBLIC_KEY`:

   ```bash
   swift run dev new-key ~/tern-update.key
   ```

   Keep the file in a password manager, and never in the repository. Whoever has it can send an app to everyone who uses Tern. If it is lost, existing copies can never update again.

3. **Get a Developer ID certificate.** It needs a paid [Apple Developer membership](https://developer.apple.com/programs/). Without one, macOS blocks the app for everyone who downloads it, and may ask for permissions and Keychain access again after each update.
4. **Add an environment** called `release` under Settings → Environments. Give it yourself as required reviewer if you want to approve each release by hand. Put these secrets in it:

| Secret | What it is |
|---|---|
| `TERN_UPDATE_KEY` | The contents of `~/tern-update.key` |
| `APPLE_CERTIFICATE` | The Developer ID certificate with its private key, exported as `.p12`, in base64 |
| `APPLE_CERTIFICATE_PASSWORD` | The password chosen for that export |
| `APPLE_NOTARY_KEY` | An App Store Connect API key, the contents of the `.p8` file |
| `APPLE_NOTARY_ID` | That key's ID |
| `APPLE_NOTARY_ISSUER` | The issuer ID shown beside it |

To publish without a certificate anyway, set the variable `TERN_UNSIGNED` to `yes`, or dispatch the `Release` workflow manually with `unsigned: true`.

## Artifacts and Provenance

Every release publishes:

- `Tern-<version>.dmg` — universal (`arm64` + `x86_64`) drag-and-drop disk image
- `Tern-<version>.zip` — universal archive consumed by in-app auto-updates and `scripts/install.sh`
- `update.json` — Ed25519-signed release manifest
- `SHA256SUMS` — SHA-256 digests for all archives
- `tern.rb` — generated Homebrew Cask formula for the release
- GitHub SLSA Build Provenance Attestations (`gh attestation verify Tern-*.dmg --repo Liteykin/tern`)

## Each release

1. Write what is new in [CHANGELOG.md](../CHANGELOG.md), under a heading with the version.
2. Play the update on your Mac. This uses a throwaway key and leaves your own copy alone:

   ```bash
   swift run dev rehearse
   ```

3. Commit, then push a tag:

   ```bash
   git tag v0.2.0
   ```

   ```bash
   git push origin v0.2.0
   ```

## If a release is bad

Delete it on GitHub, or mark it as a pre-release. Copies that have not updated yet will then see the one before it and stay as they are. Copies that have updated never go back, so fix the problem and publish a higher version.
