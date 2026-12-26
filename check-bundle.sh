#!/bin/bash
# Read-only macOS bundle checks. Run via bash. Does not install or launch.
set -euo pipefail
[[ "$(/usr/bin/uname -s)" == Darwin ]] || { echo 'Run on macOS.' >&2; exit 2; }
[[ $# == 1 || ( $# == 2 && "$2" == "--release" ) ]] || { echo 'Usage: bash check-bundle.sh /path/to/Vu.app [--release]' >&2; exit 2; }
bundle="${1%/}"
name='Vu'
expected_id='local.glance'
plist="$bundle/Contents/Info.plist"
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
read_key() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
[[ "${bundle##*/}" == "$name.app" ]] || fail "Unexpected app name"
[[ -f "$plist" ]] || fail "Missing Info.plist"
/usr/bin/plutil -lint "$plist"
for field in CFBundleName CFBundleDisplayName; do
  [[ "$(read_key "$field")" == "$name" ]] || fail "$field"
done
[[ "$(read_key CFBundleIdentifier)" == "$expected_id" ]] || fail 'Bundle ID changed. Review the approved migration and adjust this test if intentional.'
[[ "$(read_key CFBundleExecutable)" == 'vu' ]] || fail 'CFBundleExecutable'
exe="$bundle/Contents/MacOS/vu"
[[ -x "$exe" ]] || fail "Missing executable"
icon="$(read_key CFBundleIconFile)"
[[ "${icon%.icns}" == "$name" ]] || fail 'CFBundleIconFile'
icns="$bundle/Contents/Resources/$name.icns"
[[ -s "$icns" ]] || fail 'Missing icon'
tmpdir="$(/usr/bin/mktemp -d)"
trap '/bin/rm -rf "$tmpdir"' EXIT
/usr/bin/iconutil -c iconset "$icns" -o "$tmpdir/$name.iconset"
for pt in 16 32 128 256 512; do
  for suffix in '' '@2x'; do
    [[ -s "$tmpdir/$name.iconset/icon_${pt}x${pt}${suffix}.png" ]] || fail "Missing ${pt}pt ${suffix} slot"
  done
done
[[ "$(read_key CFBundleDocumentTypes:0:CFBundleTypeRole)" == 'Viewer' ]] || fail 'First document role'
echo "Version $(read_key CFBundleShortVersionString) build $(read_key CFBundleVersion)"
/usr/bin/lipo -archs "$exe"
for res in highlight.min.js atom-one-light.min.css atom-one-dark.min.css; do
  [[ -s "$bundle/Contents/Resources/$res" ]] || fail "Missing $res"
done
/usr/bin/codesign --display --entitlements - --xml "$bundle" > "$tmpdir/policy.plist"
policy="$(/usr/bin/plutil -convert xml1 -o - "$tmpdir/policy.plist")"
[[ -n "$policy" ]] || fail 'Missing entitlements'
[[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$tmpdir/policy.plist")" == true ]] || fail 'Review sandbox entitlement'
[[ "$policy" != *com.apple.security.temporary-exception.files.absolute-path* ]] || fail 'Review absolute-path exceptions'

/usr/bin/codesign --verify --deep --strict --verbose=2 "$bundle"
if [[ "${2:-}" == --release ]]; then
  /usr/bin/codesign -dv --verbose=4 "$bundle"
  /usr/bin/xcrun stapler validate "$bundle"
  /usr/sbin/spctl --assess --type execute --verbose=4 "$bundle"
fi
echo 'Bundle checks passed. Complete the manual checks in ACCEPTANCE.md.'
