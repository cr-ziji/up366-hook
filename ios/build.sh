#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds Up366Hook.dylib.  No Theos, no Xcode project: just the iPhone SDKs that
# ship with Xcode.
#
#   PLATFORM=device     build for a (decrypted) device IPA  -> build/Up366Hook.dylib
#   PLATFORM=simulator  build for the iOS Simulator         -> build/Up366Hook.sim.dylib
#
# Device and simulator binaries use different Mach-O platforms, so one cannot be
# loaded by the other.  The simulator build is handy for validating the hook on a
# local test app without a jailbreak or code signing.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$ROOT/Up366Hook"
BUILD="$ROOT/build"
MIN_IOS="${MIN_IOS:-14.0}"
ARCH="${ARCH:-arm64}"
PLATFORM="${PLATFORM:-device}"

if ! command -v xcrun >/dev/null 2>&1; then
    echo "error: xcrun not found; install Xcode and select it with xcode-select" >&2
    exit 1
fi

case "$PLATFORM" in
    device)
        SDK_NAME="iphoneos"
        OUT="$BUILD/Up366Hook.dylib"
        VERSION_MIN_FLAG="-miphoneos-version-min"
        ;;
    simulator)
        SDK_NAME="iphonesimulator"
        OUT="$BUILD/Up366Hook.sim.dylib"
        VERSION_MIN_FLAG="-mios-simulator-version-min"
        ;;
    *)
        echo "error: unknown PLATFORM '$PLATFORM' (want device or simulator)" >&2
        exit 1
        ;;
esac

SDK="$(xcrun --sdk "$SDK_NAME" --show-sdk-path)"
if [[ ! -d "$SDK" ]]; then
    echo "error: $SDK_NAME SDK not found (xcrun --sdk $SDK_NAME --show-sdk-path)" >&2
    exit 1
fi

mkdir -p "$BUILD"

SOURCES=(
    "$SRC/UP366Swizzle.m"
    "$SRC/UP366Fishhook.m"
    "$SRC/UP366Config.m"
    "$SRC/UP366Log.m"
    "$SRC/UP366LogFile.m"
    "$SRC/UP366Proxy.m"
    "$SRC/UP366Storage.m"
    "$SRC/UP366Trust.m"
    "$SRC/UP366Timeout.m"
    "$SRC/UP366WebView.m"
    "$SRC/UP366UI.m"
    "$SRC/UP366Entry.m"
    "$SRC/UP366Diagnose.m"
)

echo "sdk:      $SDK_NAME"
echo "target:   $ARCH, iOS >= $MIN_IOS"
echo "output:   $OUT"

xcrun --sdk "$SDK_NAME" clang \
    -arch "$ARCH" \
    "$VERSION_MIN_FLAG=$MIN_IOS" \
    -isysroot "$SDK" \
    -fobjc-arc \
    -fmodules \
    -O2 \
    -g \
    -Wall \
    -Wno-deprecated-declarations \
    -Wno-unused-parameter \
    -dynamiclib \
    -install_name "@executable_path/Frameworks/Up366Hook.dylib" \
    -o "$OUT" \
    "${SOURCES[@]}" \
    -framework Foundation \
    -framework UIKit \
    -framework WebKit \
    -framework Security \
    -framework Network

echo
echo "built: $OUT"
lipo -info "$OUT"
