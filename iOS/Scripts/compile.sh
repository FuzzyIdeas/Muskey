#!/bin/bash
# Compiles the iPhone app for the simulator, to check that it builds, without installing or running it.
#
#   iOS/Scripts/compile.sh            the app and its tests (build-for-testing)
#   iOS/Scripts/compile.sh --store    MuskeyAppStore, the app compiled with APPSTORE
#
# Every compile of one checkout shares a build folder in /tmp, so a second compile builds only what changed. Only one
# build of Muskey runs at a time on a Mac: this script, test.sh and the install scripts wait for each other through a
# lock, since each build uses every core and two at once take longer than one after the other.
set -euo pipefail

IOS="$(cd "$(dirname "$0")/.." && pwd)"
cd "$IOS"

scheme=Muskey
action=build-for-testing
suffix=""
if [ "${1:-}" = --store ]; then
    scheme=MuskeyAppStore
    action=build
    suffix="-store"
fi
derived="/tmp/MuskeyiOSCompile-$(printf '%s' "$IOS" | shasum | cut -c1-8)$suffix"

xcodegen --use-cache --quiet
lock=/tmp/muskey-xcodebuild.lock
lockf -t 0 "$lock" true 2>/dev/null || echo "Waiting for another build of Muskey to finish (up to 15 minutes)"
start=$SECONDS
mkdir -p "$derived"
if lockf -t 900 "$lock" xcodebuild -project MuskeyiOS.xcodeproj -scheme "$scheme" -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO ARCHS=arm64 \
    COMPILER_INDEX_STORE_ENABLE=NO "$action" -quiet > "$derived/build.log" 2>&1; then
    echo "$scheme compiled in $((SECONDS - start)) s"
else
    grep -E 'error:' "$derived/build.log" | sort -u | head -40
    echo "$scheme failed to compile after $((SECONDS - start)) s: $derived/build.log" >&2
    exit 1
fi
