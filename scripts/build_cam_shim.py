#!/usr/bin/env python3
"""Build honor_cam_shim.jar & framework_magic_patched.jar cleanly sanitized for LineageOS 23.2 GSI."""
import os
import re
import shutil
import struct
import subprocess
import zipfile
from collections import deque

BASE = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
_HOME = os.path.expanduser("~")
_JAVA_HOME = os.environ.get("JAVA_HOME", os.path.join(_HOME, ".local", "opt", "jdk21"))
_SDK_ROOT = os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME") or os.path.join(_HOME, ".local", "opt", "android-sdk")
_BT_VER = os.environ.get("ANDROID_BUILD_TOOLS_VER", "37.0.0")
_API = os.environ.get("ANDROID_API", "37.0")
_SDK_INT = os.environ.get("ANDROID_SDK_INT", _API.split(".")[0])
JAVA = os.path.join(_JAVA_HOME, "bin", "java")
JAVAC = os.path.join(_JAVA_HOME, "bin", "javac")
D8 = os.path.join(_SDK_ROOT, "build-tools", _BT_VER, "d8")
ANDROID_JAR = os.path.join(_SDK_ROOT, "platforms", f"android-{_API}", "android.jar")
ZIPALIGN = os.path.join(_SDK_ROOT, "build-tools", _BT_VER, "zipalign")
APKTOOL_JAR = os.environ.get("APKTOOL_JAR", os.path.join(BASE, "tools", "patch", "apktool.jar"))
HOST_FW = os.path.join(BASE, "host_dump", "framework", "framework.jar")
HOST_MAGIC = os.path.join(BASE, "host_dump", "framework", "framework-magic.jar")
GSI_FW = os.path.join(BASE, "work", "orig", "framework.jar")
HOST_SMALI = os.path.join(BASE, "work", "host_fw_smali")
MAGIC_SMALI = os.path.join(BASE, "work", "framework_magic_smali")
MAGIC_PATCHED_PKG = os.path.join(BASE, "work", "framework_magic_patched_pkg")
SHIM_SMALI = os.path.join(BASE, "work", "cam_shim_pkg")
OUT_SHIM = os.path.join(BASE, "out", "honor_cam_shim.jar")
OUT_MAGIC = os.path.join(BASE, "out", "framework_magic_patched.jar")

CAM_BINS = [p for p in [
    os.path.join(BASE, "host_dump", "apps", "HnCamera2.apk"),
    os.path.join(BASE, "host_dump", "apps", "HnCameraExtension.apk"),
    HOST_MAGIC,
    os.path.join(BASE, "host_dump", "framework", "camera.extensions.honor.impl.jar"),
    os.path.join(BASE, "host_dump", "system_ext_framework", "postcamera.jar"),
    os.path.join(BASE, "host_dump", "system_ext_framework", "cameramedium.jar"),
    os.path.join(BASE, "host_dump", "system_ext_framework", "dms.jar"),
] if os.path.isfile(p)]

TYPE_RE = re.compile(rb"L[a-zA-Z0-9_/$]+;")
FIELD_REF_RE = re.compile(r"(L[a-zA-Z0-9_/$]+;->[A-Za-z0-9_$<>-]+:[A-Za-z0-9_/$;\[]+)")
METHOD_REF_RE = re.compile(r"(L[a-zA-Z0-9_/$]+;->[A-Za-z0-9_$<>-]+\([^\)]*\)[A-Za-z0-9_/$;\[]+)")
METHOD_HDR_RE = re.compile(r"^\.method\s+([^\n]+?)\s+([^\s(]+)\(([^\)]*)\)(\S+)")


def read_uleb(data, p):
    res, shift = 0, 0
    while True:
        b = data[p]
        p += 1
        res |= (b & 0x7F) << shift
        if not (b & 0x80):
            break
        shift += 7
    return res, p


