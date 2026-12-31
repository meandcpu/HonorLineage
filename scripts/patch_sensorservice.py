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

# Patch 1: convertToSensorEvent error-path adrp -> b early-return (instead of __assert2 abort)
P1_VARIANTS = [
    ("A16", bytes.fromhex("e3feffb063281e9161578052d8b90094"), bytes.fromhex("e3feffb0"), bytes.fromhex("e8ffff17")),
    ("A17", bytes.fromhex("c3feff90638027916157805276a00094"), bytes.fromhex("c3feff90"), bytes.fromhex("e8ffff17")),
]

# Patch 2: cbnz w8, abort; ldr s0, [x0, #0x18]; str s0, [x19]; b early-return -> nop
P2_VARIANTS = [
    ("A16", bytes.fromhex("1f11007140000054c80d0035001840bd600200bd"), 8, bytes.fromhex("c80d0035"), bytes.fromhex("1f2003d5")),
    ("A17", bytes.fromhex("c80e0035001840bd600200bd51feff17"), 0, bytes.fromhex("c80e0035"), bytes.fromhex("1f2003d5")),
]


def find_unique_variant(data: bytes, variants, label: str):
    hits = []
    for v in variants:
        tag, sig = v[0], v[1]
        c = data.count(sig)
        if c == 1:
            hits.append((v, data.index(sig)))
        elif c > 1:
            raise RuntimeError(f"{label} ({tag}): expected 1 match for {sig.hex()}, found {c}")
    if len(hits) != 1:
        raise RuntimeError(f"{label}: expected 1 matching variant, found {len(hits)}")
    return hits[0]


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

    (v1, off1) = find_unique_variant(buf, P1_VARIANTS, "anti-abort guard")
    tag1, _, p1_old, p1_new = v1
    assert buf[off1 : off1 + 4] == p1_old
    buf[off1 : off1 + 4] = p1_new

    (v2, off2_base) = find_unique_variant(buf, P2_VARIANTS, "Tag::data scalar fallback")
    tag2, _, p2_off, p2_old, p2_new = v2
    off2 = off2_base + p2_off
    assert buf[off2 : off2 + 4] == p2_old
    buf[off2 : off2 + 4] = p2_new

    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(buf)
    digest = hashlib.sha256(buf).hexdigest()
    print(f"Patched {src.name} -> {dst.name}")
    print(f"  [1] anti-abort guard ({tag1})      @ {off1:#x}: {p1_old.hex()} -> {p1_new.hex()}")
    print(f"  [2] Tag::data fallback ({tag2})    @ {off2:#x}: {p2_old.hex()} -> {p2_new.hex()}")
    print(f"  SHA-256: {digest}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
