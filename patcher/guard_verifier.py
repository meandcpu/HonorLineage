#!/usr/bin/env python3
"""
honorlineage GuardVerifier — Independent fail-closed static smali auditor.

Scans an unpacked smali directory tree of services_patched.jar and FAILS (exit 1)
if ANY forbidden destructive host call, unguarded powerctl/gatekeeper call, or
empty try/catch range remains.
"""
import os
import re
import sys
from pathlib import Path

FORBIDDEN_VOLD = {
    "destroyUserStorage", "prepareUserStorage", "format", "partition",
    "forgetPartition", "moveStorage", "onUserRemoved", "abortChanges",
    "startCheckpoint", "shutdown", "sdlockErase",
    "createUserStorageKeys", "destroyUserStorageKeys",
    "setCeStorageProtection", "unlockCeStorage", "lockCeStorage",
}

FORBIDDEN_INSTALLD_ALWAYS = {
    "destroyUserData", "moveCompleteApp", "moveAppDataPath",
    "copyAppDataPath", "migrateAppData", "restoreAppDataSnapshot",
    "onPrivateVolumeRemoved", "reconcileSdkData",
}

FORBIDDEN_INSTALLD_PER_APP = {
    "destroyAppData", "clearAppData",
    "clearAppDataWithPreservedCacheEntries", "destroyAppDataSnapshot",
    "destroyCeSnapshotsNotSpecified", "destroyPccData", "rmPackageDir",
    "cleanupInvalidPackageDirs", "freeCache",
}

FORBIDDEN_KEYSTORE = {
    "clearNamespace", "onUserRemoved", "onUserLskfRemoved", "onUserAdded",
    "migrateKeyNamespace", "initUserSuperKeys", "deleteAllKeys",
}

FORBIDDEN_GATEKEEPER = {
    "enroll", "clearSecureUserId", "reportDeviceSetupComplete",
}

RE_VOLD = re.compile(r"invoke-interface(?:/range)?\s+\{[^}]*\},\s+Landroid/os/IVold;->(\w+)\(")
RE_INSTALLD = re.compile(r"invoke-interface(?:/range)?\s+\{[^}]*\},\s+Landroid/os/IInstalld;->(\w+)\(")
RE_KEYSTORE = re.compile(r"invoke-static(?:/range)?\s+\{[^}]*\},\s+Landroid/security/AndroidKeyStoreMaintenance;->(\w+)\(")
RE_GK = re.compile(r"invoke-interface(?:/range)?\s+\{[^}]*\},\s+Landroid/service/gatekeeper/IGateKeeperService;->(\w+)\(")
RE_WIPE = re.compile(r"Landroid/os/RecoverySystem;->rebootPromptAndWipeUserData\(")
RE_COMMIT = re.compile(r"Landroid/os/storage/IStorageManager;->commitChanges\(\)V")
RE_POWERCTL = re.compile(r'const-string(?:/jumbo)?\s+[vp]\d+,\s+"sys\.powerctl"')
RE_INSTALLD_AS_IFACE = re.compile(r"Landroid/os/IInstalld\$Stub;->asInterface\(Landroid/os/IBinder;\)Landroid/os/IInstalld;")
RE_INSTALLD_STR = re.compile(r'const-string(?:/jumbo)?\s+[vp]\d+,\s+"installd"\s*$')
RE_HLINSTLD_STR = re.compile(r'const-string(?:/jumbo)?\s+[vp]\d+,\s+"hlinstld"\s*$')
RE_SVC_MGR = re.compile(r"Landroid/os/ServiceManager;->(?:getService|getServiceOrThrow|checkService|waitForService)\(")
RE_SECRETKEEPER_DEL = re.compile(r"ISecretkeeper;->deleteAll\(")
RE_TRY_START = re.compile(r"^\s*:try_start_(\w+)\s*$")
RE_TRY_END = re.compile(r"^\s*:try_end_(\w+)\s*$")


def is_executable_smali(line: str) -> bool:
    s = line.strip()
    if not s or s.startswith("#") or s.startswith(":") or s.startswith("."):
        return False
    return True