def parse_dex_full(path):
    """Return (defined_classes, defined_fields, defined_methods, ref_fields, ref_methods)."""
    classes, fields_set, methods_set = set(), set(), set()
    ref_fields, ref_methods = set(), set()
    with zipfile.ZipFile(path) as zf:
        for dn in sorted(n for n in zf.namelist() if n.endswith(".dex")):
            data = zf.read(dn)
            ss, so = struct.unpack_from("<II", data, 56)
            ts, to = struct.unpack_from("<II", data, 64)
            ps, po = struct.unpack_from("<II", data, 72)
            fs, fo = struct.unpack_from("<II", data, 80)
            ms, mo = struct.unpack_from("<II", data, 88)
            cs, co = struct.unpack_from("<II", data, 96)
            strings = []
            for i in range(ss):
                p = struct.unpack_from("<I", data, so + i * 4)[0]
                while data[p] & 0x80:
                    p += 1
                p += 1
                strings.append(data[p : data.index(b"\x00", p)].decode("utf-8", errors="replace"))
            types = [strings[struct.unpack_from("<I", data, to + i * 4)[0]] for i in range(ts)]
            protos = []
            for i in range(ps):
                _, r, p_off = struct.unpack_from("<III", data, po + i * 12)
                params = []
                if p_off:
                    sz = struct.unpack_from("<I", data, p_off)[0]
                    params = [types[struct.unpack_from("<H", data, p_off + 4 + j * 2)[0]] for j in range(sz)]
                protos.append(f"({''.join(params)}){types[r]}")
            fields = []
            for i in range(fs):
                c, t, n = struct.unpack_from("<HHI", data, fo + i * 8)
                tup = (types[c], strings[n], types[t])
                fields.append(tup)
                ref_fields.add(tup)
            methods = []
            for i in range(ms):
                c, p, n = struct.unpack_from("<HHI", data, mo + i * 8)
                tup = (types[c], strings[n], protos[p])
                methods.append(tup)
                ref_methods.add(tup)
            for i in range(cs):
                c_idx, _, _, _, _, _, cdata_off, _ = struct.unpack_from("<IIIIIIII", data, co + i * 32)
                classes.add(types[c_idx])
                if cdata_off:
                    p = cdata_off
                    sf, p = read_uleb(data, p)
                    inf, p = read_uleb(data, p)
                    dm, p = read_uleb(data, p)
                    vm, p = read_uleb(data, p)
                    idx = 0
                    for _ in range(sf):
                        d, p = read_uleb(data, p)
                        idx += d
                        _, p = read_uleb(data, p)
                        fields_set.add(fields[idx])
                    idx = 0
                    for _ in range(inf):
                        d, p = read_uleb(data, p)
                        idx += d
                        _, p = read_uleb(data, p)
                        fields_set.add(fields[idx])
                    idx = 0
                    for _ in range(dm):
                        d, p = read_uleb(data, p)
                        idx += d
                        _, p = read_uleb(data, p)
                        _, p = read_uleb(data, p)
                        methods_set.add(methods[idx])
                    idx = 0
                    for _ in range(vm):
                        d, p = read_uleb(data, p)
                        idx += d
                        _, p = read_uleb(data, p)
                        _, p = read_uleb(data, p)
                        methods_set.add(methods[idx])
    return classes, fields_set, methods_set, ref_fields, ref_methods


def ensure_disassembled(jar_path, out_dir):
    marker = os.path.join(out_dir, "apktool.yml")
    if os.path.isfile(marker) and os.path.isdir(os.path.join(out_dir, "smali")):
        print(f"==> Reusing existing {out_dir}")
        return
    print(f"==> Disassembling {os.path.basename(jar_path)} -> {out_dir}")
    subprocess.run(
        [JAVA, "-jar", APKTOOL_JAR, "d", "--no-res", "-f", jar_path, "-o", out_dir],
        check=True,
    )


