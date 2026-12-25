# Android 16 GSI Porting Guide (crDroid & Other GSIs)

This guide summarizes what can be reused directly versus what must be regenerated when porting HonorLineage on the **Honor 400 (`DNY-NX9`)** to another **Android 16 EXT4 GSI** (for example, crDroid 12).

> For every root cause and fix discovered during bring-up, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

---

## 1. Choosing a Compatible GSI
1. **Android version & SDK:** **Android 16 (API 36)** (`ro.build.version.sdk=36`), `arm64`, A/B Treble build matching MagicOS 10's `VNDK v33/v34` + QTI HALs.
2. **Variant:** **Vanilla (`bvN` / `vN`)** is recommended so `prepare.sh` can layer `none`, `gapps`, or `microg` cleanly without conflicts.
3. **No baked-in root:** Prefer non-pre-rooted builds; Guest root and optional Zygisk are managed inside the container by KernelSU Next + Guest-Native NyaZygisk (`HL_GUEST_MODE=1`).

---

## 2. Component Classification

### A. GSI-Independent (Reuse As-Is)
- `runtime/hl`, `runtime/hl_menu.sh`, `runtime/hl_charge.sh`, `runtime/switch.sh`, `runtime/return.sh`, `runtime/inner.sh`, `runtime/selinux_rules.txt`
- `native/zygote_exec.c`, `native/susfs_ctl.c`
- `apps/bypass_tile/` (`HonorBypassTile.apk` v2.4)
- `ro.product.*_for_attestation` (`HONOR / HNDNYX / DNY-NX9`), `ro.surface_flinger.uclamp.min=200`, `vm.swappiness=60`, `vm.vfs_cache_pressure=80`, `dalvik.vm.madvise.*`
- `ensure_app_storage.sh` (atomic lock + diff fast-path) and `surfaceflinger` `top-app` + `SCHED_FIFO` pinning
- Guest-Native NyaZygisk (`patcher/nyazygisk_hl_guest_mode.patch`, `HL_GUEST_MODE=1`)
- `overlay_honor400/` (`display_id_4630946177425694594.xml`, `audio_effects_honor400.xml`, `audio_policy_configuration_honor400.xml`, `Vendor_2888_Product_2000.kl`, `gps_debug.conf`, `host_installd_honor.txt`), `overlay_systemui/`, `patcher/guards/`, `shim_ims/`, `out/honor_cam_shim.jar`, `out/framework_res_hnext_patched.apk`, `out/cameraserver_patched`

### B. GSI-Dependent (Must Be Regenerated from the New GSI)
1. **`services_patched.jar`:** Must be rebuilt from the new GSI's `/system/framework/services.jar` via `./build.sh` (`patcher/build_overlays.py` + `honor_storage_guards.py` + `patcher/guards/` + `guard_verifier.py` with **`0 violations`**). Reusing another ROM's `services_patched.jar` will crash `system_server`.
2. **`framework_patched.jar` & `libcamera_client_patched.so`:** `ICameraService` Binder transaction alignment (`+3` offset check) must match the new GSI.
3. **`installd_patched`, `vold_patched`, `service.incremental_patched.so`, `libstagefright_patched.so`, `libsensorservice_patched.so`:** Re-extracted and patched from the new GSI automatically by `./build.sh`.
4. **RRO overlay resource names (`overlay_systemui/`):** Verify `pixel_pitch=55.28` (`dimen`) and `config_screenRecorderMaxFramerate=60` (`integer`) match custom ROM resource names if targeting crDroid or similar forks.
5. **`ro.build.version.sdk_full`:** Confirm the new GSI's `system/build.prop` value (e.g., `36.1`) matches what `runtime/switch.sh` sets.
6. **Flashlight strength slider:** Honor 400 Camera2 HAL supports 12 levels (`android.flash.info.strengthMaximumLevel=12`). If the new GSI compiles `com.android.systemui.flashlight_strength=true`, it works with no extra patch.

---

## 3. Step-by-Step Porting Workflow
1. Place the new raw/sparse ARM64 A/B EXT4 GSI under `gsi/`.
2. Run `./build.sh --clean --yes` (re-extracts GSI files, applies all 19 `services.jar` patches, runs `guard_verifier.py` `0 violations`, rebuilds binaries/APKs, regenerates `out/manifest.sha256`).
3. Deploy with `./deploy.sh` (test first with a backed-up or clean Guest `data/` directory).
4. Run `adb shell "su -c 'hl up'"` and watch `hl_switch.log` and `guest_boot.log`.