def verify_smali_tree(root: Path) -> list[str]:
    violations = []
    files_scanned = 0
    saw_appid_15000 = False
    saw_hlinstld = False

    for dirpath, _, files in os.walk(root):
        for name in files:
            if not name.endswith(".smali"):
                continue
            files_scanned += 1
            p = Path(dirpath) / name
            rel = str(p.relative_to(root))
            # Strip leading smali[_classesN]/
            rel_cls = rel.split("/", 1)[1] if "/" in rel else rel
            txt = p.read_text(errors="replace")
            lines = txt.splitlines()

            is_ivold_def = rel_cls.startswith("android/os/IVold")
            is_iinstalld_def = rel_cls.startswith("android/os/IInstalld")
            is_installer = rel_cls == "com/android/server/pm/Installer.smali"
            if is_installer and any(RE_HLINSTLD_STR.search(ln) for ln in lines):
                saw_hlinstld = True
            if rel_cls.endswith("AppIdSettingMap.smali") and "0x3a98" in txt:
                saw_appid_15000 = True
            is_igk_def = rel_cls.startswith("android/service/gatekeeper/IGateKeeperService")
            is_ams = rel_cls.endswith("ActivityManagerService.smali")
            is_pms_power = rel_cls.endswith("PowerManagerService.smali")

            active_tries = {}  # id -> has_exec
            for lineno, line in enumerate(lines, 1):
                m_ts = RE_TRY_START.match(line)
                if m_ts:
                    active_tries[m_ts.group(1)] = False
                    continue
                m_te = RE_TRY_END.match(line)
                if m_te:
                    tid = m_te.group(1)
                    if tid in active_tries and not active_tries[tid]:
                        violations.append(f"{rel}:{lineno}: EMPTY TRY RANGE :try_start_{tid}..:try_end_{tid}")
                    active_tries.pop(tid, None)
                    continue
                if active_tries and is_executable_smali(line):
                    for k in active_tries:
                        active_tries[k] = True

                if not is_ivold_def:
                    m = RE_VOLD.search(line)
                    if m and m.group(1) in FORBIDDEN_VOLD:
                        violations.append(f"{rel}:{lineno}: FORBIDDEN IVold.{m.group(1)}")

                if RE_INSTALLD_STR.search(line):
                    if is_installer:
                        violations.append(f'{rel}:{lineno}: FORBIDDEN host "installd" string in Installer.smali')
                    else:
                        window = "\n".join(lines[lineno:lineno + 10])
                        if RE_SVC_MGR.search(window):
                            violations.append(f'{rel}:{lineno}: FORBIDDEN host "installd" ServiceManager lookup')

                if not is_iinstalld_def:
                    m = RE_INSTALLD.search(line)
                    if m and m.group(1) in FORBIDDEN_INSTALLD_ALWAYS:
                        violations.append(f"{rel}:{lineno}: FORBIDDEN IInstalld.{m.group(1)}")
                    if not is_installer:
                        if m and m.group(1) in FORBIDDEN_INSTALLD_PER_APP:
                            violations.append(f"{rel}:{lineno}: FORBIDDEN IInstalld.{m.group(1)} outside Installer.smali")
                        if RE_INSTALLD_AS_IFACE.search(line):
                            violations.append(f"{rel}:{lineno}: UNPROXIED IInstalld$Stub.asInterface")

                m = RE_KEYSTORE.search(line)
                if m and m.group(1) in FORBIDDEN_KEYSTORE:
                    violations.append(f"{rel}:{lineno}: FORBIDDEN AndroidKeyStoreMaintenance.{m.group(1)}")

                if not is_igk_def:
                    m = RE_GK.search(line)
                    if m and m.group(1) in FORBIDDEN_GATEKEEPER:
                        violations.append(f"{rel}:{lineno}: FORBIDDEN IGateKeeperService.{m.group(1)}")

                if RE_WIPE.search(line):
                    violations.append(f"{rel}:{lineno}: FORBIDDEN RecoverySystem.rebootPromptAndWipeUserData")

                if RE_SECRETKEEPER_DEL.search(line):
                    violations.append(f"{rel}:{lineno}: FORBIDDEN ISecretkeeper.deleteAll")

                if is_ams and RE_COMMIT.search(line):
                    violations.append(f"{rel}:{lineno}: FORBIDDEN AMS IStorageManager.commitChanges")

                if is_pms_power and RE_POWERCTL.search(line):
                    violations.append(f"{rel}:{lineno}: FORBIDDEN PowerManagerService sys.powerctl")

    if not saw_hlinstld:
        violations.append('MISSING Installer.smali "hlinstld" service binding (host installd isolation missing!)')
    if not saw_appid_15000:
        violations.append("MISSING AppIdSettingMap 0x3a98 (15000) UID offset (host keystore2 isolation missing!)")

    print(f"[GuardVerifier] Scanned {files_scanned} smali files -> {len(violations)} violations (hlinstld={saw_hlinstld}, uid15000={saw_appid_15000})")
    return violations


def main():
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <unpacked_smali_root>", file=sys.stderr)
        sys.exit(2)
    root = Path(sys.argv[1])
    if not root.is_dir():
        print(f"ERROR: not a directory: {root}", file=sys.stderr)
        sys.exit(2)
    violations = verify_smali_tree(root)
    if violations:
        for v in violations[:50]:
            print("  FAIL:", v, file=sys.stderr)
        if len(violations) > 50:
            print(f"  ... and {len(violations) - 50} more", file=sys.stderr)
        sys.exit(1)
    print("[GuardVerifier] PASS: 0 forbidden call sites, 0 empty try ranges.")
    sys.exit(0)


if __name__ == "__main__":
    main()
