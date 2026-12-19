#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# ipaPatch for the decrypted Tianxuewang IPA:
#   1. inject Up366Hook.dylib into the app's main executable,
#   2. re-sign the app (ldid or codesign),
#   3. repackage as an installable IPA.
#
# Prerequisite: a *decrypted* IPA (砸壳产物).  See ../README.md for how to dump
# the app from a jailbroken device (frida-ios-dump / bagbak / ipatool).
#
# The dylib is built on demand with ../build.sh; inject_dylib.py (tools/) writes
# the LC_LOAD_DYLIB command into the existing Mach-O header padding and therefore
# needs the decrypted binary to still have that padding (apps built with Xcode do).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$ROOT/ipapatch/tools"
BUILD="$ROOT/build"
DYLIB="$BUILD/Up366Hook.dylib"
DYLIB_NAME="Up366Hook.dylib"
DYLIB_INSTALL_NAME="@executable_path/Frameworks/${DYLIB_NAME}"

# ---- tunables (environment) ----
# auto: prefer ldid when present, otherwise codesign (requires SIGN_IDENTITY).
SIGN_METHOD="${SIGN_METHOD:-auto}"     # auto | ldid | codesign | none
SIGN_IDENTITY="${SIGN_IDENTITY:-}"     # e.g. "Apple Development: x@y.com (TEAMID)"
LOAD_WEAK="${LOAD_WEAK:-0}"            # 1 -> LC_LOAD_WEAK_DYLIB (missing dylib won't abort)
INSTALL="${INSTALL:-0}"                # 1 -> install to a connected device afterwards
KEEP_WORKDIR="${KEEP_WORKDIR:-0}"      # 1 -> keep the extracted Payload/ for inspection

APP_BUNDLE_ID="com.up366.mobile"       # used only to locate the app when unambiguous

usage() {
    cat <<'EOF'
用法:
  patch_ipa.sh <输入.ipa|输入.app> [输出.ipa]

输入必须是已砸壳(解密)的 IPA 或 .app。缺省输出为
<输入目录>/<app>-Up366Hook.ipa。

环境变量:
  SIGN_METHOD     auto(默认) | ldid | codesign | none
  SIGN_IDENTITY   codesign 签名身份，例如 "Apple Development: x@y.com (TEAMID)"
  LOAD_WEAK       1 表示用 LC_LOAD_WEAK_DYLIB(缺 dylib 不崩溃)
  INSTALL         1 表示签名后立即安装到已连接设备(需要 ideviceinstaller)
  KEEP_WORKDIR    1 表示保留解包出的 Payload 目录

示例:
  # 越狱设备 + ldid 假签
  SIGN_METHOD=ldid ./patch_ipa.sh tianxue_decrypted.ipa

  # 开发者证书真签 + 安装
  SIGN_IDENTITY="Apple Development: you@example.com (ABCDE12345)" \
  INSTALL=1 ./patch_ipa.sh tianxue_decrypted.ipa
EOF
}

die() { echo "error: $*" >&2; exit 1; }
info() { echo "==> $*"; }

# ------------------------------------------------------------------ argument parsing

if [[ $# -ge 1 && ("$1" == "-h" || "$1" == "--help") ]]; then
    usage
    exit 0
fi

if [[ $# -lt 1 || $# -gt 2 ]]; then
    usage
    exit 2
fi
INPUT="$1"
[[ -e "$INPUT" ]] || die "input not found: $INPUT"

INPUT_ABS="$(cd "$(dirname "$INPUT")" && pwd)/$(basename "$INPUT")"
if [[ $# -eq 2 ]]; then
    OUTPUT="$2"
else
    OUTPUT="$(dirname "$INPUT_ABS")/$(basename "$INPUT_ABS" | sed -E 's/\.(ipa|app)$//')-Up366Hook.ipa"
fi

# ------------------------------------------------------------------ tool checks

have() { command -v "$1" >/dev/null 2>&1; }

command -v xcrun >/dev/null 2>&1 || die "xcrun not found (install Xcode)"
command -v python3 >/dev/null 2>&1 || die "python3 not found"

if [[ "$SIGN_METHOD" == "auto" ]]; then
    if have ldid; then
        SIGN_METHOD="ldid"
    elif [[ -n "$SIGN_IDENTITY" ]]; then
        SIGN_METHOD="codesign"
    else
        die "no signer: install ldid (jailbroken) or set SIGN_IDENTITY for codesign"
    fi
fi

case "$SIGN_METHOD" in
    ldid)      have ldid || die "ldid not found on PATH" ;;
    codesign)  have codesign || die "codesign not found"; [[ -n "$SIGN_IDENTITY" ]] || \
                   die "SIGN_IDENTITY is required for codesign" ;;
    none)      info "skipping signing (SIGN_METHOD=none)" ;;
    *)         die "unknown SIGN_METHOD: $SIGN_METHOD" ;;
esac

# ------------------------------------------------------------------ build the dylib

if [[ ! -f "$DYLIB" ]]; then
    info "building $DYLIB ..."
    (cd "$ROOT" && ./build.sh)
fi
[[ -f "$DYLIB" ]] || die "dylib missing after build: $DYLIB"

# ------------------------------------------------------------------ extract input

WORK="$(mktemp -d)"
trap '[[ "$KEEP_WORKDIR" == 1 ]] || rm -rf "$WORK"' EXIT

case "$INPUT_ABS" in
    *.ipa)
        info "unzipping $INPUT_ABS"
        (cd "$WORK" && unzip -q "$INPUT_ABS")
        PAYLOAD_DIR="$WORK/Payload"
        ;;
    *.app)
        info "using app bundle directly: $INPUT_ABS"
        PAYLOAD_DIR="$WORK/Payload"
        mkdir -p "$PAYLOAD_DIR"
        cp -R "$INPUT_ABS" "$PAYLOAD_DIR/"
        ;;
    *)
        die "input must be an .ipa or .app"
        ;;
