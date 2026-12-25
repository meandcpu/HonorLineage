#!/usr/bin/env python3
"""
Phase 1 read-only ABI & dependency analyzer for Honor 400 (DNY-NX9) host_dump.
Pure Python DEX + AXML + ZIP + readelf analyzer (runs completely offline/sandboxed).
"""
import os
import re
import struct
import subprocess
import tempfile
import zipfile
from collections import Counter, defaultdict
from pathlib import Path

BASE = Path(__file__).resolve().parent.parent
DUMP = BASE / "host_dump"
OUT = BASE / "analysis"
ONEOS_PATCHES = BASE / "refs" / "OneOS" / "switcher" / "patches"
OUT.mkdir(parents=True, exist_ok=True)


# ----------------------------- Pure Python ULEB128 / DEX -----------------------------

def read_uleb128(data: bytes, off: int):
    result = 0
    shift = 0
    while True:
        b = data[off]
        off += 1
        result |= (b & 0x7F) << shift
        if (b & 0x80) == 0:
            break
        shift += 7
    return result, off


def read_mutf8(data: bytes, off: int):
    _, off = read_uleb128(data, off)
    end = data.index(0, off)
    return data[off:end].decode("utf-8", errors="replace")


def decode_signed_int(data: bytes, off: int, size: int):
    val = int.from_bytes(data[off:off + size], "little", signed=True)
    return val, off + size


def decode_unsigned_int(data: bytes, off: int, size: int):
    val = int.from_bytes(data[off:off + size], "little", signed=False)
    return val, off + size


def parse_encoded_value(data: bytes, off: int, dex):
    header = data[off]
    off += 1
    vtype = header & 0x1F
    varg = (header >> 5) & 0x07
    if vtype == 0x00:  # BYTE
        return decode_signed_int(data, off, 1)
    elif vtype == 0x02:  # SHORT
        return decode_signed_int(data, off, varg + 1)
    elif vtype == 0x03:  # CHAR
        return decode_unsigned_int(data, off, varg + 1)
    elif vtype == 0x04:  # INT
        return decode_signed_int(data, off, varg + 1)
    elif vtype == 0x06:  # LONG
        return decode_signed_int(data, off, varg + 1)
    elif vtype == 0x10:  # FLOAT
        return ("float", off + varg + 1)
    elif vtype == 0x11:  # DOUBLE
        return ("double", off + varg + 1)
    elif vtype in (0x15, 0x16, 0x18, 0x19, 0x1A, 0x1B):  # idx types
        idx, off = decode_unsigned_int(data, off, varg + 1)
        return (f"idx:{vtype}:{idx}", off)
    elif vtype == 0x17:  # STRING
        idx, off = decode_unsigned_int(data, off, varg + 1)
        return (dex.strings[idx], off)
    elif vtype == 0x1C:  # ARRAY
        return parse_encoded_array(data, off, dex)
    elif vtype == 0x1D:  # ANNOTATION
        _, off = read_uleb128(data, off)
        sz, off = read_uleb128(data, off)
        for _ in range(sz):
            _, off = read_uleb128(data, off)
            _, off = parse_encoded_value(data, off, dex)
        return ("annotation", off)
    elif vtype == 0x1E:  # NULL
        return (None, off)
    elif vtype == 0x1F:  # BOOLEAN
        return (bool(varg), off)
    else:
        raise ValueError(f"Unknown encoded_value type 0x{vtype:02x} at {off-1}")


def parse_encoded_array(data: bytes, off: int, dex):
    sz, off = read_uleb128(data, off)
    vals = []
    for _ in range(sz):
        v, off = parse_encoded_value(data, off, dex)
        vals.append(v)
    return vals, off


