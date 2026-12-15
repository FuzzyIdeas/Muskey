#!/bin/bash
# Builds LAME's encoder as a static library for the iPhone and the iOS Simulator (arm64 both), from the source that
# vendor.sh fetched into vendor/lame, and packs both into vendor/LAME.xcframework with lame.h. Share and Save in the
# Session screen write MP3 with it.
#
# LAME is LGPL 2. The app's whole source is public, so anyone can build it again against another LAME. Only the
# encoder is built: the decoder would need mpglib, and the app never reads MP3 through LAME.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VENDOR="${VENDOR:-$ROOT/vendor}"
SOURCE="$VENDOR/lame"
OUT="$VENDOR/lame-ios"
XCFRAMEWORK="$VENDOR/LAME.xcframework"
MINIMUM=27.0

if [ -d "$XCFRAMEWORK" ] && [ "${1:-}" != "--force" ]; then exit 0; fi
[ -f "$SOURCE/configure" ] || { echo "error: LAME's source is missing from $SOURCE, run vendor.sh"; exit 1; }

build() {
    local sdk="$1" target="$2" name="$3"
    local sysroot clang
    sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    clang="$(xcrun --sdk "$sdk" -f clang)"
    echo "lame: building for $name"
    rm -rf "$OUT/$name"
    mkdir -p "$OUT/$name/build"
    (
        cd "$OUT/$name/build"
        # The target and the SDK go in CC rather than CFLAGS: configure runs the preprocessor alone for its header
        # checks, without CFLAGS, and without the SDK it finds no standard headers and builds LAME's fallbacks for
        # them, which don't compile.
        "$SOURCE/configure" --host=aarch64-apple-darwin --prefix="$OUT/$name" --disable-shared --enable-static \
            --disable-frontend --disable-decoder --disable-dependency-tracking \
            CC="$clang -target $target -isysroot $sysroot" CFLAGS="-O2 -w" >"$OUT/$name.configure.log" 2>&1 \
            || { tail -30 "$OUT/$name.configure.log"; exit 1; }
        make -j8 >"$OUT/$name.build.log" 2>&1 || { tail -30 "$OUT/$name.build.log"; exit 1; }
        make install >>"$OUT/$name.build.log" 2>&1 || { tail -30 "$OUT/$name.build.log"; exit 1; }
    )
}

build iphoneos "arm64-apple-ios$MINIMUM" iphoneos
build iphonesimulator "arm64-apple-ios$MINIMUM-simulator" iphonesimulator

rm -rf "$XCFRAMEWORK"
xcodebuild -create-xcframework \
    -library "$OUT/iphoneos/lib/libmp3lame.a" -headers "$OUT/iphoneos/include" \
    -library "$OUT/iphonesimulator/lib/libmp3lame.a" -headers "$OUT/iphonesimulator/include" \
    -output "$XCFRAMEWORK" >/dev/null
echo "lame: $XCFRAMEWORK"
