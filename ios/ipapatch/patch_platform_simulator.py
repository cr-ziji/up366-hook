#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Rewrite LC_BUILD_VERSION.platform from PLATFORM_IOS (2) -> PLATFORM_IOSSIMULATOR (7)
# across every Mach-O inside an .app bundle, so a decrypted device-arm64 binary
# can be loaded by an Apple Silicon iOS Simulator (which is also arm64).
#
# NOTE: this is a best-effort compatibility hack.  Device binaries link against
# device-only system symbols; even after the platform rewrite the app may still
# crash at runtime.  Use it to *test*, not to replace a real device build.
#
#   python3 patch_platform_simulator.py /path/to/App.app

import os
import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
MH_MAGIC_64_BE = 0xCFFAEDFE
MH_CIGAM_64 = 0xCFFAEDFE  # byte-swapped little-endian magic

LC_BUILD_VERSION = 0x32
PLATFORM_IOS = 2
PLATFORM_IOSSIMULATOR = 7


def is_macho64(path):
    try:
        with open(path, "rb") as f:
            magic = struct.unpack("<I", f.read(4))[0]
        return magic in (MH_MAGIC_64, MH_CIGAM_64)
    except Exception:
        return False


def rewrite_platform(path, verbose=True):
    with open(path, "rb") as f:
        data = bytearray(f.read())

    magic = struct.unpack_from("<I", data, 0)[0]
    if magic == MH_CIGAM_64:
        # big-endian 64-bit — skip, never seen on iOS arm64 device
        return None
    if magic != MH_MAGIC_64:
        return None

    ncmds = struct.unpack_from("<I", data, 16)[0]
    off = 32
    changed = 0
    for _ in range(ncmds):
        if off + 8 > len(data):
            break
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmdsize < 8:
            break
        if cmd == LC_BUILD_VERSION and cmdsize >= 16:
            platform = struct.unpack_from("<I", data, off + 8)[0]
            if platform == PLATFORM_IOS:
                struct.pack_into("<I", data, off + 8, PLATFORM_IOSSIMULATOR)
                changed += 1
        off += cmdsize

    if changed:
        with open(path, "wb") as f:
            f.write(data)
    return changed


def iter_machos(app):
    """Yield every Mach-O binary inside the bundle: main executable + frameworks."""
    plist = os.path.join(app, "Info.plist")
    exec_name = None
    if os.path.exists(plist):
        import plistlib
        try:
            with open(plist, "rb") as f:
                info = plistlib.load(f)
            exec_name = info.get("CFBundleExecutable")
        except Exception:
            exec_name = None

    if exec_name:
        p = os.path.join(app, exec_name)
        if os.path.isfile(p):
            yield p

    fw_dir = os.path.join(app, "Frameworks")
    if os.path.isdir(fw_dir):
        for name in sorted(os.listdir(fw_dir)):
            if not name.endswith(".framework"):
                continue
            fw = os.path.join(fw_dir, name)
            bin_name = name[: -len(".framework")]
            bin_path = os.path.join(fw, bin_name)
            if os.path.isfile(bin_path):
                yield bin_path


def main():
    if len(sys.argv) != 2:
        print("usage: patch_platform_simulator.py <App.app>")
        return 2
    app = sys.argv[1]
    if not os.path.isdir(app):
        print(f"error: not a directory: {app}")
        return 2

    total = 0
    skipped = 0
    for path in iter_machos(app):
        rel = os.path.relpath(path, app)
        if not is_macho64(path):
            print(f"  skip (not mach-o 64): {rel}")
            skipped += 1
            continue
        changed = rewrite_platform(path, verbose=False)
        if changed:
            print(f"  [platform 2->7] {rel}")
            total += changed
        else:
            print(f"  [no change]      {rel}")
            skipped += 1

    print(f"\ndone: {total} platform rewrite(s), {skipped} unchanged/skipped")
    return 0


if __name__ == "__main__":
    sys.exit(main())
