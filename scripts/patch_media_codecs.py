#!/usr/bin/env python3
"""Fail-closed patcher for Honor 400 (DNY-NX9) media_codecs_crow_v0.xml.

Caps c2.qti.avc.encoder and c2.qti.hevc.encoder frame rates and 720p/1080p
performance points to 60fps so screen recording works cleanly on the Guest
container without redistributing Qualcomm's proprietary XML.
"""
import argparse
from pathlib import Path
import re
import sys

BASE = Path(__file__).resolve().parent.parent
DEFAULT_SRC = BASE / "host_dump" / "etc" / "media_codecs_crow_v0.xml"
DEFAULT_DST = BASE / "out" / "media_codecs_crow_v0_patched.xml"

TARGET_CODECS = ("c2.qti.avc.encoder", "c2.qti.hevc.encoder")
REPLACEMENTS = (
    ('<Limit name="frame-rate" range="1-240" />', '<Limit name="frame-rate" range="1-60" />'),
    ('<Limit name="performance-point-1280x720" value="240" />', '<Limit name="performance-point-1280x720" value="60" />'),
    ('<Limit name="performance-point-1920x1080" value="120" />', '<Limit name="performance-point-1920x1080" value="60" />'),
)


def patch_xml(text: str) -> tuple[str, int]:
    total = 0
    for codec in TARGET_CODECS:
        pattern = re.compile(
            rf'(<MediaCodec name="{re.escape(codec)}"[^>]*>.*?</MediaCodec>)',
            re.DOTALL,
        )
        matches = list(pattern.finditer(text))
        if len(matches) != 1:
            raise ValueError(f"Expected exactly 1 <MediaCodec> block for {codec}, found {len(matches)}")
        m = matches[0]
        block = m.group(1)
        for old, new in REPLACEMENTS:
            count = block.count(old)
            if count != 1:
                raise ValueError(f"In {codec}: expected 1 occurrence of {old!r}, found {count}")
            block = block.replace(old, new, 1)
            total += 1
        text = text[: m.start(1)] + block + text[m.end(1) :]
    return text, total


def main() -> int:
    parser = argparse.ArgumentParser(description="Patch media_codecs_crow_v0.xml for 60fps Guest encoders.")
    parser.add_argument("-i", "--input", type=Path, default=DEFAULT_SRC, help="Input XML path")
    parser.add_argument("-o", "--output", type=Path, default=DEFAULT_DST, help="Output XML path")
    args = parser.parse_args()

    if not args.input.is_file():
        print(f"ERROR: missing input {args.input}", file=sys.stderr)
        return 1

    src_text = args.input.read_text(encoding="utf-8")
    patched, count = patch_xml(src_text)
    if count != len(TARGET_CODECS) * len(REPLACEMENTS):
        print(f"ERROR: expected 6 replacements, applied {count}", file=sys.stderr)
        return 1

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(patched, encoding="utf-8")
    args.output.chmod(0o644)
    print(f"Patched {args.input} -> {args.output} ({count} replacements)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
