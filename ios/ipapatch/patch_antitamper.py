#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Neutralise 天学网 的反篡改逻辑 (重签后 team id / bundle id / 签名变化会触发)。
#
# 共三道反篡改, 这里逐一绕过:
#
# [1] TXAnti +load 的内联退出点 (svc #0x80 = SYS_exit)
#     TXAnti +load 校验 embedded.mobileprovision 里的 application-identifier 是否等于
#     "FRZ9RMZ2ZY.up366.com.txmanios", 不匹配就内联 syscall exit(0) (闪退/卡启动屏)。
#     该 svc 是整份二进制里唯一一条 svc 指令。改成 NOP 后 +load 正常返回。
#
# [2] TXSceneDelegate scene:willConnectToSession:options: 开头三处防御性提前退出
#     (scene 类型 / session role / options 判空), 全改成 NOP 强制继续建窗口。
#     (这些分支正常情况下也会通过, 属保险起见一并处理。)
#
# [3] TXAppDelegate application:didFinishLaunchingWithOptions: 的启动门禁 (关键!)
#     0x10005dfc4 调用校验函数 0x100173048 (读 embedded.mobileprovision 并比较
#     application-identifier), 返回 0 (被篡改) 时:
#         0x10005dfc8: cbz w0, 0x10005e1a0   ; 跳过整个 didFinishLaunching 主体
#     跳过后 App 核心初始化没执行 => 主窗口不创建 / scene 不激活 => 黑屏。
#     把这条 cbz 改成 NOP, 强制 didFinishLaunching 主体始终执行。
#
# 用法:
#   patch_antitamper.py <Mach-O 可执行文件>
#
# 原地打补丁, 打印补丁位置。重复执行安全 (已是 NOP 就跳过)。

import sys


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <macho>", file=sys.stderr)
        return 2

    path = sys.argv[1]
    with open(path, "rb") as f:
        data = f.read()

    nop = (0xD503201F).to_bytes(4, "little")   # nop
    svc_bytes = (0xD4001001).to_bytes(4, "little")  # svc #0x80
    exit_seq = (0xD2800030).to_bytes(4, "little") + svc_bytes  # mov x16,#1; svc #0x80

    patched = bytearray(data)
    npatches = 0

    def patch_at(off, expected, label):
        nonlocal npatches
        cur = data[off:off + 4]
        if cur == nop:
            print(f"    {label}: already nop at 0x{off:x}")
            return True
        if cur != expected:
            print(f"    {label}: ERROR expected {expected.hex()} got {cur.hex()} at 0x{off:x}",
                  file=sys.stderr)
            return False
        patched[off:off + 4] = nop
        npatches += 1
        print(f"    {label}: patched -> nop at 0x{off:x} (vmaddr 0x{0x100000000 + off:x})")
        return True

    # [1] svc exit in TXAnti +load. 序列搜不到时按已知偏移兜底。
    svc_off = 0x155278
    idx = data.find(exit_seq)
    if idx < 0:
        if data[svc_off:svc_off + 4] == nop:
            print("[1] TXAnti +load svc exit: already nop")
        else:
            print("error: anti-tamper svc #0x80 not found and offset not already nop",
                  file=sys.stderr)
            return 1
    else:
        svc_off = idx + 4
        ok = patch_at(svc_off, svc_bytes, "[1] TXAnti +load svc exit")
        if not ok:
            return 1

    # [2] willConnectToSession 三处防御分支
    print("[2] willConnectToSession defensive branches")
    for off, expected in [
        (0x1C957C, (0x36000FC0).to_bytes(4, "little")),  # tbz w0, #0
        (0x1C95B0, (0x34000E38).to_bytes(4, "little")),  # cbz w24
        (0x1C9700, (0xB40003B7).to_bytes(4, "little")),  # cbz x23
    ]:
        if not patch_at(off, expected, f"    branch"):
            return 1

    # [3] didFinishLaunching 启动门禁 (黑屏根因)
    print("[3] didFinishLaunching gate (anti-tamper early return)")
    ok = patch_at(0x5DFC8, (0x34000EC0).to_bytes(4, "little"), "    cbz w0 -> skip body")
    if not ok:
        return 1

    # [4] disableWebCache 私有 WebKit API 崩溃
    #     主体执行到 0x10005e0fc 调用 _disableWebCache (TXConstants), 其内部用
    #     NSClassFromString(@"WebCache") + performSelector 调私有 WebKit API,
    #     最终 WebCore::MemoryCache::singleton() 触发 brk (SIGTRAP) 崩溃。
    #     该调用只是禁用 Web 缓存(性能优化), 跳过不影响功能。
    print("[4] skip disableWebCache (private WebKit API crashes)")
    ok = patch_at(0x5E0FC, (0x946A7C08).to_bytes(4, "little"),  # bl 0x101afd11c
                  "    bl _disableWebCache")
    if not ok:
        return 1

    if bytes(patched) == data:
        print("no changes needed (already fully patched)")
        return 0

    with open(path, "wb") as f:
        f.write(patched)

    print(f"done. ({npatches} patch(es) applied)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
