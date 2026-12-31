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

WRAPPER_SCRIPT = """#!/system/bin/sh
SELF_DIR="${0%/*}"
REAL="$SELF_DIR/libshizuku.real"
if [ "$(id -u)" = "0" ] && [ -z "${_HL_SHIZUKU_NS:-}" ]; then
  SS=$(/system/bin/pidof system_server 2>/dev/null || pidof system_server 2>/dev/null)
  SS=${SS%% *}
  if [ -n "$SS" ] && [ -x /system/bin/nsenter ]; then
    export _HL_SHIZUKU_NS=1
    exec /system/bin/nsenter -t "$SS" -m -- "$0" "$@"
  fi
fi
unset LD_PRELOAD LD_LIBRARY_PATH
if [ -s /data/local/tmp/classpath.rc ]; then
  while read -r kw var val; do
    [ "$kw" = "export" ] && [ -n "$var" ] && export "$var=$val"
  done < /data/local/tmp/classpath.rc
fi
exec "$REAL" "$@"
"""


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
    ap.add_argument(
        "--write-wrapper",
        help="Optional output path for the Guest libshizuku.so shell wrapper (mode 0755)",
    )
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

    if args.write_wrapper:
        wrapper_path = Path(args.write_wrapper)
        wrapper_path.parent.mkdir(parents=True, exist_ok=True)
        with wrapper_path.open("w", encoding="utf-8", newline="\n") as fh:
            fh.write(WRAPPER_SCRIPT)
        wrapper_path.chmod(0o755)
        print(f"Wrote wrapper {wrapper_path} (mode 0755)")

    return 0


if __name__ == "__main__":
    sys.exit(main())