class DexFile:
    def __init__(self, data: bytes):
        self.data = data
        if data[:4] != b"dex\n":
            raise ValueError("Not a DEX file")
        (
            self.string_ids_size, self.string_ids_off,
            self.type_ids_size, self.type_ids_off,
            self.proto_ids_size, self.proto_ids_off,
            self.field_ids_size, self.field_ids_off,
            self.method_ids_size, self.method_ids_off,
            self.class_defs_size, self.class_defs_off,
        ) = struct.unpack_from("<12I", data, 56)

        self.strings = [
            read_mutf8(data, struct.unpack_from("<I", data, self.string_ids_off + i * 4)[0])
            for i in range(self.string_ids_size)
        ]
        self.types = [
            self.strings[struct.unpack_from("<I", data, self.type_ids_off + i * 4)[0]]
            for i in range(self.type_ids_size)
        ]
        self._protos = None
        self._fields = None
        self._methods = None
        self._class_map = None

    @property
    def protos(self):
        if self._protos is None:
            res = []
            for i in range(self.proto_ids_size):
                _, ret_idx, params_off = struct.unpack_from("<3I", self.data, self.proto_ids_off + i * 12)
                params = []
                if params_off:
                    psz = struct.unpack_from("<I", self.data, params_off)[0]
                    for j in range(psz):
                        tidx = struct.unpack_from("<H", self.data, params_off + 4 + j * 2)[0]
                        params.append(self.types[tidx])
                res.append(f"({''.join(params)}){self.types[ret_idx]}")
            self._protos = res
        return self._protos

    @property
    def fields(self):
        if self._fields is None:
            res = []
            for i in range(self.field_ids_size):
                cidx, tidx, nidx = struct.unpack_from("<HHI", self.data, self.field_ids_off + i * 8)
                res.append((self.types[cidx], self.strings[nidx], self.types[tidx]))
            self._fields = res
        return self._fields

    @property
    def methods(self):
        if self._methods is None:
            res = []
            pr = self.protos
            for i in range(self.method_ids_size):
                cidx, pidx, nidx = struct.unpack_from("<HHI", self.data, self.method_ids_off + i * 8)
                res.append((self.types[cidx], self.strings[nidx], pr[pidx]))
            self._methods = res
        return self._methods

    @property
    def class_map(self):
        if self._class_map is None:
            m = {}
            for i in range(self.class_defs_size):
                off = self.class_defs_off + i * 32
                cidx, acc, sup, ifaces, src, ann, cdata, svals = struct.unpack_from("<8I", self.data, off)
                m[self.types[cidx]] = (cidx, acc, sup, cdata, svals)
            self._class_map = m
        return self._class_map

    def get_class_details(self, desc: str):
        info = self.class_map.get(desc)
        if not info:
            return None
        _, acc, sup, cdata_off, svals_off = info
        static_fields = []
        instance_fields = []
        direct_methods = []
        virtual_methods = []
        if cdata_off:
            off = cdata_off
            sf_sz, off = read_uleb128(self.data, off)
            if_sz, off = read_uleb128(self.data, off)
            dm_sz, off = read_uleb128(self.data, off)
            vm_sz, off = read_uleb128(self.data, off)
            fidx = 0
            for _ in range(sf_sz):
                diff, off = read_uleb128(self.data, off)
                facc, off = read_uleb128(self.data, off)
                fidx += diff
                static_fields.append((self.fields[fidx], facc))
            fidx = 0
            for _ in range(if_sz):
                diff, off = read_uleb128(self.data, off)
                facc, off = read_uleb128(self.data, off)
                fidx += diff
                instance_fields.append((self.fields[fidx], facc))
            midx = 0
            for _ in range(dm_sz):
                diff, off = read_uleb128(self.data, off)
                macc, off = read_uleb128(self.data, off)
                _, off = read_uleb128(self.data, off)
                midx += diff
                direct_methods.append((self.methods[midx], macc))
            midx = 0
            for _ in range(vm_sz):
                diff, off = read_uleb128(self.data, off)
                macc, off = read_uleb128(self.data, off)
                _, off = read_uleb128(self.data, off)
                midx += diff
                virtual_methods.append((self.methods[midx], macc))
        svals = []
        if svals_off:
            svals, _ = parse_encoded_array(self.data, svals_off, self)
        return {
            "static_fields": static_fields,
            "instance_fields": instance_fields,
            "direct_methods": direct_methods,
            "virtual_methods": virtual_methods,
            "static_values": svals,
        }


