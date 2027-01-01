set shell := ["bash", "-euo", "pipefail", "-c"]

# List available recipes.
[private]
default:
    @just --list

# Build release build/Tern.app.
build:
    swift run dev build

# Build, sign, and install Tern.app into /Applications.
install *args:
    swift run dev install {{ args }}

# Build, sign, install, and launch Tern.app.
run:
    swift run dev install --open

# Remove installed Tern.app.
uninstall *args:
    swift run dev uninstall {{ args }}

# Build a local drag-and-drop disk image in dist/.
dmg *args:
    swift run dev dmg {{ args }}

# Regenerate docs/images/icon.png from Sources/Tern/Resources/AppIcon.png.
icon:
    swift run dev icon

# Verify Xcode, Swift, signing identity, iCloud Drive, and Safari access.
doctor:
    swift run dev doctor

# Compile all targets, lint Swift strictly, and validate shell scripts.
check:
    swift run dev check
    sh -n scripts/install.sh

# Format all Swift source files.
format:
    swift run dev format

# Run all test suites, or pass specific suite names (e.g. `just test core services`).
test *suites:
    swift run dev test {{ suites }}

# Play a complete local auto-update rehearsal.
rehearse:
    swift run dev rehearse

# Run memory and CPU browsing benchmarks.
measure:
    swift run dev measure

# Print release notes for a version from CHANGELOG.md.
notes version:
    swift run --quiet dev notes {{ version }}

# Generate a new Ed25519 update signing key.
new-key file:
    swift run dev new-key {{ file }}

# Remove local build and distribution artifacts.
clean:
    rm -rf .build build dist
