#!/usr/bin/env python3
"""Reusable fail-closed ARM64 pattern patcher for Shizuku-Next Guest mode.

Patches the `access("/proc/1/ns/mnt", R_OK)` call inside `libshizuku.so` to
`mov w0, #-1` (`00 00 80 12`) so the starter never calls `setns()` into Host
PID 1's mount namespace inside an HonorLineage Guest container.
"""
import argparse
from pathlib import Path
import struct
import sys

MOV_W1_4 = 0x52800081     # 81 00 80 52: mov w1, #4 (R_OK)
CMN_W0_1 = 0x3100041F     # 1f 04 00 31: cmn w0, #1
MOV_W0_M1 = 0x12800000    # 00 00 80 12: mov w0, #-1


def find_patch_offset(data: bytes) -> int:
    if b"/proc/%d/ns/mnt\x00" not in data and b"/proc/1/ns/mnt\x00" not in data:
        raise ValueError("ELF does not contain '/proc/%d/ns/mnt' or '/proc/1/ns/mnt' string")

    matches = []
    limit = len(data) - 20
    for off in range(0, limit, 4):
        i0, i1, i2, i3, i4 = struct.unpack_from("<5I", data, off)
        if (
            i0 == MOV_W1_4
            and (i1 & 0xFFC003FF) == 0x91000000  # add x0, x0, #imm
            and (i2 & 0xFC000000) == 0x94000000  # bl <rel26>
            and i3 == CMN_W0_1
            and (i4 & 0xFF00001F) == 0x54000000  # b.eq <imm>
        ):
            matches.append(off + 8)

    if len(matches) != 1:
        raise ValueError(
            f"Expected exactly 1 ARM64 access('/proc/1/ns/mnt', R_OK) site, "
            f"found {len(matches)}: {[hex(m) for m in matches]}"
        )
    return matches[0]


def main() -> int:
    ap = argparse.ArgumentParser(description="Patch libshizuku.so for HonorLineage Guest")
    ap.add_argument("-i", "--input", required=True, help="Input libshizuku.so path")
    ap.add_argument("-o", "--output", help="Output path (defaults to in-place)")
    args = ap.parse_args()

    in_path = Path(args.input)
    out_path = Path(args.output) if args.output else in_path
    data = bytearray(in_path.read_bytes())

    off = find_patch_offset(data)
    before = bytes(data[off : off + 4])
    struct.pack_into("<I", data, off, MOV_W0_M1)
    after = bytes(data[off : off + 4])

    out_path.write_bytes(data)
    print(
        f"Patched {out_path} at offset {hex(off)}: "
        f"{before.hex(' ')} -> {after.hex(' ')}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