def iter_dex_files(archive_path: Path):
    with zipfile.ZipFile(archive_path, "r") as zf:
        names = sorted(n for n in zf.namelist() if re.fullmatch(r"classes\d*\.dex", n))
        for n in names:
            yield n, DexFile(zf.read(n))


def find_class_in_jars(jar_paths, desc: str):
    for jp in jar_paths:
        if not jp.exists():
            continue
        for dname, dex in iter_dex_files(jp):
            if desc in dex.class_map:
                return jp.name, dname, dex.get_class_details(desc)
    return None, None, None


# ----------------------------- Pure Python AXML Manifest Parser -----------------------------

def parse_axml_manifest(apk_path: Path):
    with zipfile.ZipFile(apk_path, "r") as zf:
        data = zf.read("AndroidManifest.xml")
    if struct.unpack_from("<H", data, 0)[0] != 0x0003:
        return {"error": "Not binary AXML"}
    file_size = struct.unpack_from("<I", data, 4)[0]
    off = 8
    strings = []
    manifest_info = {
        "package": None,
        "sharedUserId": None,
        "uses_libraries": [],
        "uses_native_libraries": [],
        "uses_permissions": [],
        "services": [],
    }
    while off < min(file_size, len(data)):
        ctype, hdr_sz, csize = struct.unpack_from("<HHI", data, off)
        if csize == 0:
            break
        if ctype == 0x0001:  # RES_STRING_POOL_TYPE
            str_cnt, style_cnt, flags, str_start, _ = struct.unpack_from("<5I", data, off + 8)
            is_utf8 = bool(flags & (1 << 8))
            offsets = struct.unpack_from(f"<{str_cnt}I", data, off + hdr_sz)
            pool_base = off + str_start
            for so in offsets:
                p = pool_base + so
                if is_utf8:
                    # utf16 len, then utf8 len
                    l1 = data[p]; p += 1
                    if l1 & 0x80:
                        p += 1
                    l2 = data[p]; p += 1
                    if l2 & 0x80:
                        l2 = ((l2 & 0x7F) << 8) | data[p]; p += 1
                    strings.append(data[p:p + l2].decode("utf-8", errors="replace"))
                else:
                    l1 = struct.unpack_from("<H", data, p)[0]; p += 2
                    if l1 & 0x8000:
                        l1 = ((l1 & 0x7FFF) << 16) | struct.unpack_from("<H", data, p)[0]; p += 2
                    strings.append(data[p:p + l1 * 2].decode("utf-16le", errors="replace"))
        elif ctype == 0x0102:  # RES_XML_START_ELEMENT_TYPE
            ns_idx, name_idx = struct.unpack_from("<ii", data, off + hdr_sz)
            attr_start, attr_sz, attr_cnt = struct.unpack_from("<HHH", data, off + hdr_sz + 8)
            tag = strings[name_idx] if 0 <= name_idx < len(strings) else ""
            attrs = {}
            aoff = off + hdr_sz + attr_start
            for _ in range(attr_cnt):
                _, aname_idx, raw_idx, _, vtype, vdata = struct.unpack_from("<iiiHBxI", data, aoff)
                aoff += attr_sz
                aname = strings[aname_idx] if 0 <= aname_idx < len(strings) else ""
                if raw_idx >= 0 and raw_idx < len(strings):
                    aval = strings[raw_idx]
                elif vtype == 0x03 and vdata < len(strings):
                    aval = strings[vdata]
                elif vtype == 0x12:  # boolean
                    aval = "true" if vdata != 0 else "false"
                else:
                    aval = f"0x{vdata:x}"
                attrs[aname] = aval
            if tag == "manifest":
                manifest_info["package"] = attrs.get("package")
                manifest_info["sharedUserId"] = attrs.get("sharedUserId")
            elif tag == "uses-library":
                manifest_info["uses_libraries"].append((attrs.get("name"), attrs.get("required", "true")))
            elif tag == "uses-native-library":
                manifest_info["uses_native_libraries"].append((attrs.get("name"), attrs.get("required", "true")))
            elif tag == "uses-permission":
                manifest_info["uses_permissions"].append(attrs.get("name"))
            elif tag == "service":
                if attrs.get("name"):
                    manifest_info["services"].append((attrs.get("name"), attrs.get("process", "")))
        off += csize
    return manifest_info