def build_and_zipalign(pkg_dir, out_jar):
    subprocess.run(
        [JAVA, "-jar", APKTOOL_JAR, "b", "-f", pkg_dir, "-o", out_jar],
        check=True,
    )
    aligned = out_jar + ".aligned"
    subprocess.run([ZIPALIGN, "-f", "-p", "4", out_jar, aligned], check=True)
    os.replace(aligned, out_jar)
    os.chmod(out_jar, 0o644)


def make_stub_body(ret_type):
    if ret_type == "V":
        return "    .locals 0\n\n    return-void\n"
    if ret_type in ("J", "D"):
        return "    .locals 2\n\n    const-wide/16 v0, 0x0\n\n    return-wide v0\n"
    if ret_type.startswith("L") or ret_type.startswith("["):
        return "    .locals 1\n\n    const/4 v0, 0x0\n\n    return-object v0\n"
    return "    .locals 1\n\n    const/4 v0, 0x0\n\n    return v0\n"


def sanitize_method_block(block, dead_field_strs, dead_method_strs, counts):
    lines = block.splitlines(keepends=True)
    hdr = lines[0]
    m = METHOD_HDR_RE.match(hdr.strip())
    if not m:
        return block
    qualifiers, mname, _, ret_type = m.groups()
    q_tokens = qualifiers.split()
    if "abstract" in q_tokens or "native" in q_tokens:
        return block

    body_text = "".join(lines[1:-1])
    has_dead = any(f in dead_field_strs for f in FIELD_REF_RE.findall(body_text)) or any(
        mt in dead_method_strs for mt in METHOD_REF_RE.findall(body_text)
    )
    if not has_dead:
        return block

    # Keep parameter/annotation prologue lines right before instructions
    if mname == "<clinit>":
        counts["clinit"] += 1
        return f"{hdr}{make_stub_body('V')}.end method\n"

    if mname == "<init>":
        counts["init"] += 1
        # Keep super/this <init> call intact, wrap the remainder in try/catch(Throwable)
        new_lines = [hdr]
        locals_idx = None
        init_call_idx = None
        for idx, ln in enumerate(lines[1:-1], start=1):
            st = ln.strip()
            if locals_idx is None and st.startswith(".locals "):
                locals_idx = len(new_lines)
                nloc = int(st.split()[1])
                if nloc < 1:
                    ln = "    .locals 1\n"
            if init_call_idx is None and st.startswith("invoke-direct") and "-><init>(" in st:
                init_call_idx = len(new_lines)
            new_lines.append(ln)

        if init_call_idx is not None and ":hl_init_try_s" not in body_text:
            # Wrap everything after super.<init>() and before trailing .end method
            prefix = new_lines[: init_call_idx + 1]
            suffix = new_lines[init_call_idx + 1 :]
            # Strip trailing return-void from suffix if any, we emit return-void cleanly
            wrapped = (
                prefix
                + ["    :hl_init_try_s\n"]
                + suffix
                + [
                    "    :hl_init_try_e\n",
                    "    return-void\n",
                    "    :hl_init_catch\n",
                    "    move-exception v0\n",
                    "    return-void\n",
                    "    .catch Ljava/lang/Throwable; {:hl_init_try_s .. :hl_init_try_e} :hl_init_catch\n",
                    ".end method\n",
                ]
            )
            return "".join(wrapped)
        return f"{hdr}{make_stub_body('V')}.end method\n"

    counts["regular"] += 1
    # Preserve .param / .annotation / .end param blocks cleanly when replacing method body
    kept_meta = []
    in_ann = False
    in_param = False
    for ln in lines[1:-1]:
        st = ln.strip()
        if st.startswith(".param "):
            in_param = True
            kept_meta.append(ln)
        elif st == ".end param" and in_param:
            in_param = False
            kept_meta.append(ln)
        elif st.startswith(".annotation "):
            in_ann = True
            kept_meta.append(ln)
        elif in_ann:
            kept_meta.append(ln)
            if st == ".end annotation":
                in_ann = False
    meta_str = "".join(kept_meta)
    return f"{hdr}{make_stub_body(ret_type)}{meta_str}.end method\n"


