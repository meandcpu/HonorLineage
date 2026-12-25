#!/usr/bin/env python3
"""Pattern-matched binary patcher for Guest libsensorservice.so.

Preserves two fixes for Honor 400 (DNY-NX9) under-display sensors:
1. Anti-abort guard in convertToSensorEvent (0x35a94: b 0x35a34)
2. Accept Honor AIDL EventPayload::Tag::data (0x0a) alongside Tag::scalar (0x04)
   for SensorType::LIGHT (5) and SensorType::PROXIMITY (8) in convertToSensorEvent
   (0x36104: cbnz w8, 0x362bc -> nop), because Honor's sensors-service.multihal
   packs LIGHT/PROXIMITY as Tag::data whenever ro.product.system.name != "mainline".
   EventPayload::data.values[0] shares struct offset [x0, #0x18] with scalar.
"""

import argparse
import hashlib
import pathlib
import sys

BASE = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_SRC = BASE / "work" / "orig" / "libsensorservice.so"
DEFAULT_DST = BASE / "out" / "libsensorservice_patched.so"

# Patch 1: convertToSensorEvent error-path adrp -> b 0x35a34 (return early instead of __assert2 abort)
P1_SIG = bytes.fromhex("e3feffb063281e9161578052d8b90094")
P1_OLD = bytes.fromhex("e3feffb0")
P1_NEW = bytes.fromhex("e8ffff17")

# Patch 2: cmp w8, #4; b.eq +8; cbnz w8, +0x1b8 (0x362bc); ldr s0, [x0, #0x18]; str s0, [x19]
P2_SIG = bytes.fromhex("1f11007140000054c80d0035001840bd600200bd")
P2_PATCH_OFFSET = 8
P2_OLD = bytes.fromhex("c80d0035")
P2_NEW = bytes.fromhex("1f2003d5")  # nop


def find_unique(data: bytes, sig: bytes, label: str) -> int:
    count = data.count(sig)
    if count != 1:
        raise RuntimeError(f"{label}: expected 1 match for {sig.hex()}, found {count}")
    return data.index(sig)


def main() -> int:
    parser = argparse.ArgumentParser(description="Patch Guest libsensorservice.so via unique byte patterns.")
    parser.add_argument("-i", "--input", type=pathlib.Path, default=DEFAULT_SRC, help="Input libsensorservice.so path")
    parser.add_argument("-o", "--output", type=pathlib.Path, default=DEFAULT_DST, help="Output patched libsensorservice.so path")
    args = parser.parse_args()

    src = args.input
    dst = args.output
    if not src.is_file():
        print(f"ERROR: missing source {src}", file=sys.stderr)
        return 1

    buf = bytearray(src.read_bytes())

    off1 = find_unique(buf, P1_SIG, "anti-abort guard")
    assert buf[off1 : off1 + 4] == P1_OLD
    buf[off1 : off1 + 4] = P1_NEW

    off2 = find_unique(buf, P2_SIG, "Tag::data scalar fallback") + P2_PATCH_OFFSET
    assert buf[off2 : off2 + 4] == P2_OLD
    buf[off2 : off2 + 4] = P2_NEW

    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(buf)
    digest = hashlib.sha256(buf).hexdigest()
    print(f"Patched {src.name} -> {dst.name}")
    print(f"  [1] anti-abort guard      @ {off1:#x}: {P1_OLD.hex()} -> {P1_NEW.hex()}")
    print(f"  [2] Tag::data fallback    @ {off2:#x}: {P2_OLD.hex()} -> {P2_NEW.hex()}")
    print(f"  SHA-256: {digest}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
