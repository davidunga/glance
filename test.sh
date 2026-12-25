#!/usr/bin/env bash
# Run the tests. With only the Command Line Tools installed, swift can't find
# Testing.framework by itself, so point it there.
set -euo pipefail
cd "$(dirname "$0")"

flags=()
dev="$(xcode-select -p)"
if [ "${dev##*/}" = "CommandLineTools" ]; then
    lib="$dev/Library/Developer"
    flags=(-Xswiftc -F -Xswiftc "$lib/Frameworks"
           -Xlinker -F -Xlinker "$lib/Frameworks"
           -Xlinker -rpath -Xlinker "$lib/Frameworks"
           -Xlinker -rpath -Xlinker "$lib/usr/lib")
fi
# Its own build directory: these flags would otherwise invalidate the app's.
exec swift test --build-path .build/tests --only-use-versions-from-resolved-file \
    ${flags[@]+"${flags[@]}"} "$@"