def sanitize_smali_tree(pkg_dir, dead_field_strs, dead_method_strs, label):
    counts = {"regular": 0, "clinit": 0, "init": 0, "files": 0}
    method_re = re.compile(r"(?ms)^\.method [^\n]*\n.*?^\.end method\n?")
    for dirpath, _, filenames in os.walk(pkg_dir):
        for fn in filenames:
            if not fn.endswith(".smali"):
                continue
            p = os.path.join(dirpath, fn)
            with open(p, "r", encoding="utf-8", errors="replace") as f:
                txt = f.read()
            changed = False

            def repl(match):
                nonlocal changed
                orig = match.group(0)
                if not orig.endswith("\n"):
                    orig += "\n"
                patched = sanitize_method_block(orig, dead_field_strs, dead_method_strs, counts)
                if patched != orig:
                    changed = True
                return patched

            new_txt = method_re.sub(repl, txt)
            if changed:
                counts["files"] += 1
                with open(p, "w", encoding="utf-8") as f:
                    f.write(new_txt)
    print(f"==> Sanitized {label}: files={counts['files']}, regular={counts['regular']}, clinit={counts['clinit']}, init={counts['init']}")
    return counts


def rewrite_system_resources(smali_root: str, label: str) -> int:
    old = "invoke-static {}, Landroid/content/res/Resources;->getSystem()Landroid/content/res/Resources;"
    new = "invoke-static {}, Lcom/hihonor/honorlineage/HonorCamResHelper;->getSystemResources()Landroid/content/res/Resources;"
    total = 0
    for dirpath, _, filenames in os.walk(smali_root):
        for fn in filenames:
            if not fn.endswith(".smali") or fn.startswith("HonorCamResHelper"):
                continue
            p = os.path.join(dirpath, fn)
            with open(p, "r", encoding="utf-8", errors="replace") as f:
                txt = f.read()
            cnt = txt.count(old)
            if cnt:
                total += cnt
                with open(p, "w", encoding="utf-8") as f:
                    f.write(txt.replace(old, new))
    print(f"==> Rewrote Resources.getSystem() in {label}: sites={total}")
    return total


def write_res_helper(smali_root: str) -> None:
    helper_java = os.path.join(os.path.dirname(__file__), "HonorCamResHelper.java")
    tmp_dir = os.path.join(BASE, "work", "cam_res_helper_build")
    cls_dir = os.path.join(tmp_dir, "classes")
    dex_jar = os.path.join(tmp_dir, "helper.jar")
    dec_dir = os.path.join(tmp_dir, "smali")
    if os.path.exists(tmp_dir):
        shutil.rmtree(tmp_dir)
    os.makedirs(cls_dir, exist_ok=True)
    subprocess.run(
        [JAVAC, "--release", "17", "-cp", ANDROID_JAR, "-d", cls_dir, helper_java],
        check=True,
    )
    class_files = []
    for dp, _, fns in os.walk(cls_dir):
        for fn in fns:
            if fn.endswith(".class"):
                class_files.append(os.path.join(dp, fn))
    d8_env = os.environ.copy()
    d8_env["PATH"] = f"{os.path.join(_JAVA_HOME, 'bin')}:{d8_env.get('PATH', '')}"
    subprocess.run(
        [D8, "--min-api", _SDK_INT, "--lib", ANDROID_JAR, "--output", dex_jar, *class_files],
        check=True,
        env=d8_env,
    )
    subprocess.run(
        [JAVA, "-jar", APKTOOL_JAR, "d", "-f", "--no-res", "-o", dec_dir, dex_jar],
        check=True,
    )
    src_pkg = os.path.join(dec_dir, "smali", "com", "hihonor", "honorlineage")
    dst_pkg = os.path.join(smali_root, "smali", "com", "hihonor", "honorlineage")
    os.makedirs(dst_pkg, exist_ok=True)
    copied = []
    for fn in sorted(os.listdir(src_pkg)):
        if fn.startswith("HonorCamResHelper") and fn.endswith(".smali"):
            shutil.copy2(os.path.join(src_pkg, fn), os.path.join(dst_pkg, fn))
            copied.append(fn)
    print(f"==> Compiled HonorCamResHelper smali files: {copied}")