# ----------------------------- 1. AIDL Transaction Extraction -----------------------------

def extract_aidl_table(jar_paths, iface_desc: str):
    stub_desc = iface_desc[:-1] + "$Stub;"
    j_stub, d_stub, stub = find_class_in_jars(jar_paths, stub_desc)
    j_iface, d_iface, iface = find_class_in_jars(jar_paths, iface_desc)
    if not stub:
        return None
    tx = {}
    svals = stub["static_values"]
    for idx, ((_, fname, ftype), _) in enumerate(stub["static_fields"]):
        if fname.startswith("TRANSACTION_"):
            val = svals[idx] if idx < len(svals) else None
            tx[fname[len("TRANSACTION_"):]] = val
    sigs = defaultdict(list)
    if iface:
        for (_, mname, proto), _ in iface["virtual_methods"] + iface["direct_methods"]:
            sigs[mname].append(proto)
    rows = []
    for name, code in sorted(tx.items(), key=lambda kv: (kv[1] if isinstance(kv[1], int) else 999999, kv[0])):
        rows.append((code, name, sigs.get(name, ["?"])))
    return {"jar": j_stub, "dex": d_stub, "rows": rows}


def load_oneos_table(path: Path):
    res = {}
    if not path.is_file():
        return res
    for line in path.read_text(errors="replace").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) >= 2 and parts[0].isdigit():
            res[parts[1]] = (int(parts[0]), parts[2] if len(parts) > 2 else "")
    return res


