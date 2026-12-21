#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# install_device.sh —— 用 Xcode 自动签名(免费个人账号)把注入后的天学网装到真机。
#
# 完整流程:
#   1. 触发 xcodebuild 自动签名, 为 <BUNDLE_ID> 生成描述文件(会顺带注册设备);
#   2. 解包已注入 dylib 的 IPA / .app;
#   3. 把 bundle id 改成你自己的(免费账号只能签 team 前缀的 id);
#   4. 用描述文件配套的 entitlements 重签(嵌套 framework → dylib → app);
#   5. devicectl 安装到已连接的 iPad。
#
# 前置条件:
#   - Xcode 里已登录 Apple ID(Settings → Accounts), 且能看到 "Rui Chen (Personal Team)";
#   - 设备已通过数据线连接并配对(可用 `xcrun devicectl list devices` 查看)。
#
# 用法:
#   install_device.sh [输入.ipa|输入.app]
#
# 环境变量:
#   BUNDLE_ID   目标 bundle id(默认 com.cr.txstudent, 必须改成你自己 team 下的 id)
#   TEAM_ID     签名 team(默认 3KR9KF2UP9)
#   SIGN_ID     签名身份(默认 Apple Development: cr_ziji@hotmail.com)
#   DEVICE      目标设备 UDID(默认自动取第一台已连接的物理机)
#   HOST_PROJ   用于触发自动签名的宿主工程(默认 ~/program/com.cr.testapp/...xcodeproj)
#   KEEP_APP    1 表示保留重签后的 .app(默认删除临时目录)

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# ---- tunables ----
BUNDLE_ID="${BUNDLE_ID:-com.cr.txstudent}"
TEAM_ID="${TEAM_ID:-3KR9KF2UP9}"
SIGN_ID="${SIGN_ID:-Apple Development: cr_ziji@hotmail.com (76FW553L4N)}"
DEVICE="${DEVICE:-}"
HOST_PROJ="${HOST_PROJ:-$ROOT/SignHost/com.cr.testapp.xcodeproj}"
KEEP_APP="${KEEP_APP:-0}"

die() { echo "error: $*" >&2; exit 1; }
info() { echo "==> $*"; }

have() { command -v "$1" >/dev/null 2>&1; }
command -v xcrun >/dev/null 2>&1 || die "xcrun not found (install Xcode)"

# ------------------------------------------------------------------ resolve device
if [[ -z "$DEVICE" ]]; then
    DEVICE="$(xcrun devicectl list devices 2>/dev/null \
        | grep -E 'physical' \
        | grep -viE 'shutdown|unavailable|disconnected' \
        | grep -oE '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}' \
        | head -n1)"
    [[ -n "$DEVICE" ]] || die "no connected physical device; connect the iPad first"
fi
info "device: $DEVICE"

# ------------------------------------------------------------------ step 1: provisioning profile
PROV_DIR="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"