def guard_honor_services(smali_root: str, label: str) -> int:
    method_re = re.compile(r"(?ms)^\.method [^\n]*\n.*?^\.end method\n?")
    ret_obj_re = re.compile(r"^([ \t]*)return-object\s+([vp]\d+)\s*$")
    guarded = 0
    for dirpath, _, filenames in os.walk(smali_root):
        for fn in filenames:
            if not fn.endswith(".smali") or fn.startswith("HonorCamResHelper"):
                continue
            p = os.path.join(dirpath, fn)
            with open(p, "r", encoding="utf-8", errors="replace") as f:
                txt = f.read()
            if "getService()" not in txt:
                continue

            def repl(match):
                nonlocal guarded
                block = match.group(0)
                if not block.endswith("\n"):
                    block += "\n"
                lines = block.splitlines(keepends=True)
                hdr = lines[0]
                m = METHOD_HDR_RE.match(hdr.strip())
                if not m:
                    return block
                qualifiers, mname, params, ret_type = m.groups()
                q_tokens = qualifiers.split()
                if (
                    mname != "getService"
                    or params != ""
                    or "abstract" in q_tokens
                    or "native" in q_tokens
                    or not ret_type.startswith("L")
                    or ("IHw" not in ret_type and "IHn" not in ret_type)
                ):
                    return block

                out_lines = [hdr]
                idx = 0
                changed_method = False
                for ln in lines[1:]:
                    rm = ret_obj_re.match(ln.rstrip("\r\n"))
                    if rm:
                        ind, reg = rm.groups()
                        lbl = f":hl_srv_ret_{idx}"
                        idx += 1
                        changed_method = True
                        out_lines.append(f"{ind}if-nez {reg}, {lbl}\n\n")
                        out_lines.append(f"{ind}const-class {reg}, {ret_type}\n\n")
                        out_lines.append(
                            f"{ind}invoke-static/range {{{reg} .. {reg}}}, Lcom/hihonor/honorlineage/HonorCamResHelper;->getNoOpProxy(Ljava/lang/Class;)Ljava/lang/Object;\n\n"
                        )
                        out_lines.append(f"{ind}move-result-object {reg}\n\n")
                        out_lines.append(f"{ind}check-cast {reg}, {ret_type}\n\n")
                        out_lines.append(f"{ind}{lbl}\n")
                        out_lines.append(ln)
                    else:
                        out_lines.append(ln)
                if changed_method:
                    guarded += 1
                    return "".join(out_lines)
                return block

            new_txt = method_re.sub(repl, txt)
            if new_txt != txt:
                with open(p, "w", encoding="utf-8") as f:
                    f.write(new_txt)
    print(f"==> Guarded Honor getService() methods in {label}: methods={guarded}")
    return guarded


RUNTIME_NATIVE_FILES = {
    "HwLog.smali",
    "Jlog.smali",
    "HWExtDeviceManager.smali",
    "HWExtDeviceManager$DeviceEventQueue.smali",
    "FrameAwareSchedImpl.smali",
    "RtgSchedImpl.smali",
    "VipSchedImpl.smali",
}


