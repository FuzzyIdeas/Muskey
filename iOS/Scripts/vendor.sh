#!/bin/bash
# Fetches what the iPhone app's audio engine builds with into ../vendor when it is missing: Rubber Band at the commit
# that the Mac's Makefile uses, Essentia and LAME as static libraries for the iPhone and the iOS Simulator. It runs
# before every build of the app and returns at once when everything is there.
set -euo pipefail

# Xcode runs build scripts without Homebrew on the PATH.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VENDOR="${VENDOR:-$ROOT/vendor}"
RUBBERBAND_COMMIT=1d95888bec3ae0a17c0c4af791810d5a63f6bc35
LAME_VERSION=3.100
LAME_URL="https://downloads.sourceforge.net/project/lame/lame/$LAME_VERSION/lame-$LAME_VERSION.tar.gz"
LAME_SHA256=ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e

mkdir -p "$VENDOR"

if [ ! -f "$VENDOR/rubberband/single/RubberBandSingle.cpp" ]; then
    rm -rf "$VENDOR/rubberband"
    git init -q "$VENDOR/rubberband"
    git -C "$VENDOR/rubberband" fetch -q --depth 1 https://github.com/breakfastquay/rubberband.git "$RUBBERBAND_COMMIT"
    git -C "$VENDOR/rubberband" checkout -q FETCH_HEAD
fi

# Muskey for Apple TV builds only the engine, which needs nothing more than Rubber Band.
[ "${1:-}" = --rubberband ] && exit 0

# Eigen is header-only and comes from Homebrew, as for the Mac build.
if [ ! -e "$VENDOR/eigen3/Eigen" ]; then
    EIGEN="$(brew --prefix eigen 2>/dev/null)/include/eigen3"
    [ -d "$EIGEN" ] || { echo "error: Essentia needs Eigen: brew install eigen"; exit 1; }
    ln -sfn "$EIGEN" "$VENDOR/eigen3"
fi

VENDOR="$VENDOR" "$(dirname "$0")/build-essentia.sh"

# LAME writes the MP3 files of Share and Save in the Session screen. The release tarball is checked against the
# SHA-256 written here, then built into vendor/LAME.xcframework.
if [ ! -f "$VENDOR/lame/.version" ] || [ "$(cat "$VENDOR/lame/.version")" != "$LAME_VERSION" ]; then
    mkdir -p "$VENDOR/downloads"
    TARBALL="$VENDOR/downloads/lame-$LAME_VERSION.tar.gz"
    if [ ! -f "$TARBALL" ] || [ "$(shasum -a 256 "$TARBALL" | cut -d' ' -f1)" != "$LAME_SHA256" ]; then
        echo "Downloading $LAME_URL"
        curl -fsSL --retry 3 -o "$TARBALL.part" "$LAME_URL"
        GOT="$(shasum -a 256 "$TARBALL.part" | cut -d' ' -f1)"
        if [ "$GOT" != "$LAME_SHA256" ]; then
            rm -f "$TARBALL.part"
            echo "error: $LAME_URL has SHA-256 $GOT, expected $LAME_SHA256"
            exit 1
        fi
        mv "$TARBALL.part" "$TARBALL"
    fi
    rm -rf "$VENDOR/lame" "$VENDOR/LAME.xcframework"
    mkdir -p "$VENDOR/lame"
    tar -xzf "$TARBALL" -C "$VENDOR/lame" --strip-components 1
    echo "$LAME_VERSION" > "$VENDOR/lame/.version"
fi
VENDOR="$VENDOR" "$(dirname "$0")/build-lame.sh"

# CPython for iOS and yt-dlp, which read links on the iPhone while no Mac answers.
VENDOR="$VENDOR" "$(dirname "$0")/python-vendor.sh"
