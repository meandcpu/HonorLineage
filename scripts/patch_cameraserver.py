#!/usr/bin/env python3
"""Pattern-matched binary patcher for Honor 400 cameraserver."""

import argparse
import os
import sys

BASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_ORIG_PATH = os.path.join(BASE, "work", "orig", "cameraserver")
DEFAULT_OUT_PATH = os.path.join(BASE, "out", "cameraserver_patched")

SIG_BYTES = bytes.fromhex("0028211e" "1400389e" "a8010037")
ORIG_INSN = bytes.fromhex("1400389e")  # fcvtzs x20, s0
PATCH_INSN = bytes.fromhex("f40316aa")  # mov x20, x22


def main() -> int:
    parser = argparse.ArgumentParser(description="Patch Honor 400 cameraserver via unique 12-byte signature.")
    parser.add_argument("-i", "--input", default=DEFAULT_ORIG_PATH, help="Input cameraserver binary path")
    parser.add_argument("-o", "--output", default=DEFAULT_OUT_PATH, help="Output patched cameraserver path")
    args = parser.parse_args()

    if not os.path.isfile(args.input):
        print(f"ERROR: missing input {args.input}", file=sys.stderr)
        return 1

    with open(args.input, "rb") as f:
        data = bytearray(f.read())

    sig_count = data.count(SIG_BYTES)
    if sig_count != 1:
        print(f"ERROR: expected 1 match for 12-byte signature, found {sig_count}", file=sys.stderr)
        return 1

    sig_off = data.find(SIG_BYTES)
    target_off = sig_off + 4
    if bytes(data[target_off : target_off + 4]) != ORIG_INSN:
        print("ERROR: target instruction mismatch", file=sys.stderr)
        return 1

    data[target_off : target_off + 4] = PATCH_INSN
    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "wb") as f:
        f.write(data)
    os.chmod(args.output, 0o755)
    print(f"Patched {args.output} via unique pattern match at file offset 0x{target_off:x} (sig=0x{sig_off:x}): {ORIG_INSN.hex()} -> {PATCH_INSN.hex()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
