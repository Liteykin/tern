# Install Tern

On macOS 14 or later (Apple silicon or Intel):

```sh
curl -fsSL https://raw.githubusercontent.com/Liteykin/tern/main/scripts/install.sh | sh
```

This downloads the latest release, checks its SHA-256 against `SHA256SUMS`, verifies its code signature, and installs
`Tern.app` into `/Applications` (or `~/Applications` if `/Applications` isn't writable). If no GitHub release exists yet,
it builds and installs from source when Xcode is present.

Environment variables and flags:

| Option | Effect |
|---|---|
| `TERN_VERSION=0.2.0` or `--version 0.2.0` | Install a specific version |
| `TERN_INSTALL_DIR=~/Applications` or `--to ~/Applications` | Install into another folder |
| `--from-source` | Build and install locally with Xcode and Swift |
| `--open` | Launch Tern after installing |

## From source

You need Xcode 27 (Swift 6.4). Installing [just](https://just.systems) (`brew install just`) is optional; every recipe
wraps `swift run dev`.

```sh
git clone https://github.com/Liteykin/tern
cd tern
just run            # or: swift run dev install --open
```

`just install` automatically signs `Tern.app` with your local Apple Development or Developer ID certificate when one is
in your Keychain, so macOS keeps permissions, Full Disk Access, and Keychain items intact across rebuilds.

Check your setup at any time:

```sh
just doctor
```

## Homebrew

Once a release is published, the generated Cask (`Casks/tern.rb` and `tern.rb` attached to each GitHub release) can be
installed with:

```sh
brew install --cask Casks/tern.rb
```

## Update

Signed releases update themselves automatically once a day, or via **Tern → Check for Updates…**. If you built from
source:

```sh
git pull
just install
```

## Uninstall

```sh
just uninstall
# or: rm -rf /Applications/Tern.app
```

Your tabs, history, and notes live in `~/Library/Application Support/Tern`, and saved passwords in the macOS Keychain.
Remove `~/Library/Application Support/Tern` only if you want to erase all local browser data.

## Check a download

The installer compares every download with its SHA-256 in `SHA256SUMS`. To also verify that the file was built directly
by GitHub Actions from this repository:

```sh
gh attestation verify Tern-*.dmg --repo Liteykin/tern
gh attestation verify Tern-*.zip --repo Liteykin/tern
```
