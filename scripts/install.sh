#!/bin/sh
# Installs Tern, or brings it up to date:
#
#     curl -fsSL https://raw.githubusercontent.com/Liteykin/tern/main/scripts/install.sh | sh
#
# It puts `Tern.app` into `/Applications` (or `~/Applications` if `/Applications` is not writable).
# Two variables in the environment change that: `TERN_VERSION=0.2.0` selects a version, and
# `TERN_INSTALL_DIR` selects a folder. Flags (`--version`, `--to`, `--from-source`, `--open`) work
# too when running the script directly or via `sh -s -- --open`.
#
# Everything is in functions, and the last line calls them. So nothing happens if the download of
# this file is cut off.

set -eu

PROJECT=https://github.com/Liteykin/tern
RELEASES=${TERN_RELEASES:-$PROJECT/releases}

fail() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: install.sh [options]

Options:
  --version <ver>   Install a specific release version (e.g. 0.2.0)
  --from-source     Build and install locally with Xcode and Swift
  --to <dir>        Destination folder (default: /Applications, or ~/Applications)
  --open            Launch Tern after installation
  -h, --help        Show this help
EOF
}

# Downloads a file. Returns 1 if there is none at this address.
download() {
    case $1 in http://127.0.0.1:*) allowed="=http" ;; *) allowed="=https" ;; esac
    # `~/.curlrc` may set a proxy, but not switch off TLS verification.
    if status=$(curl --no-insecure --no-include --proto "$allowed" --connect-timeout 20 --speed-limit 1 --speed-time 30 \
        --retry 3 --retry-max-time 60 -fsSL -w '%{http_code}' -o "$2" "$1" 2>"$temporary/problem") &&
        [ "$status" = 200 ]; then
        return 0
    fi
    [ "$status" = 404 ] || fail "can't download $1
$(head -n 1 "$temporary/problem")"
    return 1
}

checksum() {
    if command -v shasum >/dev/null; then
        shasum -a 256 <"$1" | cut -d ' ' -f 1
    elif command -v sha256sum >/dev/null; then
        sha256sum <"$1" | cut -d ' ' -f 1
    else
        fail "can't check the download, because neither \`shasum\` nor \`sha256sum\` is here."
    fi
}

install_from_source() {
    command -v swift >/dev/null || fail "Xcode and Swift are required to build Tern from source."
    if [ -f "Package.swift" ] && [ -d "Sources/dev" ]; then
        if [ "$open_after" = 1 ]; then
            swift run dev install --to "$folder" --open
        else
            swift run dev install --to "$folder"
        fi
        return
    fi
    command -v git >/dev/null || fail "\`git\` is missing; install Xcode Command Line Tools first."
    echo "Cloning $PROJECT.git..."
    git clone --depth 1 "$PROJECT.git" "$temporary/tern"
    cd "$temporary/tern"
    if [ "$open_after" = 1 ]; then
        swift run dev install --to "$folder" --open
    else
        swift run dev install --to "$folder"
    fi
}

no_release() {
    if [ -n "$wanted" ]; then
        fail "there is no Tern $wanted. All versions are at $PROJECT/releases"
    fi
    if command -v swift >/dev/null; then
        echo "No GitHub release is published yet. Building and installing from source..."
        install_from_source
        exit 0
    fi
    fail "there is no release of Tern yet. With Xcode 27, you can build it yourself:

    git clone $PROJECT
    cd tern
    swift run dev install --open"
}

main() {
    [ "$(uname -s)" = Darwin ] || fail "Tern runs on macOS 14 or later."

    folder=${TERN_INSTALL_DIR:-/Applications}
    wanted=${TERN_VERSION:-}
    from_source=0
    open_after=0

    while [ $# -gt 0 ]; do
        case "$1" in
            --version)
                [ $# -ge 2 ] || fail "missing version after --version"
                wanted=$2
                shift 2
                ;;
            --to)
                [ $# -ge 2 ] || fail "missing folder after --to"
                folder=$2
                shift 2
                ;;
            --from-source)
                from_source=1
                shift
                ;;
            --open)
                open_after=1
                shift
                ;;
            -h | --help)
                usage
                return
                ;;
            *) fail "unknown option: $1" ;;
        esac
    done

    wanted=${wanted#v}
    case $wanted in *[!0-9A-Za-z.+-]*) fail "\`$wanted\` is no version. All versions are at $PROJECT/releases" ;; esac

    if [ ! -w "$folder" ]; then
        folder=${HOME:?"has to be set, or TERN_INSTALL_DIR"}/Applications
        mkdir -p "$folder" || fail "can't make the folder $folder"
    fi

    temporary=$(mktemp -d) || fail "can't make a temporary folder"
    staged=''
    trap 'rm -rf "$temporary" ${staged:+"$staged"}' EXIT
    trap 'exit 1' HUP INT TERM

    if [ "$from_source" = 1 ]; then
        install_from_source
        return
    fi

    for tool in curl ditto; do
        command -v "$tool" >/dev/null || fail "\`$tool\` is missing."
    done

    # The list of checksums also says which version is the latest, without hitting GitHub API limits.
    if [ -n "$wanted" ]; then from=$RELEASES/download/v$wanted; else from=$RELEASES/latest/download; fi
    download "$from/SHA256SUMS" "$temporary/sums" || no_release

    expected='' archive=''
    while read -r sum name; do
        case $name in Tern-[0-9]*.zip) expected=$sum archive=$name ;; esac
    done <"$temporary/sums"
    [ -n "$archive" ] || fail "this release has no Tern archive."
    version=${archive#Tern-}
    version=${version%.zip}

    echo "Downloading Tern $version"
    download "$RELEASES/download/v$version/$archive" "$temporary/$archive" || fail "$archive is missing in the release."
    found=$(checksum "$temporary/$archive")
    if [ "$found" != "$expected" ]; then
        fail "the download is damaged, so nothing was installed. Its SHA-256 is
    $found
and should be
    $expected"
    fi

    ditto -x -k "$temporary/$archive" "$temporary/unpacked" || fail "can't unpack the download"
    [ -d "$temporary/unpacked/Tern.app" ] || fail "the archive does not contain Tern.app"

    if ! codesign --verify --deep --strict "$temporary/unpacked/Tern.app" >/dev/null 2>&1; then
        fail "the app signature is invalid, so nothing was installed."
    fi

    # Quit running Tern cleanly before swapping the app bundle.
    if pgrep -x Tern >/dev/null 2>&1; then
        osascript -e 'tell application "Tern" to quit' >/dev/null 2>&1 || true
        sleep 1
    fi

    folder=$(cd "$folder" && pwd)
    staged=$folder/.Tern-install-$$.app
    ditto "$temporary/unpacked/Tern.app" "$staged" || fail "can't write into $folder"
    rm -rf "$folder/Tern.app"
    mv "$staged" "$folder/Tern.app" || fail "can't install into $folder/Tern.app"
    staged=''

    echo "Installed Tern $version to $folder/Tern.app"
    if [ "$open_after" = 1 ]; then
        open "$folder/Tern.app"
    fi
}

main "$@"
