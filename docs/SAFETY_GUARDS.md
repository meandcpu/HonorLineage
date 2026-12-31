# Safety Guards & Isolated Lock/UDFPS Patchers

This document summarizes the smali-level safety patches applied to the Guest GSI's `services.jar` by `patcher/build_overlays.py` and verified independently by `patcher/guard_verifier.py`.

## Fail-Closed Verification Gate
Before `services_patched.jar` is reassembled, `patcher/guard_verifier.py` scans **every** smali file in the decompiled `services.jar` tree and aborts the build if any forbidden call survives (`0 violations` required).

## Components in `patcher/guards/`

### 1. Host-Protection Safety Guards (15 Pure-Python Stdlib Scripts)
Derived from the OneOS container guard pattern and bundled directly in `patcher/guards/` so the repo builds standalone with zero external references:
- `guest_app_id_offset.py` — Offsets Guest app IDs (`>=15000`) to avoid UID collisions with Host packages.
- `guest_no_apex_installs.py` — Prevents Guest from staging/installing APEX updates onto Host partitions.
- `guest_no_biometric_cleanup.py` — Blocks Guest from deleting Host biometric templates.
- `guest_no_biometric_remove.py` — Blocks destructive biometric removal RPCs against Host templates.
- `guest_no_gatekeeper.py` — Blocks Guest from modifying Host `User 0` Gatekeeper credentials/handles.
- `guest_no_new_users.py` — Prevents creating secondary Android users that could collide with Host storage.
- `guest_no_sysrq_crash.py` — Disables accidental SysRq crash triggers from Guest.
- `guest_no_update_engine.py` — Blocks OTA `update_engine` calls from Guest.
- `guest_no_vold_keys.py` — Prevents Guest from calling destructive `IVold` encryption/key operations.
- `guest_no_wipe_secrets.py` — Drops `wipeSecrets` / factory-reset secret-wiping paths.
- `guest_own_idmap.py` — Isolates RRO `idmap2` calls inside Guest.
- `guest_own_vold.py` — Redirects Guest `IVold` traffic to isolated `gvld` (`vold_patched`).
- `guest_pdb_init_survives.py` / `guest_pdb_readonly.py` — Forces PersistentDataBlock read-only so FRP/bootloader metadata is never altered.
- `guest_power_guards.py` — Guards Guest reboot/shutdown calls so they route safely instead of breaking Host state.

Additionally, `patcher/honor_storage_guards.py` strips destructive `IVold`, `AndroidKeyStoreMaintenance`, and bulk `IInstalld` calls while allowing per-app `Installer.smali` RPCs strictly to the isolated Guest `hlinstld` (`installd_patched`), and `patcher/build_overlays.py` NOPs out `ISecretkeeper.deleteAll()`.

### 2. Guest Local Lock, Honor 400 Optical UDFPS & Record Scene (4 Patchers + 3 Java Helpers)
- **`guest_local_lock.py` + `OneOSGuestLock.java`:**
  Provides isolated Guest PIN/pattern/password lock without touching Host `User 0` Gatekeeper. Calls `LockPatternUtils.invalidateCredentialTypeCache()V` when `LockSettingsService.invalidateCredentialTypeCaches(I)V` is absent (Android 16/17 / LineageOS 23.2–24.0).
- **`honor_guest_fp.py` + `HonorGuestFp.java`:**
  - Isolates Gatekeeper HAT generation on `UID 90` via `IGateKeeperService$Stub.asInterface(b)` reflection.
  - Redirects `HidlToAidlSessionAdapter` active group to `gid=90` (`/data/vendor_de/90/fpdata`).
  - Bridges `IExtBiometricsFingerprint@2.2::sendCmdToHal(52/62)` (LHBM spot on/off) and `vendor.honor.hardware.tp@1.0::ITouchscreen::hwSetFeatureConfig(2, "1,1"/"1,0")` (with `/sys/touchscreen/fingerprint_switch_ctrl` fallback).
  - Implements black-DOZE screen-off optical UDFPS by masking spurious `FINGER_UP` events via `/dev/fingerprint` `FP_IOC_CMD_DISABLE_IRQ` (`0x6602`) / `ENABLE_IRQ` (`0x6601`) and `PowerManagerInternal.setDozeOverrideFromDreamManager(3, 0, 0.0f, false)` with a `1500 ms` safety timeout.
- **`guest_fp_own_cleanup.py`:**
  Uses the `oneos_guest_fp_own` marker file so Guest may clean up **only** its own `gid=90` fingerprint templates while keeping Host `User 0` intact.
- **`honor_guest_record_scene.py` + `HonorGuestRecordScene.java`:**
  Dispatches `AudioSystem.setParameters("RECORD_SCENE=<scene>")` asynchronously from `RecordingActivityMonitor` (pre-warming `default` 3 s after boot, and choosing `voice_message`, `video_message`, `karaoke`, `live_telecast`, or `default` per app while skipping self-managed recorders like `com.hihonor.camera`) so `libhonorprocessing_9.0.so` exits `scene="off"` bypass and enables IMEDIA AGC/DRC/beamforming.

## Java → Smali Rule
`OneOSGuestLock.java`, `HonorGuestFp.java`, and `HonorGuestRecordScene.java` must each remain a **single top-level class with no inner classes or lambdas**. `patcher/build_overlays.py` (`compile_java_to_smali`) compiles them at build time with a fail-closed **`1 class, 1 smali`** check under `work/compiled_smali/`. Generated `.smali` files are never committed to Git.
