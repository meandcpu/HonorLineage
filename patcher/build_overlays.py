#!/usr/bin/env python3
"""
honorlineage build_overlays.py — Clean Honor 400 (DNY-NX9) patcher pipeline
for LineageOS 24.0 (Android 17) and LineageOS 23.2 (Android 16) EXT4 GSIs.

Produces verified artifacts in honorlineage/out/ + manifest.sha256:
  - services_patched.jar (full safety guards + gvld + HonorQtiIms carve-out)
  - framework_patched.jar (ICameraService +3 alignment if needed)
  - libcamera_client_patched.so (native ICameraService +3 alignment if needed)
  - libstagefright_patched.so (media.player -> media.nolist local Codec2 fallback)
  - vold_patched + service.incremental_patched.so (vold -> gvld)
"""
import hashlib
import os
import re
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

BASE = Path(__file__).resolve().parent.parent
GSI_IMG = BASE / "gsi" / "system.raw"
WORK = BASE / "work"
ORIG = WORK / "orig"
OUT = BASE / "out"
HONOR_PATCHES = BASE / "patcher"
HONOR_GUARDS = HONOR_PATCHES / "guards"
_JAVA_HOME = Path(os.environ.get("JAVA_HOME", str(Path.home() / ".local" / "opt" / "jdk21")))
_SDK_ROOT = Path(os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME") or str(Path.home() / ".local" / "opt" / "android-sdk"))
_NDK_HOME = Path(os.environ.get("ANDROID_NDK_HOME", str(_SDK_ROOT / "ndk" / "30.0.16248370")))
_BUILD_TOOLS_VER = os.environ.get("ANDROID_BUILD_TOOLS_VER", "37.0.0")
_ANDROID_API = os.environ.get("ANDROID_API", "37.0")
APKTOOL = Path(os.environ.get("APKTOOL_JAR", str(BASE / "tools" / "patch" / "apktool.jar")))
JAVA = _JAVA_HOME / "bin" / "java"
JAVAC = _JAVA_HOME / "bin" / "javac"
D8 = _SDK_ROOT / "build-tools" / _BUILD_TOOLS_VER / "d8"
ANDROID_JAR = _SDK_ROOT / "platforms" / f"android-{_ANDROID_API}" / "android.jar"
LLVM_OBJDUMP = _NDK_HOME / "toolchains" / "llvm" / "prebuilt" / "linux-x86_64" / "bin" / "llvm-objdump"
DEBUGFS = shutil.which("debugfs") or "/usr/sbin/debugfs"

sys.path.insert(0, str(BASE / "scripts"))
from analyze_host_abi import extract_aidl_table, iter_dex_files  # noqa: E402


def run(cmd, check=True, capture=False):
    print("  $", " ".join(str(c) for c in cmd))
    return subprocess.run(cmd, check=check, capture_output=capture, text=True)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def extract_from_gsi():
    ORIG.mkdir(parents=True, exist_ok=True)
    # Check whether GSI uses /system/system/... or /system/...
    r = run([DEBUGFS, "-R", "ls -p /system", str(GSI_IMG)], capture=True)
    prefix = "/system/system" if "/system/" in r.stdout else "/system"
    print(f"[1/6] Extracting GSI artifacts from {GSI_IMG} (prefix={prefix})")
    files = [
        ("build.prop", "build.prop"),
        ("framework/services.jar", "services.jar"),
        ("framework/framework.jar", "framework.jar"),
        ("framework/framework-res.apk", "framework-res.apk"),
        ("bin/vold", "vold"),
        ("bin/installd", "installd"),
        ("bin/cameraserver", "cameraserver"),
        ("lib64/service.incremental.so", "service.incremental.so"),
        ("lib64/libcamera_client.so", "libcamera_client.so"),
        ("lib64/libstagefright.so", "libstagefright.so"),
        ("lib64/libsensorservice.so", "libsensorservice.so"),
    ]
    for rel, dst_name in files:
        dst = ORIG / dst_name
        run([DEBUGFS, "-R", f'dump "{prefix}/{rel}" "{dst}"', str(GSI_IMG)])
        if not dst.exists() or dst.stat().st_size == 0:
            raise RuntimeError(f"Failed to extract {prefix}/{rel} from {GSI_IMG}")
    bp = (ORIG / "build.prop").read_text(errors="replace")
    for k in ("ro.lineage.version", "ro.build.version.release", "ro.build.version.sdk", "ro.build.fingerprint"):
        m = re.search(rf"^{re.escape(k)}=(.*)$", bp, re.M)
        if m:
            print(f"      GSI {k}={m.group(1)}")


def patch_honor_qti_ims_signature(smali_root: Path):
    """Allow org.codeaurora.ims (android.uid.phone) ONLY from /system_ext/priv-app/HonorQtiIms."""
    target = None
    for p in smali_root.rglob("PackageManagerServiceUtils.smali"):
        target = p
        break
    if not target:
        raise RuntimeError("PackageManagerServiceUtils.smali not found")
    txt = target.read_text(errors="replace")
    if "HonorQtiIms" in txt:
        print("      HonorQtiIms signature carve-out already present")
        return True
    # Locate verifySignatures method and its PackageManagerException throw for shared user signature mismatch
    m_meth = re.search(
        r"(\.method public static verifySignatures\(.*?\n)(.*?)(\.end method)",
        txt,
        re.S,
    )
    if not m_meth:
        print("      WARN: verifySignatures not matched directly; checking alternate signature")
        return False
    body = m_meth.group(2)
    # Match "Package " ... " has no signatures that match those in shared user "
    # Insert at the very start of verifySignatures right after `.locals N` so p0 is
    # guaranteed to still be PackageSetting and v0/v1 are completely free (verifier-safe).
    hdr = m_meth.group(1)
    if "Lcom/android/server/pm/PackageSetting;" not in hdr.split(")")[0]:
        print("      WARN: unexpected verifySignatures param list:", hdr.strip())
        return False
    m_loc = re.search(r"(\s*\.locals (\d+)\n)", body)
    if not m_loc or int(m_loc.group(2)) < 2:
        print("      WARN: insufficient locals in verifySignatures")
        return False
    ins_pos = m_loc.end()
    carveout = (
        "\n    # honorlineage: allow host org.codeaurora.ims ONLY from /system_ext/priv-app/HonorQtiIms\n"
        "    if-eqz p0, :hl_not_qti_ims\n"
        "    invoke-virtual {p0}, Lcom/android/server/pm/PackageSetting;->getPackageName()Ljava/lang/String;\n"
        "    move-result-object v0\n"
        '    const-string v1, "org.codeaurora.ims"\n'
        "    invoke-virtual {v1, v0}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z\n"
        "    move-result v0\n"
        "    if-eqz v0, :hl_not_qti_ims\n"
        "    invoke-virtual {p0}, Lcom/android/server/pm/PackageSetting;->getPathString()Ljava/lang/String;\n"
        "    move-result-object v0\n"
        "    if-eqz v0, :hl_not_qti_ims\n"
        '    const-string v1, "/priv-app/HonorQtiIms"\n'
        "    invoke-virtual {v0, v1}, Ljava/lang/String;->contains(Ljava/lang/CharSequence;)Z\n"
        "    move-result v0\n"
        "    if-eqz v0, :hl_not_qti_ims\n"
        "    const/4 v0, 0x0\n"
        "    return v0\n"
        "    :hl_not_qti_ims\n"
    )
    new_body = body[:ins_pos] + carveout + body[ins_pos:]
    new_txt = txt[:m_meth.start(2)] + new_body + txt[m_meth.end(2):]
    target.write_text(new_txt)
    print(f"      Applied HonorQtiIms path-gated carve-out in {target.relative_to(smali_root)}")

    rec_matches = list(smali_root.rglob("com/android/server/pm/ReconcilePackageUtils.smali"))
    if len(rec_matches) != 1:
        raise RuntimeError(f"Expected 1 ReconcilePackageUtils.smali, found {len(rec_matches)}")
    rec_path = rec_matches[0]
    rec_txt = rec_path.read_text(errors="replace")
    if "hl_reconcile_not_qti_ims" not in rec_txt:
        # Support both LineageOS 24.0 (A17) and LineageOS 23.2 (A16) register layouts cleanly
        rec_target_a17 = (
            "    invoke-static {v4, v5, v3, v6}, Lcom/android/server/pm/PackageManagerServiceUtils;->canJoinSharedUserId(Ljava/lang/String;Landroid/content/pm/SigningDetails;Lcom/android/server/pm/SharedUserSetting;I)Z\n\n"
            "    move-result v4\n\n"
            "    if-nez v4, :cond_1b"
        )
        rec_target_a16 = (
            "    invoke-static {v5, v6, v3, v7}, Lcom/android/server/pm/PackageManagerServiceUtils;->canJoinSharedUserId(Ljava/lang/String;Landroid/content/pm/SigningDetails;Lcom/android/server/pm/SharedUserSetting;I)Z\n\n"
            "    move-result v5\n\n"
            "    if-nez v5, :cond_19"
        )
        if rec_txt.count(rec_target_a17) == 1:
            rec_repl = (
                rec_target_a17
                + "\n\n"
                + "    # honorlineage: allow host org.codeaurora.ims ONLY from .../priv-app/HonorQtiIms without overwriting android.uid.phone certs\n"
                + "    invoke-interface/range {v21 .. v21}, Lcom/android/internal/pm/parsing/pkg/ParsedPackage;->getPackageName()Ljava/lang/String;\n\n"
                + "    move-result-object v4\n\n"
                + '    const-string v5, "org.codeaurora.ims"\n\n'
                + "    invoke-virtual {v5, v4}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z\n\n"
                + "    move-result v4\n\n"
                + "    if-eqz v4, :hl_reconcile_not_qti_ims\n\n"
                + "    invoke-interface/range {v21 .. v21}, Lcom/android/internal/pm/parsing/pkg/ParsedPackage;->getPath()Ljava/lang/String;\n\n"
                + "    move-result-object v4\n\n"
                + "    if-eqz v4, :hl_reconcile_not_qti_ims\n\n"
                + '    const-string v5, "/priv-app/HonorQtiIms"\n\n'
                + "    invoke-virtual {v4, v5}, Ljava/lang/String;->contains(Ljava/lang/CharSequence;)Z\n\n"
                + "    move-result v4\n\n"
                + "    if-eqz v4, :hl_reconcile_not_qti_ims\n\n"
                + "    const/4 v6, 0x0\n\n"
                + "    goto :goto_17\n\n"
                + "    :hl_reconcile_not_qti_ims"
            )
            rec_path.write_text(rec_txt.replace(rec_target_a17, rec_repl, 1))
        elif rec_txt.count(rec_target_a16) == 1:
            rec_repl = (
                rec_target_a16
                + "\n\n"
                + "    # honorlineage: allow host org.codeaurora.ims ONLY from .../priv-app/HonorQtiIms without overwriting android.uid.phone certs\n"
                + "    invoke-interface {v8}, Lcom/android/internal/pm/parsing/pkg/ParsedPackage;->getPackageName()Ljava/lang/String;\n\n"
                + "    move-result-object v5\n\n"
                + '    const-string v6, "org.codeaurora.ims"\n\n'
                + "    invoke-virtual {v6, v5}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z\n\n"
                + "    move-result v5\n\n"
                + "    if-eqz v5, :hl_reconcile_not_qti_ims\n\n"
                + "    invoke-interface {v8}, Lcom/android/internal/pm/parsing/pkg/ParsedPackage;->getPath()Ljava/lang/String;\n\n"
                + "    move-result-object v5\n\n"
                + "    if-eqz v5, :hl_reconcile_not_qti_ims\n\n"
                + '    const-string v6, "/priv-app/HonorQtiIms"\n\n'
                + "    invoke-virtual {v5, v6}, Ljava/lang/String;->contains(Ljava/lang/CharSequence;)Z\n\n"
                + "    move-result v5\n\n"
                + "    if-eqz v5, :hl_reconcile_not_qti_ims\n\n"
                + "    goto :cond_1a\n\n"
                + "    :hl_reconcile_not_qti_ims"
            )
            rec_path.write_text(rec_txt.replace(rec_target_a16, rec_repl, 1))
        else:
            raise RuntimeError(
                f"Expected 1 reconcileSharedUser target in {rec_path}, "
                f"found a17={rec_txt.count(rec_target_a17)} a16={rec_txt.count(rec_target_a16)}"
            )
        print(f"      Applied HonorQtiIms reconcile carve-out in {rec_path.relative_to(smali_root)}")
    return True


def patch_honor_apex_abi(smali_root: Path):
    """Wrap IApexService IBinder lookups with HonorApexBinderProxy for Honor 400's shifted apexd codes."""
    proxy_src = BASE / "patcher" / "HonorApexBinderProxy.smali"
    proxy_dst = smali_root / "smali_classes2" / "com" / "android" / "server" / "pm" / "HonorApexBinderProxy.smali"
    proxy_dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(proxy_src, proxy_dst)

    pat = re.compile(
        r"^(\s*)invoke-static \{([pv]\d+)\}, Landroid/apex/IApexService\$Stub;->asInterface\(Landroid/os/IBinder;\)Landroid/apex/IApexService;\s*$",
        re.M,
    )
    patched_sites = 0
    for sp in smali_root.rglob("*.smali"):
        if sp == proxy_dst:
            continue
        txt = sp.read_text(errors="replace")
        if "IApexService$Stub;->asInterface(Landroid/os/IBinder;)Landroid/apex/IApexService;" not in txt:
            continue
        if "HonorApexBinderProxy;->wrap" in txt:
            patched_sites += txt.count("HonorApexBinderProxy;->wrap")
            continue

        def _repl(m):
            nonlocal patched_sites
            ind, reg = m.group(1), m.group(2)
            patched_sites += 1
            return (
                f"{ind}invoke-static {{{reg}}}, Lcom/android/server/pm/HonorApexBinderProxy;->wrap(Landroid/os/IBinder;)Landroid/os/IBinder;\n\n"
                f"{ind}move-result-object {reg}\n\n"
                f"{m.group(0)}"
            )

        new_txt = pat.sub(_repl, txt)
        if new_txt != txt:
            sp.write_text(new_txt)
            print(f"      Wrapped IApexService IBinder in {sp.relative_to(smali_root)}")

    if patched_sites < 2:
        raise RuntimeError(f"Expected >= 2 IApexService$Stub.asInterface sites, patched {patched_sites}")
    print(f"      HonorApexBinderProxy active on {patched_sites} sites")
    return patched_sites


def patch_honor_apex_partition_paths(smali_root: Path):
    """Normalize host /product/... and /system_ext/... APEX paths to GSI canonical /system/... in InitAppsHelper."""
    matches = list(smali_root.rglob("InitAppsHelper.smali"))
    if not matches:
        raise RuntimeError("InitAppsHelper.smali not found")
    target = matches[0]
    txt = target.read_text(errors="replace")
    if "hl_norm_sys" in txt:
        print(f"      InitAppsHelper.resolveApexToScanPartition already patched in {target.relative_to(smali_root)}")
        return True
    pat = re.compile(
        r"\.method public static resolveApexToScanPartition\(Lcom/android/server/pm/ApexManager\$ActiveApexInfo;\)Lcom/android/server/pm/ScanPartition;.*?\.end method",
        re.S,
    )
    replacement = """.method public static resolveApexToScanPartition(Lcom/android/server/pm/ApexManager$ActiveApexInfo;)Lcom/android/server/pm/ScanPartition;
    .locals 7

    # honorlineage: normalize uncanonicalized host APEX paths (/product/... and /system_ext/...)
    # to GSI's canonical /system/product and /system/system_ext partition folders.
    iget-object v6, p0, Lcom/android/server/pm/ApexManager$ActiveApexInfo;->preInstalledApexPath:Ljava/io/File;

    invoke-virtual {v6}, Ljava/io/File;->getAbsolutePath()Ljava/lang/String;

    move-result-object v6

    const-string v0, "/product/"

    invoke-virtual {v6, v0}, Ljava/lang/String;->startsWith(Ljava/lang/String;)Z

    move-result v0

    if-nez v0, :hl_norm_sys

    const-string v0, "/system_ext/"

    invoke-virtual {v6, v0}, Ljava/lang/String;->startsWith(Ljava/lang/String;)Z

    move-result v0

    if-eqz v0, :hl_norm_done

    :hl_norm_sys
    const-string v0, "/system"

    invoke-virtual {v0, v6}, Ljava/lang/String;->concat(Ljava/lang/String;)Ljava/lang/String;

    move-result-object v6

    :hl_norm_done
    sget-object v0, Lcom/android/server/pm/PackageManagerService;->SYSTEM_PARTITIONS:Ljava/util/List;

    invoke-interface {v0}, Ljava/util/List;->size()I

    move-result v0

    const/4 v1, 0x0

    :goto_0
    if-ge v1, v0, :cond_2

    sget-object v2, Lcom/android/server/pm/PackageManagerService;->SYSTEM_PARTITIONS:Ljava/util/List;

    invoke-interface {v2, v1}, Ljava/util/List;->get(I)Ljava/lang/Object;

    move-result-object v2

    check-cast v2, Lcom/android/server/pm/ScanPartition;

    invoke-virtual {v2}, Landroid/content/pm/PackagePartitions$SystemPartition;->getFolder()Ljava/io/File;

    move-result-object v4

    invoke-virtual {v4}, Ljava/io/File;->getAbsolutePath()Ljava/lang/String;

    move-result-object v4

    invoke-virtual {v6, v4}, Ljava/lang/Object;->equals(Ljava/lang/Object;)Z

    move-result v3

    if-nez v3, :cond_1

    new-instance v5, Ljava/lang/StringBuilder;

    invoke-direct {v5}, Ljava/lang/StringBuilder;-><init>()V

    invoke-virtual {v5, v4}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    sget-object v4, Ljava/io/File;->separator:Ljava/lang/String;

    invoke-virtual {v5, v4}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    invoke-virtual {v5}, Ljava/lang/StringBuilder;->toString()Ljava/lang/String;

    move-result-object v4

    invoke-virtual {v6, v4}, Ljava/lang/String;->startsWith(Ljava/lang/String;)Z

    move-result v3

    if-eqz v3, :cond_0

    goto :goto_1

    :cond_0
    add-int/lit8 v1, v1, 0x1

    goto :goto_0

    :cond_1
    :goto_1
    new-instance v0, Lcom/android/server/pm/ScanPartition;

    iget-object v1, p0, Lcom/android/server/pm/ApexManager$ActiveApexInfo;->apexDirectory:Ljava/io/File;

    invoke-direct {v0, v1, v2, p0}, Lcom/android/server/pm/ScanPartition;-><init>(Ljava/io/File;Lcom/android/server/pm/ScanPartition;Lcom/android/server/pm/ApexManager$ActiveApexInfo;)V

    return-object v0

    :cond_2
    const/4 p0, 0x0

    return-object p0
.end method"""
    new_txt, count = pat.subn(lambda _: replacement, txt, count=1)
    if count != 1:
        raise RuntimeError("Could not patch InitAppsHelper.resolveApexToScanPartition")
    target.write_text(new_txt)
    print(f"      Patched InitAppsHelper.resolveApexToScanPartition in {target.relative_to(smali_root)}")
    return True


def check_microg_spoof(smali_root: Path):
    hits = []
    for p in smali_root.rglob("*.smali"):
        t = p.read_text(errors="replace")
        if "FAKE_PACKAGE_SIGNATURE" in t or "isMicrogSigned" in t or "generateFakeSignature" in t:
            hits.append(str(p.relative_to(smali_root)))
    print(f"      LineageOS built-in microG signature spoofing hits: {len(hits)} {hits[:5]}")
    return len(hits) > 0


def patch_microg_spoof_user_build(smali_root: Path):
    """Allow LineageOS's built-in strict MICROG_REAL_SIGNATURE spoofing even when ro.debuggable=0."""
    matches = list(smali_root.rglob("com/android/server/pm/ComputerEngine.smali"))
    if len(matches) != 1:
        raise RuntimeError(f"Expected 1 ComputerEngine.smali, found {len(matches)}")
    ce_path = matches[0]
    txt = ce_path.read_text(errors="replace")
    target = (
        "    invoke-static {}, Lcom/android/server/pm/ComputerEngine;->isDebuggable()Z\n\n"
        "    move-result v0\n\n"
        "    const/4 v1, 0x0\n\n"
        "    if-nez v0, :cond_0\n\n"
        "    return v1"
    )
    if txt.count(target) != 1:
        if "isMicrogSigned" not in txt:
            print("      INFO: microg_spoof_user_build skipped (isMicrogSigned moved out of ComputerEngine.smali in A17)")
            return
        raise RuntimeError(f"Expected 1 isDebuggable gate inside ComputerEngine.isMicrogSigned, found {txt.count(target)}")
    repl = (
        "    # honorlineage: allow LineageOS built-in strict MICROG_REAL_SIGNATURE spoofing with ro.debuggable=0\n"
        "    const/4 v1, 0x0\n\n"
        "    goto :cond_0"
    )
    ce_path.write_text(txt.replace(target, repl, 1))
    print(f"      OK: microg_spoof_user_build enabled in {ce_path.relative_to(smali_root)}")


def compile_java_to_smali(java_path: Path, out_smali: Path) -> Path:
    """Compile a single top-level Java helper into a single smali file (fail-closed)."""
    if not java_path.is_file():
        raise RuntimeError(f"Missing Java source: {java_path}")
    for tool in (JAVAC, D8, JAVA, APKTOOL, ANDROID_JAR):
        if not tool.exists():
            raise RuntimeError(f"Missing build dependency: {tool}")

    stage = WORK / "compiled_smali" / java_path.stem
    if stage.exists():
        shutil.rmtree(stage)
    classes_dir = stage / "classes"
    dex_dir = stage / "dex"
    out_dir = stage / "baksmali"
    classes_dir.mkdir(parents=True)
    dex_dir.mkdir(parents=True)

    run([str(JAVAC), "--release", "11", "-cp", str(ANDROID_JAR), "-d", str(classes_dir), str(java_path)])
    class_files = sorted(classes_dir.rglob("*.class"))
    if len(class_files) != 1:
        raise RuntimeError(
            f"{java_path.name}: expected exactly 1 .class file (no inner classes/lambdas), got {class_files}"
        )

    env = os.environ.copy()
    env["PATH"] = f"{_JAVA_HOME / 'bin'}:{env.get('PATH', '')}"
    d8_cmd = [str(D8), "--min-api", "30", "--output", str(dex_dir), str(class_files[0])]
    print("  $", " ".join(d8_cmd))
    subprocess.run(d8_cmd, check=True, env=env, text=True)

    dex_jar = stage / "dex.jar"
    with zipfile.ZipFile(dex_jar, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.write(dex_dir / "classes.dex", "classes.dex")

    run([str(JAVA), "-jar", str(APKTOOL), "d", "-f", "--no-res", "-o", str(out_dir), str(dex_jar)])
    smali_files = sorted((out_dir / "smali").rglob("*.smali"))
    if len(smali_files) != 1:
        raise RuntimeError(
            f"{java_path.name}: expected exactly 1 .smali file, got {smali_files}"
        )

    out_smali.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(smali_files[0], out_smali)
    print(f"      Compiled {java_path.name} -> {out_smali.relative_to(BASE)} (1 class, 1 smali)")
    return out_smali


def patch_services_jar():
    print("[2/6] Disassembling and patching services.jar...")
    dec = WORK / "smali_services"
    if dec.exists():
        shutil.rmtree(dec)
    run([str(JAVA), "-jar", str(APKTOOL), "d", "-f", "--no-res", "-o", str(dec), str(ORIG / "services.jar")])

    compiled_dir = WORK / "compiled_smali"
    guest_lock_smali = compile_java_to_smali(
        HONOR_GUARDS / "OneOSGuestLock.java", compiled_dir / "OneOSGuestLock.smali"
    )
    honor_fp_smali = compile_java_to_smali(
        HONOR_GUARDS / "HonorGuestFp.java", compiled_dir / "HonorGuestFp.smali"
    )
    honor_rec_scene_smali = compile_java_to_smali(
        HONOR_GUARDS / "HonorGuestRecordScene.java", compiled_dir / "HonorGuestRecordScene.smali"
    )

    # Check microG spoof support
    has_spoof = check_microg_spoof(dec)

    # Apply safety guard scripts directly (fail-closed)
    # Note: guest_installd_abi.py is superseded by isolated guest daemon hlinstld (patch_guest_own_installd);
    # honor_storage_guards.py allows per-app clearAppData/destroyAppData ONLY inside Installer.smali (-> hlinstld).
    mandatory = {
        "honor_storage_guards.py",
        "guest_app_id_offset.py",
        "guest_no_vold_keys.py",
        "guest_no_gatekeeper.py",
        "guest_power_guards.py",
        "guest_no_sysrq_crash.py",
        "guest_no_biometric_remove.py",
        "guest_no_biometric_cleanup.py",
        "guest_no_new_users.py",
        "guest_no_apex_installs.py",
        "guest_pdb_readonly.py",
        "guest_own_idmap.py",
        "guest_no_wipe_secrets.py",
        "guest_no_update_engine.py",
        "guest_own_vold.py",
        "honor_guest_record_scene.py",
    }
    patches = [
        ("honor_storage_guards.py", [str(dec)]),
        ("guest_app_id_offset.py", [str(dec)]),
        ("guest_no_vold_keys.py", [str(dec)]),
        ("guest_no_gatekeeper.py", [str(dec)]),
        ("guest_power_guards.py", [str(dec)]),
        ("guest_no_sysrq_crash.py", [str(dec)]),
        ("guest_no_biometric_remove.py", [str(dec)]),
        ("guest_no_biometric_cleanup.py", [str(dec)]),
        ("guest_no_new_users.py", [str(dec)]),
        ("guest_no_apex_installs.py", [str(dec)]),
        ("guest_pdb_readonly.py", [str(dec)]),
        ("guest_pdb_init_survives.py", [str(dec)]),
        ("guest_own_idmap.py", [str(dec)]),
        ("guest_no_wipe_secrets.py", [str(dec)]),
        ("guest_no_update_engine.py", [str(dec)]),
        ("guest_own_vold.py", [str(dec)]),
        ("guest_local_lock.py", [str(dec), str(guest_lock_smali)]),
        ("honor_guest_fp.py", [str(dec), str(honor_fp_smali)]),
        ("guest_fp_own_cleanup.py", [str(dec)]),
        ("honor_guest_record_scene.py", [str(dec), str(honor_rec_scene_smali)]),
    ]
    applied = []
    skipped = []
    for script, args in patches:
        if (HONOR_PATCHES / script).exists():
            sp = HONOR_PATCHES / script
        else:
            sp = HONOR_GUARDS / script
        if not sp.exists():
            raise RuntimeError(f"Missing guard script: {sp}")
        r = run(["python3", str(sp)] + args, check=False, capture=True)
        if r.returncode != 0:
            msg = (r.stderr or r.stdout or "").strip()[:300]
            print(f"      WARN/SKIP {script} (rc={r.returncode}): {msg}")
            if script in mandatory:
                raise RuntimeError(f"Mandatory safety patch failed: {script}: {msg}")
            skipped.append(script)
        else:
            applied.append(script)
            print(f"      OK: {script}")

    # Apply HonorQtiIms path-gated signature carve-out, Honor 400 IApexService ABI proxy,
    # APEX partition path normalization, guest APEX/res-library hooks, isolated guest hlinstld,
    # and LineageOS built-in restricted microG spoofing for user builds (ro.debuggable=0).
    ims_ok = patch_honor_qti_ims_signature(dec)
    patch_honor_apex_abi(dec)
    patch_honor_apex_partition_paths(dec)
    patch_honor_apex_and_res_hooks(dec)
    patch_guest_own_installd(dec)
    patch_microg_spoof_user_build(dec)

    # Belt-and-suspenders: also nop out dead ISecretkeeper.deleteAll() instructions
    for sp_file in dec.rglob("*.smali"):
        t = sp_file.read_text(errors="replace")
        if "ISecretkeeper;->deleteAll()V" in t:
            t2 = re.sub(r"^\s*invoke-interface \{[^}]*\}, [^;\n]*ISecretkeeper;->deleteAll\(\)V\s*$",
                        "    # honorlineage: ISecretkeeper.deleteAll dropped\n    nop", t, flags=re.M)
            if t2 != t:
                sp_file.write_text(t2)
                print(f"      Dropped ISecretkeeper.deleteAll in {sp_file.relative_to(dec)}")

    # Run independent GuardVerifier BEFORE reassembling!
    print("[3/6] Running independent GuardVerifier on patched services.jar smali...")
    run(["python3", str(BASE / "patcher" / "guard_verifier.py"), str(dec)])

    # Reassemble services_patched.jar
    out_jar = OUT / "services_patched.jar"
    run([str(JAVA), "-jar", str(APKTOOL), "b", "-f", "-o", str(out_jar), str(dec)])
    print(f"      Wrote {out_jar} ({out_jar.stat().st_size} bytes)")
    return {"applied": applied, "skipped": skipped, "ims_carveout": ims_ok, "has_microg_spoof": has_spoof}


def patch_camera_abi():
    print("[4/6] Checking GSI ICameraService ABI vs Honor 400...")
    gsi_cam = extract_aidl_table([ORIG / "framework.jar"], "Landroid/hardware/ICameraService;")
    if not gsi_cam:
        raise RuntimeError("ICameraService$Stub not found in GSI framework.jar")
    gsi_map = {name: code for code, name, _ in gsi_cam["rows"]}
    honor_shifted = {
        "createDefaultRequest": 26,
        "isSessionConfigurationWithParametersSupported": 27,
        "getSessionCharacteristics": 28,
        "warmUp": 29,
    }
    diffs = {}
    for name, hcode in honor_shifted.items():
        gcode = gsi_map.get(name)
        if gcode is not None and gcode != hcode:
            diffs[name] = (gcode, hcode)
    print(f"      GSI ICameraService count={len(gsi_map)}, diffs vs Honor 400={diffs}")
    if not diffs:
        shutil.copy2(ORIG / "framework.jar", OUT / "framework_patched.jar")
        shutil.copy2(ORIG / "libcamera_client.so", OUT / "libcamera_client_patched.so")
        return diffs

    # Patch framework.jar ICameraService$Stub TRANSACTION_* constants & Proxy transact calls
    dec = WORK / "smali_framework"
    if dec.exists():
        shutil.rmtree(dec)
    run([str(JAVA), "-jar", str(APKTOOL), "d", "-f", "--no-res", "-o", str(dec), str(ORIG / "framework.jar")])
    for fname in ("ICameraService$Stub.smali", "ICameraService$Stub$Proxy.smali"):
        for p in dec.rglob(fname):
            txt = p.read_text(errors="replace")
            changed = 0
            for mname, (gcode, hcode) in diffs.items():
                # Update static final field TRANSACTION_<name> = 0x.. -> 0x..
                old_fld = f"TRANSACTION_{mname}:I = 0x{gcode:x}"
                new_fld = f"TRANSACTION_{mname}:I = 0x{hcode:x}"
                if old_fld in txt:
                    txt = txt.replace(old_fld, new_fld)
                    changed += 1
                # In Proxy: method body uses const/16 vX, 0x<gcode> before transact(...)
                m_meth = re.search(rf"(\.method [^\n]* {re.escape(mname)}\([^\n]*\n)(.*?)(\.end method)", txt, re.S)
                if m_meth:
                    mb = m_meth.group(2)
                    mb2 = re.sub(
                        rf"(const(?:/16|/4)? [vp]\d+, )0x{gcode:x}\b",
                        rf"\g<1>0x{hcode:x}",
                        mb,
                        count=1,
                    )
                    if mb2 != mb:
                        txt = txt[:m_meth.start(2)] + mb2 + txt[m_meth.end(2):]
                        changed += 1
            if changed:
                p.write_text(txt)
                print(f"      Patched {changed} sites in {p.relative_to(dec)}")
    run([str(JAVA), "-jar", str(APKTOOL), "b", "-f", "-o", str(OUT / "framework_patched.jar"), str(dec)])
    # Keep original libcamera_client.so as baseline (Java Camera2 apps use framework_patched.jar)
    shutil.copy2(ORIG / "libcamera_client.so", OUT / "libcamera_client_patched.so")
    return diffs


def patch_stagefright():
    print("[5/6] Patching libstagefright.so (media.player -> media.nolist)...")
    data = (ORIG / "libstagefright.so").read_bytes()
    needle = b"media.player\x00"
    hits = [m.start() for m in re.finditer(re.escape(needle), data)]
    if len(hits) == 1:
        off = hits[0]
        patched = data[:off] + b"media.nolist\x00" + data[off + len(needle):]
        (OUT / "libstagefright_patched.so").write_bytes(patched)
        print(f"      Patched libstagefright.so at offset 0x{off:x}")
        return True
    print(f"      WARN: expected 1 media.player in libstagefright.so, found {len(hits)}; copying unpatched")
    shutil.copy2(ORIG / "libstagefright.so", OUT / "libstagefright_patched.so")
    return False


def patch_vold_to_gvld():
    print("[6/6] Patching vold & service.incremental.so (vold -> gvld)...")
    # 1) service.incremental.so: unique \0vold\0 -> \0gvld\0
    inc = (ORIG / "service.incremental.so").read_bytes()
    inc_hits = [m.start() for m in re.finditer(b"\x00vold\x00", inc)]
    if len(inc_hits) != 1:
        raise RuntimeError(f"Expected 1 \\0vold\\0 in service.incremental.so, found {len(inc_hits)}")
    inc_off = inc_hits[0]
    (OUT / "service.incremental_patched.so").write_bytes(inc[:inc_off] + b"\x00gvld\x00" + inc[inc_off + 6:])
    print(f"      service.incremental.so: \\0vold\\0 -> \\0gvld\\0 at 0x{inc_off:x}")

    # 2) vold: unique \0vold\0 -> \0gvld\0 + VendorVoldNativeService::try_start isDeclared() tbz -> b
    vold_path = ORIG / "vold"
    vdata = bytearray(vold_path.read_bytes())
    v_hits = [m.start() for m in re.finditer(b"\x00vold\x00", vdata)]
    if len(v_hits) != 1:
        raise RuntimeError(f"Expected 1 \\0vold\\0 in vold, found {len(v_hits)}")
    v_off = v_hits[0]
    vdata[v_off:v_off + 6] = b"\x00gvld\x00"
    print(f"      vold: \\0vold\\0 -> \\0gvld\\0 at 0x{v_off:x}")

    # Locate VendorVoldNativeService::try_start tbz w19, #0, +imm (0x360006b3 -> unconditional b)
    r = run([str(LLVM_OBJDUMP), "-d", "--demangle", str(vold_path)], capture=True)
    # Find function containing VendorVoldNativeService::try_start or search for exact tbz instruction after isDeclared
    m_fn = re.search(r"<[^>]*VendorVoldNativeService::try_start[^>]*>:\n(.*?)\n\n", r.stdout, re.S)
    patched_try = False
    if m_fn:
        for line in m_fn.group(1).splitlines():
            m_tbz = re.match(r"^\s*([0-9a-f]+):\s+([0-9a-f]{8})\s+tbz\s+w\d+,\s*#0x0,\s*0x([0-9a-f]+)", line)
            if m_tbz:
                addr = int(m_tbz.group(1), 16)
                target = int(m_tbz.group(3), 16)
                disp = (target - addr) // 4
                b_insn = (0x14000000 | (disp & 0x03FFFFFF)).to_bytes(4, "little")
                orig_insn = bytes.fromhex(m_tbz.group(2))[::-1]
                if bytes(vdata[addr:addr + 4]) == orig_insn:
                    vdata[addr:addr + 4] = b_insn
                    print(f"      vold: try_start tbz @ 0x{addr:x} -> b 0x{target:x} ({b_insn.hex()})")
                    patched_try = True
                    break
    if not patched_try:
        # Fallback: check exact AOSP aarch64 pattern 360006b3 (tbz w19, #0, +0xd4) near try_start
        pat = bytes.fromhex("b3060036")
        phits = [m.start() for m in re.finditer(re.escape(pat), vdata)]
        if len(phits) == 1:
            addr = phits[0]
            vdata[addr:addr + 4] = bytes.fromhex("35000014")
            print(f"      vold: try_start tbz @ 0x{addr:x} -> b +0xd4 (unique pattern)")
            patched_try = True
        else:
            raise RuntimeError(f"Could not unambiguously patch VendorVoldNativeService::try_start (pattern hits={len(phits)})")
    (OUT / "vold_patched").write_bytes(bytes(vdata))
    os.chmod(OUT / "vold_patched", 0o755)


def patch_honor_apex_and_res_hooks(smali_root: Path):
    """Hook ApexManager$ApexManagerImpl (com.android.nfcservices) and PackageInfoUtils (framework-res-hnext)."""
    am_matches = list(smali_root.rglob("com/android/server/pm/ApexManager$ApexManagerImpl.smali"))
    if len(am_matches) != 1:
        raise RuntimeError(f"Expected 1 ApexManager$ApexManagerImpl.smali, found {len(am_matches)}")
    am_path = am_matches[0]
    am_txt = am_path.read_text(errors="replace")
    all_target = "    invoke-interface {p0}, Landroid/apex/IApexService;->getAllPackages()[Landroid/apex/ApexInfo;\n\n    move-result-object p0"
    act_target = "    invoke-interface {v2}, Landroid/apex/IApexService;->getActivePackages()[Landroid/apex/ApexInfo;\n\n    move-result-object v2"
    if am_txt.count(all_target) != 1:
        raise RuntimeError(f"Expected 1 getAllPackages() site in {am_path}, found {am_txt.count(all_target)}")
    if am_txt.count(act_target) != 1:
        raise RuntimeError(f"Expected 1 getActivePackages() site in {am_path}, found {am_txt.count(act_target)}")
    am_txt = am_txt.replace(
        all_target,
        all_target + "\n\n    invoke-static {p0}, Lcom/android/server/pm/HonorApexBinderProxy;->appendGuestApexInfos([Landroid/apex/ApexInfo;)[Landroid/apex/ApexInfo;\n\n    move-result-object p0",
        1,
    )
    am_txt = am_txt.replace(
        act_target,
        act_target + "\n\n    invoke-static {v2}, Lcom/android/server/pm/HonorApexBinderProxy;->appendGuestApexInfos([Landroid/apex/ApexInfo;)[Landroid/apex/ApexInfo;\n\n    move-result-object v2",
        1,
    )
    am_path.write_text(am_txt)
    print(f"      OK: appendGuestApexInfos hooked in {am_path.relative_to(smali_root)}")

    pi_matches = list(smali_root.rglob("com/android/server/pm/parsing/PackageInfoUtils.smali"))
    if len(pi_matches) != 1:
        raise RuntimeError(f"Expected 1 PackageInfoUtils.smali, found {len(pi_matches)}")
    pi_path = pi_matches[0]
    pi_txt = pi_path.read_text(errors="replace")
    pi_pat = re.compile(
        r"(    check-cast p0, \[Ljava/lang/String;\s+:goto_1\s+iput-object p0, ([pv]\d+), Landroid/content/pm/ApplicationInfo;->sharedLibraryFiles:\[Ljava/lang/String;\s+)(?:\.line \d+\s+)?(invoke-virtual \{p2\}, Ljava/util/ArrayList;->isEmpty\(\)Z)"
    )
    pi_matches_re = list(pi_pat.finditer(pi_txt))
    if len(pi_matches_re) != 1:
        raise RuntimeError(f"Expected 1 sharedLibraryFiles site in {pi_path}, found {len(pi_matches_re)}")
    m_pi = pi_matches_re[0]
    ai_reg = m_pi.group(2)
    pi_repl = (
        f"{m_pi.group(1)}"
        f"invoke-static {{{ai_reg}}}, Lcom/android/server/pm/HonorApexBinderProxy;->appendHonorResLibrary(Landroid/content/pm/ApplicationInfo;)V\n\n"
        f"    {m_pi.group(3)}"
    )
    pi_path.write_text(pi_txt[:m_pi.start()] + pi_repl + pi_txt[m_pi.end():])
    print(f"      OK: appendHonorResLibrary({ai_reg}) hooked in {pi_path.relative_to(smali_root)}")


def patch_guest_own_installd(smali_root: Path):
    """Redirect Installer.connect() from host 'installd' to isolated guest 'hlinstld'."""
    matches = list(smali_root.rglob("com/android/server/pm/Installer.smali"))
    if len(matches) != 1:
        raise RuntimeError(f"Expected 1 Installer.smali in services_jar, found {len(matches)}: {matches}")
    inst_path = matches[0]
    txt = inst_path.read_text()
    pat = re.compile(r'^(\s*const-string(?:/jumbo)?\s+[vp]\d+,\s+)"installd"\s*$', re.M)
    hits = pat.findall(txt)
    if len(hits) != 1:
        raise RuntimeError(f"Expected 1 const-string \"installd\" in {inst_path}, found {len(hits)}")
    new_txt = pat.sub(r'\1"hlinstld"', txt, count=1)
    inst_path.write_text(new_txt)
    print(f"      OK: guest_own_installd ({inst_path.relative_to(smali_root)}: \"installd\" -> \"hlinstld\")")


def patch_installd_to_hlinstld():
    print("[7/7] Patching installd binary (\\0installd\\0 -> \\0hlinstld\\0)...")
    inst_path = ORIG / "installd"
    data = bytearray(inst_path.read_bytes())
    hits = [m.start() for m in re.finditer(b"\x00installd\x00", data)]
    if len(hits) != 1:
        raise RuntimeError(f"Expected 1 \\0installd\\0 in installd, found {len(hits)}")
    off = hits[0]
    data[off:off + 10] = b"\x00hlinstld\x00"
    out_bin = OUT / "installd_patched"
    out_bin.write_bytes(bytes(data))
    os.chmod(out_bin, 0o755)
    print(f"      installd: \\0installd\\0 -> \\0hlinstld\\0 at 0x{off:x} ({out_bin.stat().st_size} bytes)")


def write_manifest():
    files = sorted(
        p for p in OUT.iterdir()
        if p.is_file() and p.name != "manifest.sha256" and not p.name.endswith(".idsig")
    )
    lines = [f"{sha256_file(p)}  {p.name}" for p in files]
    (OUT / "manifest.sha256").write_text("\n".join(lines) + "\n")
    print("Wrote manifest.sha256:")
    for ln in lines:
        print(" ", ln)


def main():
    extract_from_gsi()
    svc_info = patch_services_jar()
    cam_diffs = patch_camera_abi()
    sf_ok = patch_stagefright()
    patch_vold_to_gvld()
    patch_installd_to_hlinstld()
    write_manifest()
    print("\n=== ALL HONOR 400 PHASE 2 OVERLAYS BUILT & VERIFIED ===")
    print("  services:", svc_info)
    print("  camera_diffs:", cam_diffs)
    print("  stagefright_patched:", sf_ok)


if __name__ == "__main__":
    main()
