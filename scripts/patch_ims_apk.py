#!/usr/bin/env python3
"""Fail-closed patcher for Honor 400 (DNY-NX9) IMS APK (ims.apk -> HonorQtiIms_patched.apk).

Replaces the Honor-only PhoneStateListener(Integer) constructor call in
org.codeaurora.ims.ImsServiceSub$1 with the standard AOSP no-arg constructor
PhoneStateListener(), then rebuilds, zipaligns, and signs the APK.
"""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

BASE = Path(__file__).resolve().parent.parent
DEFAULT_SRC = BASE / "host_dump" / "apps" / "ims.apk"
DEFAULT_DST = BASE / "out" / "HonorQtiIms_patched.apk"

OLD_LINE = "invoke-direct {p0, p2}, Landroid/telephony/PhoneStateListener;-><init>(Ljava/lang/Integer;)V"
NEW_LINE = "invoke-direct {p0}, Landroid/telephony/PhoneStateListener;-><init>()V"


def env_defaults() -> tuple[str, str, str, str, str]:
    java_home = os.environ.get("JAVA_HOME", str(Path.home() / ".local/opt/jdk21"))
    sdk_root = os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME") or str(Path.home() / ".local/opt/android-sdk")
    bt_ver = os.environ.get("ANDROID_BUILD_TOOLS_VER", "36.0.0")
    apktool_jar = os.environ.get("APKTOOL_JAR", str(BASE / "tools/patch/apktool.jar"))
    keystore = os.environ.get("HL_DEBUG_KEYSTORE", str(Path.home() / ".android/debug.keystore"))
    return java_home, sdk_root, bt_ver, apktool_jar, keystore


def main() -> int:
    parser = argparse.ArgumentParser(description="Patch Honor ims.apk for LineageOS 23.2 VoLTE/IMS.")
    parser.add_argument("-i", "--input", type=Path, default=DEFAULT_SRC, help="Input ims.apk path")
    parser.add_argument("-o", "--output", type=Path, default=DEFAULT_DST, help="Output APK path")
    args = parser.parse_args()

    if not args.input.is_file():
        print(f"ERROR: missing input {args.input}", file=sys.stderr)
        return 1

    java_home, sdk_root, bt_ver, apktool_jar, keystore = env_defaults()
    java_bin = str(Path(java_home) / "bin" / "java")
    bt_dir = Path(sdk_root) / "build-tools" / bt_ver
    zipalign = str(bt_dir / "zipalign")
    apksigner = str(bt_dir / "apksigner")

    if not Path(apktool_jar).is_file():
        print(f"ERROR: missing apktool jar at {apktool_jar}", file=sys.stderr)
        return 1
    if not Path(keystore).is_file():
        print(f"ERROR: missing debug keystore at {keystore}", file=sys.stderr)
        return 1

    env = os.environ.copy()
    env["PATH"] = f"{Path(java_home) / 'bin'}:{env.get('PATH', '')}"

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="hl_ims_") as td:
        tmp = Path(td)
        dec_dir = tmp / "dec"
        rebuilt = tmp / "rebuilt.apk"
        aligned = tmp / "aligned.apk"

        subprocess.run(
            [java_bin, "-jar", apktool_jar, "d", "-r", "-f", "-o", str(dec_dir), str(args.input)],
            check=True,
            env=env,
        )

        candidates = list(dec_dir.glob("smali*/org/codeaurora/ims/ImsServiceSub$1.smali"))
        if len(candidates) != 1:
            raise RuntimeError(f"Expected 1 ImsServiceSub$1.smali, found {len(candidates)}: {candidates}")
        smali_path = candidates[0]
        text = smali_path.read_text(encoding="utf-8")
        count = text.count(OLD_LINE)
        if count != 1:
            raise RuntimeError(f"Expected 1 occurrence of PhoneStateListener(Integer) in {smali_path}, found {count}")
        smali_path.write_text(text.replace(OLD_LINE, NEW_LINE, 1), encoding="utf-8")
        print(f"Patched {smali_path.relative_to(dec_dir)}")

        subprocess.run(
            [java_bin, "-jar", apktool_jar, "b", "-f", "-o", str(rebuilt), str(dec_dir)],
            check=True,
            env=env,
        )
        subprocess.run([zipalign, "-p", "-f", "4", str(rebuilt), str(aligned)], check=True, env=env)
        subprocess.run(
            [
                apksigner,
                "sign",
                "--ks",
                keystore,
                "--ks-key-alias",
                "androiddebugkey",
                "--ks-pass",
                "pass:android",
                "--key-pass",
                "pass:android",
                "--out",
                str(args.output),
                str(aligned),
            ],
            check=True,
            env=env,
        )
        idsig = Path(f"{args.output}.idsig")
        if idsig.exists():
            idsig.unlink()
        subprocess.run([apksigner, "verify", str(args.output)], check=True, env=env)
        args.output.chmod(0o644)

    print(f"Built {args.output} ({args.output.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