esac

[[ -d "$PAYLOAD_DIR" ]] || die "no Payload/ directory found in the archive"

APP="$(find "$PAYLOAD_DIR" -maxdepth 1 -name '*.app' -type d | head -n1)"
[[ -n "$APP" ]] || die "no .app bundle found under Payload/"

# ------------------------------------------------------------------ locate executable

PLIST="$APP/Info.plist"
[[ -f "$PLIST" ]] || die "missing Info.plist: $PLIST"
EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST" 2>/dev/null)"
[[ -n "$EXEC_NAME" ]] || die "CFBundleExecutable missing from Info.plist"
EXEC="$APP/$EXEC_NAME"
[[ -f "$EXEC" ]] || die "main executable not found: $EXEC"

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST" 2>/dev/null || true)"
info "app:        $(basename "$APP")"
info "executable: $EXEC_NAME"
info "bundle id:  ${BUNDLE_ID:-<unknown>}"

# ------------------------------------------------------------------ inject the dylib

FRAMEWORKS="$APP/Frameworks"
mkdir -p "$FRAMEWORKS"
info "copying dylib into Frameworks/"
cp "$DYLIB" "$FRAMEWORKS/$DYLIB_NAME"

info "injecting $DYLIB_INSTALL_NAME into $EXEC_NAME"
if [[ "$LOAD_WEAK" == 1 ]]; then
    python3 "$TOOLS/inject_dylib.py" --weak "$EXEC" "$DYLIB_INSTALL_NAME"
else
    python3 "$TOOLS/inject_dylib.py" "$EXEC" "$DYLIB_INSTALL_NAME"
fi

# ------------------------------------------------------------------ re-sign

sign_codesign() {
    local target="$1"
    local entitlements="${2:-}"
    local args=(--force --sign "$SIGN_IDENTITY")
    [[ -n "$entitlements" ]] && args+=(--entitlements "$entitlements")
    codesign "${args[@]}" "$target"
}

sign_ldid() {
    local target="$1"
    local entitlements="${2:-}"
    if [[ -n "$entitlements" && -s "$entitlements" ]]; then
        ldid -S"$entitlements" "$target"
    else
        ldid -S "$target"
    fi
}

sign_one() {
    local target="$1" entitlements="$2"
    case "$SIGN_METHOD" in
        ldid)      sign_ldid "$target" "$entitlements" ;;
        codesign)  sign_codesign "$target" "$entitlements" ;;
        none)      : ;;
    esac
}

if [[ "$SIGN_METHOD" != "none" ]]; then
    ENTITLEMENTS="$WORK/entitlements.plist"

    case "$SIGN_METHOD" in
        ldid)
            # Preserve the entitlements the app was originally signed with.
            ldid -e "$EXEC" > "$ENTITLEMENTS" 2>/dev/null || true
            ;;
        codesign)
            codesign -d --entitlements :- "$EXEC" > "$ENTITLEMENTS" 2>/dev/null || true
            ;;
    esac
    [[ -s "$ENTITLEMENTS" ]] || info "no entitlements recovered; signing without them"

    # Sign nested code first (dylibs, frameworks, plugins), then the app itself.
    info "signing nested code ($SIGN_METHOD)"
    for fw in "$FRAMEWORKS"/*; do
        [[ -e "$fw" ]] || continue
        if [[ "$fw" == *.framework ]]; then
            if [[ "$SIGN_METHOD" == "codesign" ]]; then
                sign_one "$fw" ""
            else
                # ldid signs Mach-O files, not bundle directories.
                fwbin="$fw/$(basename "$fw" .framework)"
                [[ -f "$fwbin" ]] && sign_one "$fwbin" ""
            fi
        elif [[ -f "$fw" ]] && file "$fw" | grep -q 'Mach-O'; then
            sign_one "$fw" ""
        fi
    done

    # App extensions, if any.
    if [[ -d "$APP/PlugIns" ]]; then
        for plugin in "$APP/PlugIns"/*.appex; do
            [[ -d "$plugin" ]] || continue
            sign_one "$plugin" ""
        done
    fi

    info "signing the app bundle"
    sign_one "$APP" "$ENTITLEMENTS"

    if [[ "$SIGN_METHOD" == "codesign" ]]; then
        codesign --verify --deep --strict "$APP" 2>/dev/null \
            && info "codesign verify: ok" \
            || info "codesign verify: warnings (deep verify is strict on decrypted apps)"
    fi
fi

# ------------------------------------------------------------------ repackage

info "repackaging -> $OUTPUT"
OUT_DIR="$(dirname "$OUTPUT")"
mkdir -p "$OUT_DIR"
TMP_IPA="$WORK/out.ipa"
(cd "$WORK" && zip -qr "$TMP_IPA" Payload)
mv "$TMP_IPA" "$OUTPUT"
info "done: $OUTPUT"

# ------------------------------------------------------------------ install

if [[ "$INSTALL" == 1 ]]; then
    if have ideviceinstaller; then
        info "installing to device"
        ideviceinstaller -i "$OUTPUT"
    elif have ios-deploy; then
        info "installing to device (ios-deploy)"
        ios-deploy --bundle "$OUTPUT"
    else
        die "INSTALL=1 but neither ideviceinstaller nor ios-deploy was found"
    fi
fi

if [[ "$KEEP_WORKDIR" == 1 ]]; then
    echo "workdir kept at: $WORK"
    trap - EXIT
fi