---

## 4. Golden Lessons (#1–#13)
1. **Never `exec app_process64` as a `setsid` session leader:** If `pid == sid`, `ZygoteInit.main()` calling `Os.setpgid(0, 0)` fails with `EPERM`. Run `zygote_exec` as a child process.
2. **Avoid single quotes inside `setsid /system/bin/sh -c '...'`:** Commands like `awk '{print $1}'` prematurely terminate the outer string under `set -u`. Use quote-free POSIX expansion (`${var%% *}`).
3. **Android Toybox `chrt` & `nsenter` syntax:**
   - `chrt -f -p PID PRIORITY` (PID comes before priority).
   - `nsenter -t PID -m -- /system/bin/sh -c ...` (always include `--`).
4. **Keep NyaZygisk out of Host PID 1:** Always keep `HL_GUEST_MODE=1` (`nyazygisk_hl_guest_mode.patch`) and the `zygote_exec.c` `PTRACE_TRACEME → SIGSTOP → zygisk-ptrace64 trace --spawn` handoff intact.
5. **Keep `zygote64` in `u:r:ksu:s0`:** Moving it to `u:r:zygote:s0` breaks `zygisk-ptrace64` injection in Enforcing mode.
6. **ART compilation & `ensure_app_storage` lock:** Compiling `Launcher3` and `SystemUI` with `cmd package compile -m speed -f` removes first-launch jank.
7. **Never call `hl up` before `hl back` completes:** Wait until `hl status` reports `MagicOS 10 (host)`.
8. **Isolated Guest Lock & Optical UDFPS recipe (6 required pieces):**
   - `OneOSGuestLock` + `guest_local_lock.py` calling `LockPatternUtils.invalidateCredentialTypeCache()V` so `mCredentialTypeCache` doesn't stay stuck at `-1 (NONE)`.
   - `HonorGuestFp` + `honor_guest_fp.py` + `guest_fp_own_cleanup.py`: Gatekeeper on `UID 90`, `gid=90` → `/data/vendor_de/90/fpdata`, `oneos_guest_fp_own` marker.
   - LHBM bridge: `IExtBiometricsFingerprint@2.2::sendCmdToHal(52 / 62)` (HIDL tx `20`).
   - Touchscreen FP switch: `vendor.honor.hardware.tp@1.0::ITouchscreen::hwSetFeatureConfig(2, "1,1"/"1,0")` (HIDL tx `39`, sysfs fallback `/sys/touchscreen/fingerprint_switch_ctrl`).
   - Overlays: `config_udfps_sensor_props=[632, 2469, 100]` and SystemUI `pixel_pitch=55.28` (`25400 / 459.44 dpi`).
   - Provision `/data/vendor_de/90/fpdata` (`1000:1000`, `0700`, `u:object_r:fingerprint_vendor_data_file:s0`) and Guest `oneos_guest_fp_own` (`1000:1000`, `0600`, `u:object_r:system_data_file:s0`).
9. **Label symlinks with `chcon -hR`:** Plain `chcon -R` leaves symlinks `u:object_r:unlabeled:s0`, breaking non-root `app_process` (`libc++.so not found`) and spamming `crash_dump64` AVC denials under Enforcing.
10. **Never `ksud susfs unload`:** Leaves `port-bridge` returning into unmapped memory (`IABT +0x5c8`, `AP_S_PANIC`). Disarm `/proc/susfs_*` rules and leave the LKM in pass-through mode.
11. **Sterile `/init.environ.rc` environment & Termux sanitization:** Always clear `LD_PRELOAD`/`LD_LIBRARY_PATH`, enforce `/system/bin:/system/xbin` `PATH`, and export `ASEC_MOUNTPOINT=/mnt/asec` (plus `ANDROID_*` vars) so `hlinstld` never segfaults when launched from Termux.
12. **Preserve Guest KSU profiles across transitions:** KernelSU's `prune_allowlist` drops UIDs `>=15000` when returning to MagicOS; keep `save_guest_ksu_profiles()` / `restore_guest_ksu_profiles()` with the full `"root":{...}` JSON schema.
13. **Hardware DT2W + black-DOZE screen-off UDFPS conflict note:** On custom ROMs that ship built-in DT2W or screen-off UDFPS (such as crDroid), compare and possibly disable `HonorGuestFp.onAcquired(6, 1105)` hooks and `Vendor_2888_Product_2000.kl` to avoid double-triggering.
