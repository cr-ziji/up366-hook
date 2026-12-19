#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Inject Up366Hook into an app that is already installed on the iOS Simulator.
#
# Unlike the device flow there is no decryption (simulator binaries carry no
# FairPlay DRM) and no strict code-signing requirement, so this is the fastest
# way to validate the hook end-to-end.  You still need the *simulator* build of
# the dylib because the device binary targets a different Mach-O platform.
#
#   ./simulator_install.sh com.example.MyApp
#
# The app must be running an arm64 simulator slice (Apple Silicon Macs) for the
# default build to load.  Use DEVICE=<udid> to target a non-booted simulator.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$ROOT/ipapatch/tools"
BUILD="$ROOT/build"
SIM_DYLIB="$BUILD/Up366Hook.sim.dylib"
DYLIB_NAME="Up366Hook.dylib"
DYLIB_INSTALL_NAME="@executable_path/Frameworks/${DYLIB_NAME}"

BUNDLE_ID="${1:-}"
DEVICE="${DEVICE:-booted}"
RESIGN="${RESIGN:-1}"      # 1 -> ad-hoc re-sign the bundle after patching

usage() {
    cat <<'EOF'
用法:
  simulator_install.sh <bundleId>

把 Up366Hook 注入到已安装于模拟器的 App，并重启它。

环境变量:
  DEVICE   模拟器标识，默认 booted(当前已启动的模拟器)
  RESIGN   1(默认) 表示注入后对 .app 做 ad-hoc 重签
  MIN_IOS  传给 build.sh 的最低系统版本，默认 14.0
EOF
}

die() { echo "error: $*" >&2; exit 1; }
info() { echo "==> $*"; }

[[ $# -ge 1 && ("$1" == "-h" || "$1" == "--help") ]] && { usage; exit 0; }
[[ $# -eq 1 ]] || { usage; exit 2; }

command -v xcrun >/dev/null 2>&1 || die "xcrun not found (install Xcode)"

# ------------------------------------------------------------------ build the dylib

if [[ ! -f "$SIM_DYLIB" ]]; then
    info "building the simulator dylib ..."
    (cd "$ROOT" && PLATFORM=simulator ./build.sh)
fi
[[ -f "$SIM_DYLIB" ]] || die "simulator dylib missing: $SIM_DYLIB"

# ------------------------------------------------------------------ locate the app

APP="$(xcrun simctl get_app_container "$DEVICE" "$BUNDLE_ID" app 2>/dev/null || true)"
if [[ -z "$APP" || ! -d "$APP" ]]; then
    die "app not found in simulator '$DEVICE'.  Install it first, then retry."
fi

PLIST="$APP/Info.plist"
EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST" 2>/dev/null || true)"
[[ -n "$EXEC_NAME" ]] || die "CFBundleExecutable missing from Info.plist"
EXEC="$APP/$EXEC_NAME"
[[ -f "$EXEC" ]] || die "main executable not found: $EXEC"

info "app:        $APP"
info "executable: $EXEC_NAME"

# ------------------------------------------------------------------ patch

FRAMEWORKS="$APP/Frameworks"
mkdir -p "$FRAMEWORKS"
info "copying simulator dylib into Frameworks/"
cp "$SIM_DYLIB" "$FRAMEWORKS/$DYLIB_NAME"

info "injecting $DYLIB_INSTALL_NAME"
python3 "$TOOLS/inject_dylib.py" "$EXEC" "$DYLIB_INSTALL_NAME"

if [[ "$RESIGN" == 1 ]] && command -v codesign >/dev/null 2>&1; then
    info "ad-hoc re-signing (simulator is lenient, but this keeps things tidy)"
    codesign --force --sign - "$FRAMEWORKS/$DYLIB_NAME" 2>/dev/null || true
    codesign --force --sign - "$APP" 2>/dev/null || true
fi

# ------------------------------------------------------------------ relaunch

info "relaunching $BUNDLE_ID"
xcrun simctl terminate "$DEVICE" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl launch "$DEVICE" "$BUNDLE_ID" || true

info "done.  Watch the console with: xcrun simctl spawn \"$DEVICE\" log stream --predicate 'processImagePath endswith \"$EXEC_NAME\"'"
