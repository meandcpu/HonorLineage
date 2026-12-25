#!/usr/bin/env python3
"""Replace Honor-only custom interpolator XMLs in HnCamera2 and framework-res-hnext with AOSP pathInterpolator."""

import os
import pathlib
import struct
import subprocess
import zipfile

BASE = pathlib.Path(__file__).resolve().parent.parent
WORK = BASE / "work"
WORK.mkdir(parents=True, exist_ok=True)

HNCAM_SRC = BASE / "host_dump" / "apps" / "HnCamera2.apk"
HNEXT_SRC = BASE / "host_dump" / "framework" / "framework-res-hnext.apk"
GSI_FW_RES = WORK / "orig" / "framework-res.apk"
OUT_HNEXT_APK = BASE / "out" / "framework_res_hnext_patched.apk"

ALERT_DIALOG_FILES = (
    "alert_dialog_material.xml",
    "alert_dialog_title_material.xml",
    "alert_dialog_button_bar_material.xml",
    "alert_dialog_progress_material.xml",
)

CUSTOM_TAGS = {
    "cubicBezierInterpolator",
    "cubicBezierReverseInterpolator",
    "springInterpolator",
}


def read_axml_strings(data: bytes) -> list[str]:
    """Return strings from compiled binary Android XML string pool."""
    if len(data) < 16 or struct.unpack_from("<H", data, 0)[0] != 0x0003:
        return []
    pos = struct.unpack_from("<H", data, 2)[0]
    while pos + 8 <= len(data):
        ctype, hdr_sz, csz = struct.unpack_from("<HHI", data, pos)
        if ctype == 0x0001:
            str_cnt, _style_cnt, flags, str_start, _style_start = struct.unpack_from("<IIIII", data, pos + 8)
            is_utf8 = (flags & 0x100) != 0
            offsets = struct.unpack_from(f"<{str_cnt}I", data, pos + hdr_sz)
            base = pos + str_start
            out = []
            for off in offsets:
                p = base + off
                if is_utf8:
                    b = data[p]
                    p += 2 if (b & 0x80) else 1
                    b = data[p]
                    if b & 0x80:
                        slen = ((b & 0x7F) << 8) | data[p + 1]
                        p += 2
                    else:
                        slen = b
                        p += 1
                    out.append(data[p : p + slen].decode("utf-8", "ignore"))
                else:
                    u16 = struct.unpack_from("<H", data, p)[0]
                    p += 2
                    if u16 & 0x8000:
                        u16 = ((u16 & 0x7FFF) << 16) | struct.unpack_from("<H", data, p)[0]
                        p += 2
                    out.append(data[p : p + u16 * 2].decode("utf-16le", "ignore"))
            return out
        if csz == 0:
            break
        pos += csz
    return []


def is_old_sig(name: str) -> bool:
    if not name.startswith("META-INF/"):
        return False
    upper = name.upper()
    return upper == "META-INF/MANIFEST.MF" or upper.endswith((".SF", ".RSA", ".DSA", ".EC"))


def rewrite_apk(
    src: pathlib.Path,
    dst: pathlib.Path,
    replacement_xml: bytes,
    skip_res_xml: bool,
    extra_replacements: dict[str, bytes] | None = None,
) -> tuple[list[str], list[str]]:
    replaced = []
    extra_replaced = []
    with zipfile.ZipFile(src, "r") as zin, zipfile.ZipFile(dst, "w") as zout:
        for info in zin.infolist():
            name = info.filename
            if is_old_sig(name):
                continue
            data = zin.read(name)
            if extra_replacements and name in extra_replacements:
                data = extra_replacements[name]
                extra_replaced.append(name)
            else:
                should_check = (
                    name.endswith(".xml")
                    and name != "AndroidManifest.xml"
                    and (not skip_res_xml or not name.startswith("res/xml/"))
                )
                if should_check:
                    strs = set(read_axml_strings(data))
                    if strs & CUSTOM_TAGS:
                        data = replacement_xml
                        replaced.append(name)
            out_info = zipfile.ZipInfo(filename=name, date_time=info.date_time)
            out_info.compress_type = info.compress_type
            out_info.external_attr = info.external_attr
            zout.writestr(out_info, data, compress_type=info.compress_type)
    return replaced, extra_replaced


def ensure_aosp_alert_dialogs() -> pathlib.Path | None:
    d = WORK / "aosp_alert_dialog"
    if all((d / name).is_file() for name in ALERT_DIALOG_FILES):
        return d
    if GSI_FW_RES.is_file():
        d.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(GSI_FW_RES, "r") as z:
            for name in ALERT_DIALOG_FILES:
                (d / name).write_bytes(z.read(f"res/layout/{name}"))
        print(f"Extracted {len(ALERT_DIALOG_FILES)} AOSP alert_dialog XMLs from {GSI_FW_RES}")
        return d
    return None


