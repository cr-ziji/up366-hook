#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Add one LC_LOAD_DYLIB command to a thin or universal Mach-O executable.

The command is written into the existing header padding between the end of the load
commands and the first section.  That keeps every existing file offset valid, so no
segment/section/symbol offsets need to be rewritten.  If a binary has no padding the
script fails instead of producing a corrupt executable.

This is the small, dependency-free equivalent of optool/insert_dylib used by
IPAPatch.  Run it on the *decrypted* app executable before re-signing.
"""

from __future__ import annotations

import argparse
import struct
import sys
from pathlib import Path

MH_MAGIC_64 = 0xFEEDFACF
MH_CIGAM_64 = 0xCFFAEDFE
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF

LC_LOAD_DYLIB = 0x0000000C
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_SEGMENT_64 = 0x00000019
LC_ENCRYPTION_INFO_64 = 0x0000002C

CPU_TYPE_ARM64 = 0x0100000C
CPU_TYPE_ARM64_32 = 0x0200000C
CPU_TYPE_X86_64 = 0x01000007

MACH_HEADER_64_SIZE = 32
DYLIB_COMMAND_SIZE = 24


class MachOError(RuntimeError):
    pass


def align(value: int, boundary: int = 8) -> int:
    return (value + boundary - 1) & ~(boundary - 1)


def cstring(data: bytes, offset: int) -> str:
    end = data.find(b"\0", offset)
    if end < 0:
        end = len(data)
    return data[offset:end].decode("utf-8", "replace")


def slice_ranges(data: bytes) -> list[tuple[int, int, int]]:
    """Return (offset, size, cputype) for each Mach-O slice."""
    if len(data) < 8:
        raise MachOError("file is too small to be Mach-O")
    magic_be = struct.unpack_from(">I", data, 0)[0]
    if magic_be in (FAT_MAGIC, FAT_MAGIC_64):
        fat64 = magic_be == FAT_MAGIC_64
        count = struct.unpack_from(">I", data, 4)[0]
        if count <= 0 or count > 64:
            raise MachOError(f"unreasonable fat slice count: {count}")
        entry_size = 32 if fat64 else 20
        result = []
        cursor = 8
        for _ in range(count):
            if cursor + entry_size > len(data):
                raise MachOError("truncated fat header")
            cputype = struct.unpack_from(">i", data, cursor)[0]
            if fat64:
                offset, size = struct.unpack_from(">QQ", data, cursor + 8)
            else:
                offset, size = struct.unpack_from(">II", data, cursor + 8)
            if offset + size > len(data):
                raise MachOError("fat slice points past end of file")
            result.append((offset, size, cputype & 0xFFFFFFFF))
            cursor += entry_size
        return result

    magic_le = struct.unpack_from("<I", data, 0)[0]
    if magic_le in (MH_MAGIC_64, MH_CIGAM_64):
        cputype = struct.unpack_from("<i", data, 4)[0] & 0xFFFFFFFF
        return [(0, len(data), cputype)]
    raise MachOError("not a 64-bit Mach-O or universal binary")


def existing_loads(data: bytes, base: int, ncmds: int, sizeofcmds: int) -> list[str]:
    result = []
    cursor = base + MACH_HEADER_64_SIZE
    end = cursor + sizeofcmds
    for _ in range(ncmds):
        if cursor + 8 > end:
            break
        cmd, cmdsize = struct.unpack_from("<II", data, cursor)
        if cmdsize < 8 or cursor + cmdsize > end:
            raise MachOError("corrupt load command")
        if cmd == LC_LOAD_DYLIB or cmd == LC_LOAD_WEAK_DYLIB:
            name_offset = struct.unpack_from("<I", data, cursor + 8)[0]
            result.append(cstring(data, cursor + name_offset))
        cursor += cmdsize
    return result


def inspect_slice(data: bytes, base: int) -> dict:
    magic = struct.unpack_from("<I", data, base)[0]
    if magic not in (MH_MAGIC_64, MH_CIGAM_64):
        raise MachOError("slice is not a 64-bit Mach-O")
    (cputype, _cpusubtype, _filetype, ncmds, sizeofcmds,
     _flags, _reserved) = struct.unpack_from("<iiIIIII", data, base + 4)
    header_end = MACH_HEADER_64_SIZE + sizeofcmds
    cursor = base + MACH_HEADER_64_SIZE
    end = cursor + sizeofcmds
    first_section = None
    cryptid = 0
    text_fileoff = 0
    text_filesize = 0

    for _ in range(ncmds):
        if cursor + 8 > end:
            raise MachOError("truncated load commands")
        cmd, cmdsize = struct.unpack_from("<II", data, cursor)
        if cmdsize < 8 or cursor + cmdsize > end:
            raise MachOError("corrupt load command")
        if cmd == LC_SEGMENT_64:
            segname = cstring(data, cursor + 8)[:16]
            fileoff, filesize = struct.unpack_from("<QQ", data, cursor + 40)
            nsects = struct.unpack_from("<I", data, cursor + 64)[0]
            section_cursor = cursor + 72
            if segname == "__TEXT":
                text_fileoff = fileoff
                text_filesize = filesize
            for _ in range(nsects):
                if section_cursor + 80 > cursor + cmdsize:
                    break
                sectname = cstring(data, section_cursor)[:16]
                offset = struct.unpack_from("<I", data, section_cursor + 48)[0]
                size = struct.unpack_from("<Q", data, section_cursor + 40)[0]
                if size > 0 and offset > 0 and offset >= header_end:
                    if first_section is None or offset < first_section:
                        first_section = offset
                section_cursor += 80
        elif cmd == LC_ENCRYPTION_INFO_64:
            cryptid = struct.unpack_from("<I", data, cursor + 16)[0]
        cursor += cmdsize

    if first_section is None:
        # Fall back to the start of __TEXT's mapped file data.
        if text_fileoff > 0:
            first_section = text_fileoff
        else:
            first_section = header_end
    if first_section < header_end:
        first_section = header_end

    return {
        "cputype": cputype & 0xFFFFFFFF,
        "ncmds": ncmds,
        "sizeofcmds": sizeofcmds,
        "header_end": header_end,
        "first_section": first_section,
        "cryptid": cryptid,
        "text_fileoff": text_fileoff,
        "text_filesize": text_filesize,
    }


def patch_slice(data: bytearray, base: int, install_name: str, weak: bool,
                force: bool) -> bool:
    info = inspect_slice(bytes(data), base)
    cputype = info["cputype"]
    if cputype not in (CPU_TYPE_ARM64, CPU_TYPE_ARM64_32, CPU_TYPE_X86_64):
        raise MachOError(f"unsupported CPU type 0x{cputype:08x} (need 64-bit)")
    if info["cryptid"] != 0:
        raise MachOError(
            "the executable is still encrypted (LC_ENCRYPTION_INFO_64 cryptid != 0); "
            "decrypt the IPA first")

    loads = existing_loads(bytes(data), base, info["ncmds"], info["sizeofcmds"])
    if install_name in loads and not force:
        print(f"  already present: {install_name}")
        return False

    encoded = install_name.encode("utf-8") + b"\0"
    needed = align(DYLIB_COMMAND_SIZE + len(encoded))
    available = info["first_section"] - info["header_end"]
    if available < needed:
        raise MachOError(
            f"not enough Mach-O header padding: need {needed} bytes, have {available}. "
            "Rebuild the app with -Wl,-headerpad_max_install_names or use optool/insert_dylib.")

    cursor = info["header_end"]
    cmd = LC_LOAD_WEAK_DYLIB if weak else LC_LOAD_DYLIB
    struct.pack_into("<IIIIII", data, base + cursor, cmd, needed,
                     DYLIB_COMMAND_SIZE, 2, 0, 0)
    data[base + cursor + DYLIB_COMMAND_SIZE:
         base + cursor + DYLIB_COMMAND_SIZE + len(encoded)] = encoded
    for index in range(DYLIB_COMMAND_SIZE + len(encoded), needed):
        data[base + cursor + index] = 0

    struct.pack_into("<I", data, base + 16, info["ncmds"] + 1)
    struct.pack_into("<I", data, base + 20, info["sizeofcmds"] + needed)
    print(f"  injected at 0x{cursor:x} ({needed} bytes, "
          f"padding {available - needed} left)")
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", help="Mach-O executable to modify (in place)")
    parser.add_argument("dylib", help="install name, e.g. @executable_path/Frameworks/Up366Hook.dylib")
    parser.add_argument("--weak", action="store_true", help="use LC_LOAD_WEAK_DYLIB")
    parser.add_argument("--force", action="store_true", help="inject even if already present")
    args = parser.parse_args()

    path = Path(args.binary)
    data = bytearray(path.read_bytes())
    try:
        ranges = slice_ranges(bytes(data))
        changed = False
        for offset, _size, cputype in ranges:
            print(f"slice 0x{offset:x} cputype=0x{cputype:08x}")
            try:
                changed = patch_slice(data, offset, args.dylib, args.weak, args.force) or changed
            except MachOError as error:
                # A 32-bit slice cannot load our arm64 dylib; leave it alone.
                if cputype not in (CPU_TYPE_ARM64, CPU_TYPE_ARM64_32, CPU_TYPE_X86_64):
                    print(f"  skipped: {error}")
                    continue
                raise
        if not changed:
            print("nothing changed")
            return 0
        path.write_bytes(data)
        print(f"patched {path}")
        return 0
    except MachOError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