def stub_runtime_natives(smali_root: str, label: str) -> int:
    method_re = re.compile(r"(?ms)^\.method [^\n]*\n.*?^\.end method\n?")
    stubbed = 0
    for dirpath, _, filenames in os.walk(smali_root):
        for fn in filenames:
            if fn not in RUNTIME_NATIVE_FILES:
                continue
            p = os.path.join(dirpath, fn)
            with open(p, "r", encoding="utf-8", errors="replace") as f:
                txt = f.read()

            def repl(match):
                nonlocal stubbed
                block = match.group(0)
                if not block.endswith("\n"):
                    block += "\n"
                lines = block.splitlines(keepends=True)
                hdr = lines[0]
                m = METHOD_HDR_RE.match(hdr.strip())
                if not m:
                    return block
                qualifiers, _mname, _, ret_type = m.groups()
                if "native" not in qualifiers.split():
                    return block
                new_hdr = re.sub(r"\bnative\s+", "", hdr, count=1)
                kept_meta = []
                in_ann = False
                for ln in lines[1:-1]:
                    st = ln.strip()
                    if st.startswith(".param "):
                        kept_meta.append(ln)
                    elif st.startswith(".annotation "):
                        in_ann = True
                        kept_meta.append(ln)
                    elif in_ann:
                        kept_meta.append(ln)
                        if st == ".end annotation":
                            in_ann = False
                meta_str = "".join(kept_meta)
                stubbed += 1
                return f"{new_hdr}{make_stub_body(ret_type)}{meta_str}.end method\n"

            new_txt = method_re.sub(repl, txt)
            if new_txt != txt:
                with open(p, "w", encoding="utf-8") as f:
                    f.write(new_txt)
    print(f"==> Stubbed runtime natives in {label}: methods={stubbed}")
    return stubbed


def parse_dex_supers(path: str) -> dict[str, str]:
    """Return {class_desc: super_desc} from DEX class_defs inside a JAR/APK."""
    supers: dict[str, str] = {}
    with zipfile.ZipFile(path) as zf:
        for dn in sorted(n for n in zf.namelist() if n.endswith(".dex")):
            data = zf.read(dn)
            ss, so = struct.unpack_from("<II", data, 56)
            ts, to = struct.unpack_from("<II", data, 64)
            cs, co = struct.unpack_from("<II", data, 96)
            strings = []
            for i in range(ss):
                p = struct.unpack_from("<I", data, so + i * 4)[0]
                while data[p] & 0x80:
                    p += 1
                p += 1
                strings.append(data[p : data.index(b"\x00", p)].decode("utf-8", errors="replace"))
            types = [strings[struct.unpack_from("<I", data, to + i * 4)[0]] for i in range(ts)]
            for i in range(cs):
                c_idx, _, sup_idx, *_ = struct.unpack_from("<IIIIIIII", data, co + i * 32)
                if sup_idx != 0xFFFFFFFF:
                    supers[types[c_idx]] = types[sup_idx]
    return supers


