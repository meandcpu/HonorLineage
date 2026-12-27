#!/usr/bin/env python3
"""Patch HnCamera2.apk:
1. Replace all 11 Honor-only custom interpolator XMLs via patch_hncamera_res.rewrite_apk().
2. Patch com.hihonor.camera2.utils.Util.transToGallery :catch_0 fallback in classes2.dex
   from ACTION_VIEW + setDataAndType(uri, "image/*") to
   android.provider.action.REVIEW + setData(uri), so LineageOS Glimpse opens the full
   swipeable Camera album (both photos and videos) starting at the tapped thumbnail.
3. Zipalign and sign with ~/.android/debug.keystore -> out/HnCamera2_patched.apk.
"""

import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

BASE = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(BASE / "scripts"))
import patch_hncamera_res as res_patch  # noqa: E402

OUT_APK = BASE / "out" / "HnCamera2_patched.apk"
WORK_RAW = BASE / "work" / "HnCamera2_raw.apk"
WORK_ALIGNED = BASE / "work" / "HnCamera2_aligned.apk"

OLD_FALLBACK = """    const-string p3, "android.intent.action.VIEW"

    invoke-virtual {p1, p3}, Landroid/content/Intent;->setAction(Ljava/lang/String;)Landroid/content/Intent;

    const-string p3, "image/*"

    invoke-virtual {p1, p2, p3}, Landroid/content/Intent;->setDataAndType(Landroid/net/Uri;Ljava/lang/String;)Landroid/content/Intent;"""

NEW_FALLBACK = """    const-string p3, "android.provider.action.REVIEW"

    invoke-virtual {p1, p3}, Landroid/content/Intent;->setAction(Ljava/lang/String;)Landroid/content/Intent;

    invoke-virtual {p1, p2}, Landroid/content/Intent;->setData(Landroid/net/Uri;)Landroid/content/Intent;"""


def env_defaults() -> tuple[str, str, str, str, str]:
    java_home = os.environ.get("JAVA_HOME", str(pathlib.Path.home() / ".local/opt/jdk21"))
    sdk_root = (
        os.environ.get("ANDROID_SDK_ROOT")
        or os.environ.get("ANDROID_HOME")
        or str(pathlib.Path.home() / ".local/opt/android-sdk")
    )
    bt_ver = os.environ.get("ANDROID_BUILD_TOOLS_VER", "36.0.0")
    apktool_jar = os.environ.get("APKTOOL_JAR", str(BASE / "tools/patch/apktool.jar"))
    keystore = os.environ.get("HL_DEBUG_KEYSTORE", str(pathlib.Path.home() / ".android/debug.keystore"))
    return java_home, sdk_root, bt_ver, apktool_jar, keystore


def patch_classes2(src_apk: pathlib.Path, java_bin: str, apktool_jar: str) -> bytes:
    with tempfile.TemporaryDirectory(prefix="hncam_dex_") as td:
        tmp = pathlib.Path(td)
        mini_apk = tmp / "mini.apk"
        dec_dir = tmp / "dec"
        rebuilt_apk = tmp / "rebuilt.apk"

        with zipfile.ZipFile(src_apk, "r") as zin, zipfile.ZipFile(mini_apk, "w") as zout:
            dex_bytes = zin.read("classes2.dex")
            zout.writestr("classes.dex", dex_bytes, compress_type=zipfile.ZIP_STORED)
            zout.writestr("AndroidManifest.xml", zin.read("AndroidManifest.xml"), compress_type=zipfile.ZIP_STORED)
        dex_ver = dex_bytes[4:7].decode("ascii", "ignore")
        print(f"classes2.dex version={dex_ver} size={len(dex_bytes)}")

        subprocess.run(
            [java_bin, "-jar", apktool_jar, "d", "-r", "-f", "-o", str(dec_dir), str(mini_apk)],
            check=True,
        )

        util_smali = dec_dir / "smali" / "com/hihonor/camera2/utils/Util.smali"
        text = util_smali.read_text(encoding="utf-8")
        count = text.count(OLD_FALLBACK)
        if count != 1:
            raise RuntimeError(f"Expected 1 occurrence of transToGallery fallback in Util.smali, found {count}")
        text = text.replace(OLD_FALLBACK, NEW_FALLBACK, 1)
        util_smali.write_text(text, encoding="utf-8")
        print("Patched Util.transToGallery :catch_0 -> android.provider.action.REVIEW + setData(uri)")

        subprocess.run(
            [java_bin, "-jar", apktool_jar, "b", "-f", "-o", str(rebuilt_apk), str(dec_dir)],
            check=True,
        )
        with zipfile.ZipFile(rebuilt_apk, "r") as zr:
            patched = zr.read("classes.dex")
        assert b"android.provider.action.REVIEW" in patched, "REVIEW action missing in patched classes2.dex"
        print(f"Reassembled classes2.dex size={len(patched)}")
        return patched


def main() -> int:
    java_home, sdk_root, bt_ver, apktool_jar, keystore = env_defaults()
    java_bin = str(pathlib.Path(java_home) / "bin" / "java")
    bt_dir = pathlib.Path(sdk_root) / "build-tools" / bt_ver
    zipalign = str(bt_dir / "zipalign")
    apksigner = str(bt_dir / "apksigner")

    env = os.environ.copy()
    env["PATH"] = f"{pathlib.Path(java_home) / 'bin'}:{env.get('PATH', '')}"

    with zipfile.ZipFile(res_patch.HNEXT_SRC, "r") as z:
        fast_out = z.read("res/interpolator/fast_out_slow_in.xml")
    assert len(fast_out) == 400 and "pathInterpolator" in res_patch.read_axml_strings(fast_out)

    patched_dex2 = patch_classes2(res_patch.HNCAM_SRC, java_bin, apktool_jar)

    cam_rep, extra_rep = res_patch.rewrite_apk(
        res_patch.HNCAM_SRC,
        WORK_RAW,
        fast_out,
        skip_res_xml=True,
        extra_replacements={"classes2.dex": patched_dex2},
    )
    print(f"HnCamera2 interpolator XMLs replaced: {len(cam_rep)}")
    print(f"HnCamera2 extra entries replaced: {extra_rep}")
    assert len(cam_rep) == 11, f"Expected 11 replaced XMLs, got {len(cam_rep)}"
    assert extra_rep == ["classes2.dex"], f"Expected ['classes2.dex'], got {extra_rep}"

    subprocess.run([zipalign, "-p", "-f", "4", str(WORK_RAW), str(WORK_ALIGNED)], check=True, env=env)
    OUT_APK.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [
            apksigner,
            "sign",
            "--ks", keystore,
            "--ks-key-alias", "androiddebugkey",
            "--ks-pass", "pass:android",
            "--key-pass", "pass:android",
            "--out", str(OUT_APK),
            str(WORK_ALIGNED),
        ],
        check=True,
        env=env,
    )
    idsig = OUT_APK.with_suffix(OUT_APK.suffix + ".idsig")
    if idsig.exists():
        idsig.unlink()
    OUT_APK.chmod(0o644)
    subprocess.run([apksigner, "verify", str(OUT_APK)], check=True, env=env)
    print(f"Verified signed APK: {OUT_APK} ({OUT_APK.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