def analyze_core_aidl():
    fw_jars = [DUMP / "framework" / "services.jar", DUMP / "framework" / "framework.jar"]

    # IInstalld
    inst = extract_aidl_table(fw_jars, "Landroid/os/IInstalld;")
    oneos_a16 = load_oneos_table(ONEOS_PATCHES / "host_installd_a16.txt")
    lines = ["# Honor 400 (DNY-NX9) android.os.IInstalld transaction table"]
    if inst:
        lines.append(f"# Source: {inst['jar']} ({inst['dex']}), count={len(inst['rows'])}")
        honor_only = []
        shifted = []
        for code, name, protos in inst["rows"]:
            proto = protos[0]
            ref = oneos_a16.get(name)
            tag = ""
            if ref is None:
                honor_only.append((code, name, proto))
                tag = "  # [NOT IN ONEOS_A16]"
            elif ref[0] != code:
                shifted.append((code, ref[0], name))
                tag = f"  # [SHIFTED vs OneOS_A16:{ref[0]}]"
            lines.append(f"{code}\t{name}\t{proto}{tag}")
        lines.append("")
        lines.append(f"# SUMMARY: total={len(inst['rows'])}, honor_extra={len(honor_only)}, shifted_vs_oneos_a16={len(shifted)}")
        if honor_only:
            lines.append("# Extra methods not in OneOS A16 table:")
            for c, n, p in honor_only:
                lines.append(f"#   {c} {n} {p}")
    else:
        lines.append("# ERROR: IInstalld$Stub not found!")
    (OUT / "host_installd.table").write_text("\n".join(lines) + "\n")

    # IVold, IOemNetd, IKeystoreMaintenance, IHwKeystoreService
    vlines = ["# Honor 400 (DNY-NX9) IVold / IOemNetd / Keystore AIDL tables"]
    for desc in [
        "Landroid/os/IVold;",
        "Lcom/android/internal/net/IOemNetd;",
        "Landroid/security/maintenance/IKeystoreMaintenance;",
        "Lcom/hihonor/security/IHwKeystoreService;",
    ]:
        t = extract_aidl_table(fw_jars + [DUMP / "framework" / "framework-magic.jar"], desc)
        vlines.append(f"\n## {desc}")
        if not t:
            vlines.append("  (not found in services.jar / framework.jar / framework-magic.jar)")
            continue
        vlines.append(f"  Source: {t['jar']} ({t['dex']}), count={len(t['rows'])}")
        for code, name, protos in t["rows"]:
            vlines.append(f"  {code}\t{name}\t{protos[0]}")
    (OUT / "host_vold_netd.table").write_text("\n".join(vlines) + "\n")

    # Camera AIDL
    clines = ["# Honor 400 (DNY-NX9) Camera AIDL ABI"]
    oneui8_cam = load_oneos_table(ONEOS_PATCHES / "host_camera_oneui8.txt")
    for desc in [
        "Landroid/hardware/ICameraService;",
        "Landroid/hardware/camera2/ICameraDeviceUser;",
    ]:
        t = extract_aidl_table([DUMP / "framework" / "framework.jar"], desc)
        clines.append(f"\n## {desc}")
        if not t:
            clines.append("  (not found)")
            continue
        clines.append(f"  Source: {t['jar']} ({t['dex']}), count={len(t['rows'])}")
        for code, name, protos in t["rows"]:
            clines.append(f"  {code}\t{name}\t{protos[0]}")

    # CameraCompatibilityInfo fields
    j_cci, d_cci, cci = find_class_in_jars(
        [DUMP / "framework" / "framework.jar"],
        "Lcom/android/internal/camera/flags/CameraCompatibilityInfo;",
    )
    if not cci:
        j_cci, d_cci, cci = find_class_in_jars(
            [DUMP / "framework" / "framework.jar"],
            "Landroid/hardware/camera2/params/CameraCompatibilityInfo;",
        )
    clines.append("\n## CameraCompatibilityInfo")
    if cci:
        clines.append(f"  Found in {j_cci} ({d_cci}):")
        for (_, fname, ftype), _ in cci["instance_fields"]:
            clines.append(f"    field {fname}: {ftype}")
    else:
        # search any class ending in CameraCompatibilityInfo
        found_cci = []
        for dname, dex in iter_dex_files(DUMP / "framework" / "framework.jar"):
            for cname in dex.class_map:
                if "CameraCompatibilityInfo" in cname:
                    found_cci.append((dname, cname, dex.get_class_details(cname)))
        if found_cci:
            for dname, cname, det in found_cci:
                clines.append(f"  Found {cname} in {dname}:")
                for (_, fname, ftype), _ in det["instance_fields"]:
                    clines.append(f"    field {fname}: {ftype}")
        else:
            clines.append("  (CameraCompatibilityInfo not present in Honor Android 16 framework.jar)")

    # Check Honor-added methods on android.hardware.camera2.* in framework.jar
    cam_honor_methods = []
    for _, dex in iter_dex_files(DUMP / "framework" / "framework.jar"):
        for cname in dex.class_map:
            if cname.startswith("Landroid/hardware/camera2/") or cname == "Landroid/hardware/Camera;":
                det = dex.get_class_details(cname)
                for (_, mname, proto), _ in det["direct_methods"] + det["virtual_methods"]:
                    if re.search(r"(honor|huawei|hw|hn|magic)", mname, re.I):
                        cam_honor_methods.append(f"{cname}->{mname}{proto}")
    clines.append(f"\n## Honor-named methods in framework.jar Camera/camera2 ({len(cam_honor_methods)})")
    for m in sorted(set(cam_honor_methods))[:60]:
        clines.append(f"  {m}")
    (OUT / "host_camera_abi.txt").write_text("\n".join(clines) + "\n")


# ----------------------------- 2. APK Dependency Closure Audit -----------------------------

