"""Keep the guest framework from deleting or rewriting the phone's data.

Honor 400 adaptation of guest_storage_guards.py for an isolated guest hlinstld:
  1. All IVold, AndroidKeyStoreMaintenance, Samsung/Honor storage-wipe, and whole-user
     or volume-wide IInstalld calls (destroyUserData, move*, copy*, migrate*,
     restoreAppDataSnapshot, onPrivateVolumeRemoved, reconcileSdkData) are
     unconditionally dropped everywhere, including inside Installer.smali.
  2. Per-app IInstalld management calls (destroyAppData, clearAppData,
     clearAppDataWithPreservedCacheEntries, destroyAppDataSnapshot,
     destroyCeSnapshotsNotSpecified, destroyPccData, rmPackageDir,
     cleanupInvalidPackageDirs, freeCache) remain blocked everywhere outside
     com/android/server/pm/Installer.smali, and are allowed ONLY inside
     Installer.smali, which is strictly bound to isolated guest hlinstld inside
     pivot_root.
  3. UserDataPreparer.destroyUserDataLI returns at entry; wipe call becomes Slog.w.
  4. StorageManagerService.isCeStorageUnlocked returns true.
  5. StorageStatsService.isQuotaSupported returns false.

Usage: honor_storage_guards.py <smali root dir>
Prints the smali_* directories (dex files) it changed, one per line.
"""
import os
import re
import sys

VOLD = (
    "destroyUserStorage", "prepareUserStorage", "format", "partition",
    "forgetPartition", "moveStorage", "onUserRemoved", "abortChanges",
    "startCheckpoint", "shutdown", "sdlockErase",
)

INSTALLD_ALWAYS = (
    "destroyUserData", "moveCompleteApp", "moveAppDataPath",
    "copyAppDataPath", "migrateAppData", "restoreAppDataSnapshot",
    "onPrivateVolumeRemoved", "reconcileSdkData",
)

INSTALLD_PER_APP = (
    "destroyAppData", "clearAppData", "clearAppDataWithPreservedCacheEntries",
    "destroyAppDataSnapshot", "destroyCeSnapshotsNotSpecified", "destroyPccData",
    "rmPackageDir", "cleanupInvalidPackageDirs", "freeCache",
)

KEYSTORE = (
    "clearNamespace", "onUserRemoved", "onUserLskfRemoved", "onUserAdded",
    "migrateKeyNamespace", "initUserSuperKeys", "deleteAllKeys",
)

SAMSUNG_VOLD = (
    "destroyKeepData", "clearKeepData", "createKeepStorage", "destroyKeepStorage",
    "prepareKeepStorage", "lockKeepStorage", "unlockKeepStorage",
    "autoLockKeepStorageDestroy", "autoLockKeepStorageLockdown",
    "setDualDARPolicyCmd",
)
SAMSUNG_INSTALLD = (
    "deleteKnoxFile", "copyKnoxAppData", "copyKnoxChunks", "setDualDARPolicyDir",
    "setDualDARPolicyDirRecursively", "setEviction",
)
SAMSUNG_CALL = re.compile(
    r"^\s*invoke-interface(?:/range)? \{[^}]*\}, Landroid/os/(IVold|IInstalld);->(\w+)\([^)]*\)([VIZ])\s*$"
)

VOID_CALL = re.compile(
    r"^\s*invoke-interface(?:/range)? \{[^}]*\}, Landroid/os/(IVold|IInstalld);->(\w+)\([^)]*\)V\s*$"
)
KEYSTORE_CALL = re.compile(
    r"^\s*invoke-static(?:/range)? \{[^}]*\}, Landroid/security/AndroidKeyStoreMaintenance;->(\w+)\([^)]*\)([IV])\s*$"
)

INSTALLER_REL = os.path.join("com", "android", "server", "pm", "Installer.smali")
PREPARER = os.path.join("com", "android", "server", "pm", "UserDataPreparer.smali")
SMS = os.path.join("com", "android", "server", "StorageManagerService.smali")
SSS = os.path.join("com", "android", "server", "usage", "StorageStatsService.smali")

QUOTA = (
    ".method public isQuotaSupported(Ljava/lang/String;Ljava/lang/String;)Z",
    ".method public final isQuotaSupported(Ljava/lang/String;Ljava/lang/String;)Z",
)
CE_UNLOCKED = (
    ".method public isCeStorageUnlocked(I)Z",
    ".method public final isCeStorageUnlocked(I)Z",
)
DESTROY_LI = re.compile(
    r"^\.method (?:public |final )*destroyUserDataLI\((?:Ljava/lang/String;II|IILjava/lang/String;)\)V$"
)
WIPE = re.compile(
    r"^(\s*)invoke-static \{([vp]\d+), ([vp]\d+)\}, Landroid/os/RecoverySystem;->"
    r"rebootPromptAndWipeUserData\(Landroid/content/Context;Ljava/lang/String;\)V\s*$"
)


def zero_result(lines, i, what):
    """The move-result after the dropped call at lines[i], if any, becomes const 0."""
    for j in range(i + 1, len(lines)):
        s = lines[j].strip()
        if not s or s.startswith("."):
            continue
        r = re.match(r"move-result ([vp]\d+)$", s)
        if r:
            lines[j] = f"    const/4 {r.group(1)}, 0x0"
        elif s.startswith("move-result"):
            sys.exit(f"{what}: unexpected {s!r} after the dropped call")
        break


