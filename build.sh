#!/usr/bin/env bash
# Build Glance as a sandboxed macOS .app bundle.
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${CONFIG:-release}"
APP="Glance.app"

# ---------------------------------------------------------------------------
# 1. Check the vendored syntax-highlighting files (highlight.js 11.9.0)
# ---------------------------------------------------------------------------
RES="Sources/glance/Resources"
if ! (cd "$RES" && shasum -a 256 --quiet --strict -c SHA256SUMS); then
    echo "error: $RES doesn't match SHA256SUMS." >&2
    echo "       restore it with: git checkout -- $RES" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# 2. Render the app icon (regenerate when the script changes)
# ---------------------------------------------------------------------------
if [ ! -f AppIcon.icns ] || [ tools/make_icon.swift -nt AppIcon.icns ]; then
    echo "→ rendering AppIcon.icns"
    swift tools/make_icon.swift glance.iconset
    iconutil -c icns glance.iconset -o AppIcon.icns
    rm -rf glance.iconset
fi

# ---------------------------------------------------------------------------
# 3. Compile
# ---------------------------------------------------------------------------
echo "→ swift build -c $CONFIG"
swift build -c "$CONFIG" --only-use-versions-from-resolved-file

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN="$BIN_DIR/glance"

# ---------------------------------------------------------------------------
# 4. Assemble the .app bundle
# ---------------------------------------------------------------------------
echo "→ assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources/bin"

cp "$BIN"                              "$APP/Contents/MacOS/glance"
cp Info.plist                          "$APP/Contents/Info.plist"
cp AppIcon.icns                        "$APP/Contents/Resources/AppIcon.icns"
install -m 755 cli/glance              "$APP/Contents/Resources/bin/glance"
cp "$RES/highlight.js-LICENSE.txt"     "$APP/Contents/Resources/"
cp "$RES/highlight.min.js"             "$APP/Contents/Resources/"
cp "$RES/atom-one-light.min.css"       "$APP/Contents/Resources/"
cp "$RES/atom-one-dark.min.css"        "$APP/Contents/Resources/"

# ---------------------------------------------------------------------------
# 5. Sign with sandbox entitlements
#    Ad-hoc signing (`-`) is fine for local use; for the App Store replace
#    with your Developer ID and add `--options runtime`.
# ---------------------------------------------------------------------------
echo "→ codesigning with sandbox entitlements"
codesign --force --deep --sign - \
    --entitlements glance.entitlements \
    "$APP" >/dev/null

codesign --verify --deep --strict "$APP"
echo "  ✓ signature valid"

echo "✓ built ./$APP"
echo "  open ./$APP                 # launch"
echo "  open -a ./$APP file.md      # open a file"