def collect_defined_classes_and_members(jar_paths):
    classes = set()
    members = defaultdict(set)  # class_desc -> set of method/field names
    for jp in jar_paths:
        if not jp.exists():
            continue
        for _, dex in iter_dex_files(jp):
            for cname in dex.class_map:
                classes.add(cname)
                det = dex.get_class_details(cname)
                for (_, fname, _), _ in det["static_fields"] + det["instance_fields"]:
                    members[cname].add(fname)
                for (_, mname, _), _ in det["direct_methods"] + det["virtual_methods"]:
                    members[cname].add(mname)
    return classes, members


def collect_apk_refs(apk_path: Path):
    defined = set()
    ref_types = set()
    ref_methods = defaultdict(set)  # class_desc -> set((mname, proto))
    ref_fields = defaultdict(set)   # class_desc -> set((fname, ftype))
    for _, dex in iter_dex_files(apk_path):
        defined.update(dex.class_map.keys())
        for t in dex.types:
            if t.startswith("L") and t.endswith(";"):
                ref_types.add(t)
        for c, m, p in dex.methods:
            if c.startswith("L") and c.endswith(";"):
                ref_methods[c].add((m, p))
        for c, f, ft in dex.fields:
            if c.startswith("L") and c.endswith(";"):
                ref_fields[c].add((f, ft))
    return defined, ref_types, ref_methods, ref_fields


def audit_apk(apk_path: Path, sep_jar_classes: dict, aosp_classes: set, aosp_members: dict, honor_fw_classes: set):
    manifest = parse_axml_manifest(apk_path)
    defined, ref_types, ref_methods, ref_fields = collect_apk_refs(apk_path)

    ext_types = {t for t in ref_types if t not in defined}
    by_bucket = defaultdict(list)
    for t in sorted(ext_types):
        if t.startswith(("Ljava/", "Ljavax/", "Ldalvik/", "Lsun/", "Lorg/w3c/", "Lorg/xml/", "Lorg/json/", "Lorg/apache/")):
            by_bucket["jdk_core"].append(t)
        elif t in aosp_classes:
            by_bucket["aosp_sdk36"].append(t)
        else:
            matched_jar = None
            for jname, cset in sep_jar_classes.items():
                if t in cset:
                    matched_jar = jname
                    break
            if matched_jar:
                by_bucket[f"honor_jar:{matched_jar}"].append(t)
            elif t in honor_fw_classes:
                if t.startswith(("Lcom/hihonor/", "Lcom/huawei/", "Lhihonor/", "Lhuawei/", "Lvendor/honor/")):
                    by_bucket["honor_class_in_framework_jar"].append(t)
                else:
                    by_bucket["hidden_aosp_or_fw_class"].append(t)
            else:
                by_bucket["other_external"].append(t)

    # Specifically check Honor-named methods/fields called on standard android.* / com.android.* classes
    inline_honor_hooks = []
    non_sdk_android_methods = defaultdict(set)
    for c, mset in ref_methods.items():
        if c in defined:
            continue
        if c.startswith(("Landroid/", "Lcom/android/")):
            sdk_m = aosp_members.get(c, set())
            for m, p in mset:
                if m in ("<init>", "<clinit>"):
                    continue
                if re.search(r"(hihonor|huawei|honor|magic|Ex$|^hw[A-Z]|^hn[A-Z]|Hw[A-Z]|Hn[A-Z])", m):
                    inline_honor_hooks.append(f"{c}->{m}{p}")
                elif c in aosp_classes and m not in sdk_m:
                    non_sdk_android_methods[c].add(f"{m}{p}")
    for c, fset in ref_fields.items():
        if c in defined:
            continue
        if c.startswith(("Landroid/", "Lcom/android/")):
            for f, ft in fset:
                if re.search(r"(HIHONOR|HUAWEI|HONOR|MAGIC|^HW_|^HN_|_HW_|_HN_)", f):
                    inline_honor_hooks.append(f"{c}->{f}:{ft}")

    # Native libs inside APK
    so_info = []
    with zipfile.ZipFile(apk_path, "r") as zf:
        sos = sorted(n for n in zf.namelist() if n.endswith(".so"))
        with tempfile.TemporaryDirectory() as td:
            for s in sos:
                if "arm64-v8a" not in s and len(sos) > 20:
                    continue
                outp = Path(td) / Path(s).name
                outp.write_bytes(zf.read(s))
                r = subprocess.run(["readelf", "-d", str(outp)], capture_output=True, text=True)
                needed = re.findall(r"Shared library: \[([^\]]+)\]", r.stdout)
                so_info.append((s, needed))

    return manifest, by_bucket, sorted(set(inline_honor_hooks)), non_sdk_android_methods, so_info