def guard_calls(lines, rel, rel_cls, counts):
    is_installer = rel_cls == INSTALLER_REL
    blocked_installd = INSTALLD_ALWAYS if is_installer else (INSTALLD_ALWAYS + INSTALLD_PER_APP)
    dirty = False
    for i, line in enumerate(lines):
        m = VOID_CALL.match(line)
        if m and m.group(2) in (VOLD if m.group(1) == "IVold" else blocked_installd):
            lines[i] = f"    # honorlineage: {m.group(1)}.{m.group(2)} dropped (safety guard)\n    nop"
            key = f"{m.group(1)}.{m.group(2)}"
        elif (m := SAMSUNG_CALL.match(line)) and m.group(2) in (
            SAMSUNG_VOLD if m.group(1) == "IVold" else SAMSUNG_INSTALLD
        ):
            lines[i] = f"    # honorlineage: {m.group(1)}.{m.group(2)} dropped (safety guard)\n    nop"
            if m.group(3) != "V":
                zero_result(lines, i, f"{m.group(1)}.{m.group(2)}")
            key = f"{m.group(1)}.{m.group(2)}"
        else:
            m = KEYSTORE_CALL.match(line)
            if not m or m.group(1) not in KEYSTORE:
                continue
            lines[i] = f"    # honorlineage: AndroidKeyStoreMaintenance.{m.group(1)} dropped (shared keystore2)\n    nop"
            if m.group(2) == "I":
                zero_result(lines, i, f"{rel}: AndroidKeyStoreMaintenance.{m.group(1)}")
            key = f"AndroidKeyStoreMaintenance.{m.group(1)}"
        counts[key] = counts.get(key, 0) + 1
        dirty = True
        print(f"{rel}: {key} dropped", file=sys.stderr)
    return dirty


def guard_preparer(lines):
    idx = [i for i, l in enumerate(lines) if DESTROY_LI.match(l)]
    if len(idx) != 1:
        sys.exit("UserDataPreparer.destroyUserDataLI not found exactly once")
    j = idx[0] + 1
    while lines[j].strip() == "" or lines[j].lstrip().startswith((".locals", ".param")):
        j += 1
    lines[j:j] = ["", "    # honorlineage: never destroy whole user data from container.", "    return-void", ""]
    wipes = 0
    for i, line in enumerate(lines):
        m = WIPE.match(line)
        if not m:
            continue
        ind, ctx, msg = m.groups()
        lines[i] = (
            f'{ind}const-string {ctx}, "HonorLineage"\n\n'
            f"{ind}invoke-static {{{ctx}, {msg}}}, Landroid/util/Slog;->w(Ljava/lang/String;Ljava/lang/String;)I"
        )
        wipes += 1
    if wipes != 1:
        sys.exit(f"UserDataPreparer: expected one rebootPromptAndWipeUserData call, found {wipes}")
    print("UserDataPreparer: destroyUserDataLI disabled, wipe request logged instead", file=sys.stderr)


def guard_ce_unlocked(lines):
    idx = [i for i, l in enumerate(lines) if l in CE_UNLOCKED]
    if len(idx) != 1:
        sys.exit("StorageManagerService.isCeStorageUnlocked not found exactly once")
    j = idx[0] + 1
    while lines[j].strip() == "" or lines[j].lstrip().startswith((".locals", ".param")):
        j += 1
    lines[j:j] = [
        "",
        "    # honorlineage: the staged user data has no encryption to unlock.",
        "    const/4 v0, 0x1",
        "",
        "    return v0",
        "",
    ]
    print("StorageManagerService.isCeStorageUnlocked: always true", file=sys.stderr)


def guard_no_quota(lines):
    idx = [i for i, l in enumerate(lines) if l in QUOTA]
    if len(idx) != 1:
        sys.exit("StorageStatsService.isQuotaSupported not found exactly once")
    j = idx[0] + 1
    while lines[j].strip() == "" or lines[j].lstrip().startswith((".locals", ".param")):
        j += 1
    lines[j:j] = [
        "",
        "    # honorlineage: no quota stats in the container.",
        "    const/4 v0, 0x0",
        "",
        "    return v0",
        "",
    ]
    print("StorageStatsService.isQuotaSupported: always false", file=sys.stderr)


def main(root):
    changed_dirs = set()
    counts = {}
    preparer_done = False
    quota_done = False
    for dirpath, _, files in os.walk(root):
        for name in files:
            if not name.endswith(".smali"):
                continue
            path = os.path.join(dirpath, name)
            rel = os.path.relpath(path, root)
            rel_cls = rel.split(os.sep, 1)[-1]
            if rel_cls.startswith((os.path.join("android", "os", "IVold"), os.path.join("android", "os", "IInstalld"))):
                continue  # the AIDL classes themselves
            with open(path) as f:
                lines = f.read().split("\n")
            dirty = guard_calls(lines, rel, rel_cls, counts)
            if rel.endswith(PREPARER):
                guard_preparer(lines)
                preparer_done = dirty = True
            if rel.endswith(os.sep + SMS) or rel == SMS:
                guard_ce_unlocked(lines)
                dirty = True
            if rel.endswith(os.sep + SSS):
                guard_no_quota(lines)
                quota_done = dirty = True
            if dirty:
                with open(path, "w") as f:
                    f.write("\n".join(lines))
                changed_dirs.add(rel.split(os.sep)[0])
    if preparer_done and not quota_done:
        sys.exit("services.jar: StorageStatsService.isQuotaSupported not found")
    if preparer_done:
        for key in (
            "IInstalld.destroyUserData",
            "IVold.destroyUserStorage",
            "IVold.prepareUserStorage",
            "AndroidKeyStoreMaintenance.clearNamespace",
        ):
            if key not in counts:
                sys.exit(f"services.jar: {key} not found")
    print(
        f"dropped {sum(counts.values())} calls: "
        + ", ".join(f"{k} x{v}" for k, v in sorted(counts.items())),
        file=sys.stderr,
    )
    for d in sorted(changed_dirs):
        print(d)


if __name__ == "__main__":
    main(sys.argv[1])