def load_aosp_alert_dialog_replacements() -> dict[str, bytes]:
    d = ensure_aosp_alert_dialogs()
    if d is None:
        return {}
    dialog_xml = (d / "alert_dialog_material.xml").read_bytes()
    title_xml = (d / "alert_dialog_title_material.xml").read_bytes()
    button_bar_xml = (d / "alert_dialog_button_bar_material.xml").read_bytes()
    progress_xml = (d / "alert_dialog_progress_material.xml").read_bytes()
    return {
        "res/layout/alert_dialog_magic.xml": dialog_xml,
        "res/layout-television-v8/alert_dialog_magic.xml": dialog_xml,
        "res/layout-watch-v8/alert_dialog_magic.xml": dialog_xml,
        "res/layout/alert_dialog_title_magic.xml": title_xml,
        "res/layout-television-v8/alert_dialog_title_magic.xml": title_xml,
        "res/layout/alert_dialog_button_bar_magic.xml": button_bar_xml,
        "res/layout-television-v8/alert_dialog_button_bar_magic.xml": button_bar_xml,
        "res/layout/alert_dialog_progress_magic.xml": progress_xml,
    }


def sign_apk(raw_apk: pathlib.Path, out_apk: pathlib.Path) -> None:
    java_home = os.environ.get("JAVA_HOME", str(pathlib.Path.home() / ".local/opt/jdk21"))
    sdk_root = os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME") or str(pathlib.Path.home() / ".local/opt/android-sdk")
    bt_ver = os.environ.get("ANDROID_BUILD_TOOLS_VER", "36.0.0")
    keystore = os.environ.get("HL_DEBUG_KEYSTORE", str(pathlib.Path.home() / ".android/debug.keystore"))
    bt_dir = pathlib.Path(sdk_root) / "build-tools" / bt_ver
    zipalign = str(bt_dir / "zipalign")
    apksigner = str(bt_dir / "apksigner")
    aligned = WORK / f"{out_apk.stem}_aligned.apk"

    env = os.environ.copy()
    env["PATH"] = f"{pathlib.Path(java_home) / 'bin'}:{env.get('PATH', '')}"

    out_apk.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run([zipalign, "-p", "-f", "4", str(raw_apk), str(aligned)], check=True, env=env)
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
            str(out_apk),
            str(aligned),
        ],
        check=True,
        env=env,
    )
    idsig = pathlib.Path(f"{out_apk}.idsig")
    if idsig.exists():
        idsig.unlink()
    subprocess.run([apksigner, "verify", str(out_apk)], check=True, env=env)
    out_apk.chmod(0o644)
    print(f"Built {out_apk} ({out_apk.stat().st_size} bytes)")


def main() -> None:
    with zipfile.ZipFile(HNEXT_SRC, "r") as z:
        fast_out = z.read("res/interpolator/fast_out_slow_in.xml")
    assert len(fast_out) == 400 and "pathInterpolator" in read_axml_strings(fast_out), (
        f"Unexpected fast_out_slow_in.xml size: {len(fast_out)}"
    )

    alert_reps = load_aosp_alert_dialog_replacements()

    hnext_raw = WORK / "framework_res_hnext_raw.apk"
    hnext_rep, hnext_alert_rep = rewrite_apk(
        HNEXT_SRC,
        hnext_raw,
        fast_out,
        skip_res_xml=True,
        extra_replacements=alert_reps or None,
    )

    print(f"framework-res-hnext replaced ({len(hnext_rep)}): {hnext_rep}")
    print(f"framework-res-hnext alert_dialog replaced ({len(hnext_alert_rep)}): {hnext_alert_rep}")
    assert len(hnext_rep) == 21, f"Expected 21 replaced XMLs in framework-res-hnext, got {len(hnext_rep)}"
    if alert_reps:
        assert len(hnext_alert_rep) == 8, (
            f"Expected 8 replaced alert_dialog XMLs in framework-res-hnext, got {len(hnext_alert_rep)}"
        )

    sign_apk(hnext_raw, OUT_HNEXT_APK)

    if HNCAM_SRC.is_file():
        cam_raw = WORK / "HnCamera2_raw.apk"
        cam_rep, _ = rewrite_apk(HNCAM_SRC, cam_raw, fast_out, skip_res_xml=True)
        print(f"HnCamera2 replaced ({len(cam_rep)}): {cam_rep}")
        assert len(cam_rep) == 11, f"Expected 11 replaced XMLs in HnCamera2, got {len(cam_rep)}"


if __name__ == "__main__":
    main()