# Find an existing profile matching our bundle id (team prefix + bundle id).
find_prov() {
    local found="" f aid t
    for f in "$PROV_DIR"/*.mobileprovision; do
        [[ -f "$f" ]] || continue
        t="$(mktemp)"
        security cms -D -i "$f" > "$t" 2>/dev/null
        aid="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "$t" 2>/dev/null)"
        rm -f "$t"
        [[ "$aid" == "$TEAM_ID.$BUNDLE_ID" ]] && found="$f" && break
    done
    echo "$found"
}

PROV="$(find_prov)"

# 免费个人账号 + Xcode 26/27: 账号 token 存在系统级 Apple Account, xcodebuild 命令行
# 读不到(报 "No Accounts"), 只能由 Xcode GUI 生成描述文件。所以这里不做 xcodebuild,
# 而是检测 GUI 是否已生成; 没有就给出清晰指引后退出。
if [[ -z "$PROV" ]]; then
    cat >&2 <<EOF
未找到 "$BUNDLE_ID" 的描述文件。

免费个人账号无法用 xcodebuild 命令行生成描述文件(账号只在 Xcode GUI 可见),
请用 Xcode GUI 生成一次:

  1. 打开宿主工程:  $HOST_PROJ
  2. 顶部设备选择:  iPad (已连接的那台)
  3. 按 Command+R (Run)

Xcode 会为 "$BUNDLE_ID" 生成描述文件, 并装一个空壳 App 到 iPad。
完成后重新运行本脚本即可继续(重签天学网 + 安装)。
EOF
    exit 1
fi
info "provisioning profile: $(basename "$PROV")"

# ------------------------------------------------------------------ step 2: unpack input
INPUT="${1:-$HOME/program/TXStudent-Up366Hook.ipa}"
[[ -e "$INPUT" ]] || die "input not found: $INPUT"

WORK="$(mktemp -d)"
trap '[[ "$KEEP_APP" == 1 ]] || rm -rf "$WORK"' EXIT

case "$INPUT" in
    *.ipa) (cd "$WORK" && unzip -q "$INPUT") ;;
    *.app) mkdir -p "$WORK/Payload"; cp -R "$INPUT" "$WORK/Payload/" ;;
    *)     die "input must be .ipa or .app" ;;
esac
APP="$(find "$WORK/Payload" -maxdepth 1 -name '*.app' -type d | head -n1)"
[[ -n "$APP" ]] || die "no .app under Payload/"

# ------------------------------------------------------------------ step 3: rewrite bundle id
PLIST="$APP/Info.plist"
OLD_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST" 2>/dev/null || true)"
info "bundle id: $OLD_ID -> $BUNDLE_ID"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$PLIST"
# 天学网 Info.plist 写死了 UISupportedDevices=[iPhone11,8, iPhone12,1]，iPad 装不上；
# 删除该设备白名单，使其可安装到任意 iOS 设备。
/usr/libexec/PlistBuddy -c "Delete :UISupportedDevices" "$PLIST" 2>/dev/null || true

# ------------------------------------------------------------------ step 4: entitlements from profile
ENT="$WORK/entitlements.plist"
security cms -D -i "$PROV" > "$WORK/prov.plist"
/usr/libexec/PlistBuddy -x -c 'Print :Entitlements' "$WORK/prov.plist" > "$ENT"
info "entitlements: $(grep -c '<key>' "$ENT") keys"

# ------------------------------------------------------------------ step 5: re-sign
sign() { codesign --force --sign "$SIGN_ID" "$1"; }

# Nested frameworks first (deepest first), then loose dylibs, then app extensions.
info "signing nested frameworks/dylibs"
find "$APP" -type d -name '*.framework' 2>/dev/null | sort -r | while read -r fw; do
    sign "$fw" >/dev/null 2>&1 || true
done
find "$APP" -type f -name '*.dylib' 2>/dev/null | while read -r d; do
    sign "$d" >/dev/null 2>&1 || true
done
find "$APP" -type d -name '*.appex' 2>/dev/null | sort -r | while read -r ex; do
    sign "$ex" >/dev/null 2>&1 || true
done

info "signing app with entitlements"
cp "$PROV" "$APP/embedded.mobileprovision"
codesign --force --sign "$SIGN_ID" --entitlements "$ENT" "$APP"

codesign --verify --strict "$APP" >/dev/null 2>&1 \
    && info "codesign verify: ok" \
    || info "codesign verify: warnings (expected on decrypted apps)"

# ------------------------------------------------------------------ step 6: install
info "installing to device (this may take a minute)"
xcrun devicectl device install app --device "$DEVICE" "$APP"
info "installed: $BUNDLE_ID"

# Keep the signed app if requested (for inspection / Sideloadly).
if [[ "$KEEP_APP" == 1 ]]; then
    DEST="$HOME/program/$(basename "$APP")"
    cp -R "$APP" "$DEST"
    echo "signed app kept at: $DEST"
    trap - EXIT
fi
