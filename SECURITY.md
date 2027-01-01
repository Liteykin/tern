# Security Policy

## Reporting a Vulnerability

Do not open public GitHub issues for security vulnerabilities. Report them privately via [GitHub Security Advisories](https://github.com/Liteykin/tern/security/advisories/new).

Include reproduction steps, affected macOS and Tern versions, and any proof-of-concept details.

## Security Model

- **Zero external dependencies:** Tern links only Apple's system frameworks (`WebKit`, `Security`, `CryptoKit`, `AuthenticationServices`, `LocalAuthentication`, `AppKit`, `SwiftUI`).
- **Signed auto-updates:** Release manifests (`update.json`) are signed with Ed25519 (`Curve25519`). Every downloaded archive is verified against its signed SHA-256 digest, bundle identifier, semantic version, and Apple code signature before atomic swap.
- **Release provenance:** GitHub releases publish `SHA256SUMS` and SLSA build provenance attestations (`actions/attest`). Verify downloads with `gh attestation verify Tern-*.dmg --repo Liteykin/tern`.
- **Password storage & iCloud sync:**
  - Local credentials are stored in the macOS Keychain behind Touch ID / device owner authentication (`LAContext`).
  - When signed with an Apple provisioning profile carrying `keychain-access-groups`, synced passwords use Apple's native Data Protection / iCloud Keychain (`kSecAttrSynchronizable`).
  - Without that entitlement, iCloud password sync encrypts logins end-to-end with **AES-256-GCM** (authenticated associated data `tern.passwords.v1`) and a 256-bit key stored in the Mac's Keychain or derived via **PBKDF2-HMAC-SHA256 (600,000 iterations)** before writing `passwords.vault` to iCloud Drive. Plaintext passwords are never written to iCloud Drive.
- **Script isolation:** Autofill and password capture run in WebKit's isolated `.defaultClient` content world, unreachable by page scripts. Autofill refuses to run on tabs scripted by MCP assistants until reloaded.