def main():
    ensure_disassembled(HOST_FW, HOST_SMALI)
    ensure_disassembled(HOST_MAGIC, MAGIC_SMALI)

    print("==> Computing GSI vs host framework ABI diff...")
    gc, gf, gm, _, _ = parse_dex_full(GSI_FW)
    hc, hf, hm, _, _ = parse_dex_full(HOST_FW)
    mc, mf, mm, _, _ = parse_dex_full(HOST_MAGIC)
    host_only = hc - gc
    dead_f = {(c, n, t) for (c, n, t) in (hf - gf) if c in gc}
    dead_m = {(c, n, p) for (c, n, p) in (hm - gm) if c in gc}
    dead_field_strs = {f"{c}->{n}:{t}" for (c, n, t) in dead_f}
    dead_method_strs = {f"{c}->{n}{p}" for (c, n, p) in dead_m}

    super_map = {}
    for p in (GSI_FW, HOST_FW, HOST_MAGIC):
        super_map.update(parse_dex_supers(p))

    dead_f_by_base = {}
    for c, n, t in dead_f:
        dead_f_by_base.setdefault(c, set()).add((n, t))
    dead_m_by_base = {}
    for c, n, pr in dead_m:
        if n not in ("<init>", "<clinit>"):
            dead_m_by_base.setdefault(c, set()).add((n, pr))

    defined_f_by_cls = {}
    for c, n, t in (gf | hf | mf):
        defined_f_by_cls.setdefault(c, set()).add((n, t))
    defined_m_by_cls = {}
    for c, n, pr in (gm | hm | mm):
        defined_m_by_cls.setdefault(c, set()).add((n, pr))

    base_f_cnt, base_m_cnt = len(dead_field_strs), len(dead_method_strs)
    for cls in (hc | mc):
        shadowed_f = set(defined_f_by_cls.get(cls, ()))
        shadowed_m = set(defined_m_by_cls.get(cls, ()))
        cur = super_map.get(cls)
        hops = 0
        while cur and hops < 15:
            for n, t in dead_f_by_base.get(cur, ()):
                if (n, t) not in shadowed_f:
                    dead_field_strs.add(f"{cls}->{n}:{t}")
            for n, pr in dead_m_by_base.get(cur, ()):
                if (n, pr) not in shadowed_m:
                    dead_method_strs.add(f"{cls}->{n}{pr}")
            shadowed_f |= defined_f_by_cls.get(cur, set())
            shadowed_m |= defined_m_by_cls.get(cur, set())
            cur = super_map.get(cur)
            hops += 1
    inh_f = len(dead_field_strs) - base_f_cnt
    inh_m = len(dead_method_strs) - base_m_cnt
    print(f"    gsi={len(gc)}, host={len(hc)}, host_only={len(host_only)}, dead_f={len(dead_f)} (+{inh_f} inherited), dead_m={len(dead_m)} (+{inh_m} inherited)")

    desc_to_smali = {}
    outer_to_inners = {}
    for entry in os.listdir(HOST_SMALI):
        if not entry.startswith("smali"):
            continue
        root_dir = os.path.join(HOST_SMALI, entry)
        if not os.path.isdir(root_dir):
            continue
        for dirpath, _, filenames in os.walk(root_dir):
            for fn in filenames:
                if not fn.endswith(".smali"):
                    continue
                rel = os.path.relpath(os.path.join(dirpath, fn), root_dir)[:-6]
                desc = f"L{rel};"
                if desc in host_only:
                    full_p = os.path.join(dirpath, fn)
                    desc_to_smali[desc] = full_p
                    if "$" in rel:
                        outer = f"L{rel.split('$', 1)[0]};"
                        outer_to_inners.setdefault(outer, []).append(desc)

    seeds = set()
    for p in CAM_BINS:
        if os.path.isfile(p):
            c_def, _, _, _, _ = parse_dex_full(p)
            # parse types quickly from zipfile
            with zipfile.ZipFile(p) as zf:
                for dn in (n for n in zf.namelist() if n.endswith(".dex")):
                    data = zf.read(dn)
                    ss, so = struct.unpack_from("<II", data, 56)
                    ts, to = struct.unpack_from("<II", data, 64)
                    strings = []
                    for i in range(ss):
                        pos = struct.unpack_from("<I", data, so + i * 4)[0]
                        while data[pos] & 0x80:
                            pos += 1
                        pos += 1
                        strings.append(data[pos : data.index(b"\x00", pos)].decode("utf-8", errors="replace"))
                    types = {strings[struct.unpack_from("<I", data, to + i * 4)[0]] for i in range(ts)}
                    seeds |= (types & host_only)
    print(f"==> Camera direct seeds in host_only: {len(seeds)}")

    visited = set()
    q = deque()
    for s in sorted(seeds):
        if s in desc_to_smali and s not in visited:
            visited.add(s)
            q.append(s)

    while q:
        cur = q.popleft()
        for inn in outer_to_inners.get(cur, ()):
            if inn not in visited and inn in desc_to_smali:
                visited.add(inn)
                q.append(inn)
        with open(desc_to_smali[cur], "rb") as f:
            raw = f.read()
        for m in TYPE_RE.finditer(raw):
            t = m.group(0).decode("ascii", errors="ignore")
            if t in host_only and t not in visited and t in desc_to_smali:
                visited.add(t)
                q.append(t)

    print(f"==> Transitive closure size: {len(visited)} classes")

    if os.path.exists(SHIM_SMALI):
        shutil.rmtree(SHIM_SMALI)
    os.makedirs(SHIM_SMALI, exist_ok=True)
    ordered = sorted(visited)
    chunk_size = 1200
    chunks = [ordered[i : i + chunk_size] for i in range(0, len(ordered), chunk_size)]
    for idx, ch in enumerate(chunks):
        sdir = "smali" if idx == 0 else f"smali_classes{idx + 1}"
        cdir = os.path.join(SHIM_SMALI, sdir)
        for desc in ch:
            rel = desc[1:-1] + ".smali"
            dst = os.path.join(cdir, rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copy2(desc_to_smali[desc], dst)
    shutil.copy2(os.path.join(HOST_SMALI, "apktool.yml"), os.path.join(SHIM_SMALI, "apktool.yml"))

    sanitize_smali_tree(SHIM_SMALI, dead_field_strs, dead_method_strs, "honor_cam_shim")
    s_sites = rewrite_system_resources(SHIM_SMALI, "honor_cam_shim")
    s_nat = stub_runtime_natives(SHIM_SMALI, "honor_cam_shim")
    s_srv = guard_honor_services(SHIM_SMALI, "honor_cam_shim")
    write_res_helper(SHIM_SMALI)
    build_and_zipalign(SHIM_SMALI, OUT_SHIM)

    if os.path.exists(MAGIC_PATCHED_PKG):
        shutil.rmtree(MAGIC_PATCHED_PKG)
    shutil.copytree(MAGIC_SMALI, MAGIC_PATCHED_PKG)
    sanitize_smali_tree(MAGIC_PATCHED_PKG, dead_field_strs, dead_method_strs, "framework_magic_patched")
    m_sites = rewrite_system_resources(MAGIC_PATCHED_PKG, "framework_magic_patched")
    m_nat = stub_runtime_natives(MAGIC_PATCHED_PKG, "framework_magic_patched")
    m_srv = guard_honor_services(MAGIC_PATCHED_PKG, "framework_magic_patched")
    build_and_zipalign(MAGIC_PATCHED_PKG, OUT_MAGIC)

    # Verify both built JARs
    shim_def, _, _, _, _ = parse_dex_full(OUT_SHIM)
    overlap = shim_def & gc
    assert len(overlap) == 0, f"Overlap with GSI framework: {list(overlap)[:10]}"
    assert "Lcom/hihonor/android/app/GtaPackageNameUtil;" in shim_def
    assert "Lcom/hihonor/honorlineage/HonorCamResHelper;" in shim_def
    assert s_sites >= 2 and m_sites >= 21, f"Unexpected rewrite counts: shim={s_sites}, magic={m_sites}"
    assert s_nat >= 2 and m_nat >= 49, f"Unexpected runtime native stub counts: shim={s_nat}, magic={m_nat}"
    assert s_srv >= 20 and m_srv >= 18, f"Unexpected guarded getService() counts: shim={s_srv}, magic={m_srv}"

    deco_ref = ("Landroid/view/WindowManager$LayoutParams;", "layoutInDisplayDecoMode", "I")
    hwshader_ref = ("Lcom/hihonor/android/widget/HnIconVectorDrawableUtils;", "mHwShader", "Landroid/graphics/drawable/Drawable;")
    for label, p in [("honor_cam_shim.jar", OUT_SHIM), ("framework_magic_patched.jar", OUT_MAGIC)]:
        c_def, _, _, rf, rm = parse_dex_full(p)
        has_deco = deco_ref in rf
        has_hwshader = hwshader_ref in rf
        rem_f = sum(1 for x in rf if x in dead_f)
        rem_m = sum(1 for x in rm if x in dead_m)
        print(f"==> Verified {label}: classes={len(c_def)}, has_layoutInDisplayDecoMode={has_deco}, has_mHwShader={has_hwshader}, remaining_init_try_refs(f={rem_f}, m={rem_m})")
        assert not has_deco, f"{label} still references layoutInDisplayDecoMode!"
        assert not has_hwshader, f"{label} still references HnIconVectorDrawableUtils.mHwShader!"


if __name__ == "__main__":
    main()