def load_aosp_sdk_classes():
    sdk_root = Path(os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME") or (Path.home() / ".local" / "opt" / "android-sdk"))
    api = os.environ.get("ANDROID_API", "36")
    sdk_jar = sdk_root / "platforms" / f"android-{api}" / "android.jar"
    classes = set()
    members = defaultdict(set)
    if not sdk_jar.exists():
        return classes, members
    # android.jar contains .class files; quick class-name scan from zip entries
    with zipfile.ZipFile(sdk_jar, "r") as zf:
        for n in zf.namelist():
            if n.endswith(".class"):
                classes.add("L" + n[:-6] + ";")
    return classes, members


def main():
    print("[1/3] Extracting core AIDL transaction tables...")
    analyze_core_aidl()

    print("[2/3] Indexing Honor separated framework jars...")
    sep_jars = [
        DUMP / "framework" / "framework-magic.jar",
        DUMP / "framework" / "camera.extensions.honor.impl.jar",
        DUMP / "framework" / "com.hihonor.nfc.jar",
        DUMP / "framework" / "framework-nfc.jar",
        DUMP / "framework" / "ims-common.jar",
        DUMP / "framework" / "telephony-common.jar",
        DUMP / "system_ext_framework" / "cameramedium.jar",
        DUMP / "system_ext_framework" / "dms.jar",
        DUMP / "system_ext_framework" / "postcamera.jar",
        DUMP / "system_ext_framework" / "mediaarena.jar",
        DUMP / "system_ext_framework" / "mediaarena_framework.jar",
        DUMP / "system_ext_framework" / "gimbal.jar",
        DUMP / "system_ext_framework" / "ims-ext-common.jar",
        DUMP / "system_ext_framework" / "qti-telephony-hidl-wrapper.jar",
        DUMP / "system_ext_framework" / "qti-telephony-utils.jar",
    ]
    sep_jar_classes = {}
    for jp in sep_jars:
        if jp.exists():
            cset = set()
            for _, dex in iter_dex_files(jp):
                cset.update(dex.class_map.keys())
            sep_jar_classes[jp.name] = cset

    honor_fw_classes = set()
    for _, dex in iter_dex_files(DUMP / "framework" / "framework.jar"):
        honor_fw_classes.update(dex.class_map.keys())

    aosp_classes, aosp_members = load_aosp_sdk_classes()
    print(f"      AOSP android-36 SDK classes indexed: {len(aosp_classes)}")

    print("[3/3] Auditing HnCamera2.apk, HnCameraExtension.apk, ims.apk, NfcNci_45_oversea.apk...")
    # HnCamera2 + HnCameraExtension
    cam_lines = ["# Honor Camera Portability Audit (HnCamera2.apk + HnCameraExtension.apk)"]
    for apk_name in ["HnCamera2.apk", "HnCameraExtension.apk"]:
        ap = DUMP / "apps" / apk_name
        if not ap.exists():
            continue
        manifest, buckets, hooks, _, so_info = audit_apk(
            ap, sep_jar_classes, aosp_classes, aosp_members, honor_fw_classes
        )
        cam_lines.append(f"\n## {apk_name}")
        cam_lines.append(f"  package: {manifest.get('package')}")
        cam_lines.append(f"  sharedUserId: {manifest.get('sharedUserId')}")
        cam_lines.append(f"  uses-library: {manifest.get('uses_libraries')}")
        cam_lines.append(f"  uses-native-library: {manifest.get('uses_native_libraries')}")
        cam_lines.append("  External class buckets:")
        for b, items in sorted(buckets.items()):
            cam_lines.append(f"    {b}: {len(items)}")
        if buckets.get("honor_class_in_framework_jar"):
            cam_lines.append("  Sample honor_class_in_framework_jar (first 40):")
            for x in buckets["honor_class_in_framework_jar"][:40]:
                cam_lines.append(f"    {x}")
        if buckets.get("other_external"):
            honor_other = [x for x in buckets["other_external"] if re.search(r"(hihonor|huawei|honor|qti|qualcomm)", x, re.I)]
            cam_lines.append(f"  other_external (total {len(buckets['other_external'])}, Honor/QTI: {len(honor_other)}):")
            for x in honor_other[:40]:
                cam_lines.append(f"    {x}")
        cam_lines.append(f"  Inline Honor-named hooks on android.*/com.android.* ({len(hooks)}):")
        for h in hooks[:80]:
            cam_lines.append(f"    {h}")
        all_needed = sorted({lib for _, nl in so_info for lib in nl})
        bundled_names = {Path(s).name for s, _ in so_info}
        ext_needed = [l for l in all_needed if l not in bundled_names]
        cam_lines.append(f"  Bundled .so count: {len(so_info)}, External DT_NEEDED libs ({len(ext_needed)}):")
        for l in ext_needed:
            cam_lines.append(f"    {l}")
    (OUT / "hncamera_deps.txt").write_text("\n".join(cam_lines) + "\n")

    # IMS & NFC
    in_lines = ["# VoLTE/IMS (ims.apk) & NFC (NfcNci_45_oversea.apk) Portability Audit"]
    for apk_name in ["ims.apk", "NfcNci_45_oversea.apk"]:
        ap = DUMP / "apps" / apk_name
        if not ap.exists():
            continue
        manifest, buckets, hooks, _, so_info = audit_apk(
            ap, sep_jar_classes, aosp_classes, aosp_members, honor_fw_classes
        )
        in_lines.append(f"\n## {apk_name}")
        in_lines.append(f"  package: {manifest.get('package')}")
        in_lines.append(f"  sharedUserId: {manifest.get('sharedUserId')}")
        in_lines.append(f"  uses-library: {manifest.get('uses_libraries')}")
        in_lines.append(f"  uses-native-library: {manifest.get('uses_native_libraries')}")
        in_lines.append("  External class buckets:")
        for b, items in sorted(buckets.items()):
            in_lines.append(f"    {b}: {len(items)}")
        for b in sorted(buckets):
            if b.startswith("honor_jar:") or b in ("honor_class_in_framework_jar", "other_external"):
                if buckets[b]:
                    in_lines.append(f"  Sample {b} (up to 30):")
                    for x in buckets[b][:30]:
                        in_lines.append(f"    {x}")
        in_lines.append(f"  Inline Honor-named hooks on android.*/com.android.* ({len(hooks)}):")
        for h in hooks[:50]:
            in_lines.append(f"    {h}")
        all_needed = sorted({lib for _, nl in so_info for lib in nl})
        bundled_names = {Path(s).name for s, _ in so_info}
        ext_needed = [l for l in all_needed if l not in bundled_names]
        in_lines.append(f"  Bundled .so count: {len(so_info)}, External DT_NEEDED ({len(ext_needed)}): {ext_needed}")

    for cfg in ["libnfc-hal-st.conf", "libnfc-nci.conf"]:
        cp = DUMP / "etc" / cfg
        if cp.exists():
            in_lines.append(f"\n## {cfg} (non-comment lines)")
            for ln in cp.read_text(errors="replace").splitlines():
                s = ln.strip()
                if s and not s.startswith("#"):
                    in_lines.append(f"  {s}")
    (OUT / "ims_nfc_deps.txt").write_text("\n".join(in_lines) + "\n")
    print("DONE! Outputs written to:", OUT)


if __name__ == "__main__":
    main()
