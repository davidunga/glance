#!/usr/bin/env bash
# Link the `vu` command to the installed app. Only ever creates, updates or
# removes symlinks that point into Vu.app (or, with --glance-alias, the old
# link into Glance.app); anything else in the way is left alone.
set -euo pipefail

APP="/Applications/Vu.app"
BIN_DIR="$HOME/.local/bin"
LEGACY_TARGET="/Applications/Glance.app/Contents/MacOS/glance"
alias_too=false
uninstall=false

usage() {
    echo "usage: install-cli.sh [--app <Vu.app>] [--bin-dir <dir>] [--glance-alias] [--uninstall]"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --app)          APP="${2:?--app needs a path}"; shift ;;
        --bin-dir)      BIN_DIR="${2:?--bin-dir needs a path}"; shift ;;
        --glance-alias) alias_too=true ;;
        --uninstall)    uninstall=true ;;
        -h|--help)      usage; exit 0 ;;
        *)              usage >&2; exit 2 ;;
    esac
    shift
done

TARGET="${APP%/}/Contents/Resources/bin/vu"

if $uninstall; then
    for name in vu glance; do
        link="$BIN_DIR/$name"
        if [ -L "$link" ] && [ "$(readlink "$link")" = "$TARGET" ]; then
            rm "$link"
            echo "removed $link"
        fi
    done
    exit 0
fi

if [ ! -x "$TARGET" ]; then
    echo "error: $TARGET not found. Install Vu.app first, or pass --app." >&2
    exit 1
fi

# link <name> [<other target that may be replaced>]
link() {
    local path="$BIN_DIR/$1" current=""
    if [ -L "$path" ]; then current="$(readlink "$path")"; fi
    if [ -e "$path" ] || [ -L "$path" ]; then
        if [ -z "$current" ] || { [ "$current" != "$TARGET" ] && [ "$current" != "${2:-$TARGET}" ]; }; then
            echo "error: $path already exists and isn't ours${current:+ (-> $current)}; left alone." >&2
            return 1
        fi
        rm "$path"
    fi
    ln -s "$TARGET" "$path"
    echo "ok: $path -> $TARGET"
}

mkdir -p "$BIN_DIR"
if [ ! -w "$BIN_DIR" ]; then
    echo "error: $BIN_DIR isn't writable; choose another with --bin-dir." >&2
    exit 1
fi

link vu
if $alias_too; then link glance "$LEGACY_TARGET"; fi

case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *)
        echo "note: $BIN_DIR is not on your PATH. Add this to ~/.zshrc:"
        echo "        export PATH=\"$BIN_DIR:\$PATH\"" ;;
esac
