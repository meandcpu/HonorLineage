# Android 17 GSI Porting Guide (crDroid & Other GSIs)

This guide summarizes what can be reused directly versus what must be regenerated when porting HonorLineage on the **Honor 400 (`DNY-NX9`)** running **MagicOS 11 (`11.0.0.131`)** to another **Android 17 EXT4 GSI** (for Android 16 / MagicOS 10, see the archived `magicos10-a16` branch).

> For every root cause and fix discovered during bring-up, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

---

## 1. Choosing a Compatible GSI
1. **Android version & SDK:** **Android 17 (API 37, `sdk_full=37.0`)** (`ro.build.version.sdk=37`), `arm64`, A/B Treble build matching MagicOS 11's `VNDK v33/v34` + QTI HALs. (`scripts/toolchain.env` uses `ANDROID_API=37.0` for `platforms/android-37.0/android.jar` and integer `ANDROID_SDK_INT=37` for `--min-api` / `--target-sdk-version`.)
2. **Variant:** **Vanilla (`bvN` / `vN`)** is recommended so `prepare.sh` can layer `none`, `gapps`, or `microg` cleanly without conflicts. Universal GSIs that bundle GApps/microG/IMS payloads have duplicate paths stripped by `prepare.sh`'s `_dup` cleanup list during `system.raw` baking.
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
- `overlay_honor400/` (`display_id_4630946177425694594.xml`, `audio_effects_honor400.xml`, `audio_policy_configuration_honor400.xml`, `Vendor_2888_Product_2000.kl`, `gps_debug.conf`, `host_installd_honor.txt`), `overlay_systemui/`, `patcher/guards/`, `shim_ims/`, `out/honor_cam_shim.jar`, `out/framework_res_hnext_patched.apk`

### B. GSI-Dependent (Must Be Regenerated from the New GSI)
1. **`services_patched.jar`:** Must be rebuilt from the new GSI's `/system/framework/services.jar` via `./build.sh` (`patcher/build_overlays.py` + `honor_storage_guards.py` + `patcher/guards/` + `guard_verifier.py` with **`0 violations`**). Reusing another ROM's `services_patched.jar` will crash `system_server`.
2. **`framework_patched.jar` & `libcamera_client_patched.so`:** `ICameraService` Binder transaction alignment (`+3` offset check) must match the new GSI.
3. **`installd_patched`, `vold_patched`, `service.incremental_patched.so`, `libstagefright_patched.so`, `libsensorservice_patched.so`, `cameraserver_patched`:** Re-extracted and patched from the new GSI automatically by `./build.sh`.
4. **RRO overlay resource names (`overlay_systemui/`):** Verify `pixel_pitch=55.28` (`dimen`), `rounded_corner_content_padding=20dp` (`dimen`), and `config_screenRecorderMaxFramerate=60` (`integer`) match custom ROM resource names if targeting crDroid or similar forks.
5. **`ro.build.version.sdk_full` & `host_build_fp`:** Confirm the new GSI's `system/build.prop` value (e.g., `37.0`) matches what `runtime/switch.sh` sets. After any Host OS upgrade, `switch.sh` compares `host_build_fp` (`ro.build.fingerprint`) and automatically clears stale `host_backup/orig_*` and `snap/` files.
6. **Flashlight strength slider:** Honor 400 Camera2 HAL supports 12 levels (`android.flash.info.strengthMaximumLevel=12`). If the new GSI compiles `com.android.systemui.flashlight_strength=true`, it works with no extra patch (works out of the box on the current LineageOS 24.0 GSI).

---

## 3. Step-by-Step Porting Workflow
1. Place the new raw/sparse ARM64 A/B EXT4 GSI under `gsi/`.
2. Run `./build.sh --clean --yes` (re-extracts GSI files, applies all 20 `services.jar` patches including `HonorGuestRecordScene`, runs `guard_verifier.py` `0 violations`, rebuilds binaries/APKs, regenerates `out/manifest.sha256`).
3. Deploy with `./deploy.sh` (test first with a backed-up or clean Guest `data/` directory).
4. Run `adb shell "su -c 'hl up'"` and watch `hl_switch.log` and `guest_boot.log`.

---

## 4. Golden Lessons (#1–#17)
1. **Never `exec app_process64` as a `setsid` session leader:** If `pid == sid`, `ZygoteInit.main()` calling `Os.setpgid(0, 0)` fails with `EPERM`. Run `zygote_exec` as a child process.
2. **Avoid single quotes inside `setsid /system/bin/sh -c '...'`:** Commands like `awk '{print $1}'` prematurely terminate the outer string under `set -u`. Use quote-free POSIX expansion (`${var%% *}`).
3. **Android Toybox `chrt` & `nsenter` syntax:**
   - `chrt -f -p PID PRIORITY` (PID comes before priority).
   - `nsenter -t PID -m -- /system/bin/sh -c ...` (always include `--`).
4. **Keep NyaZygisk out of Host PID 1:** Always keep `HL_GUEST_MODE=1` (`nyazygisk_hl_guest_mode.patch`) and the `zygote_exec.c` `PTRACE_TRACEME → SIGSTOP → zygisk-ptrace64 trace --spawn` handoff intact.
5. **Keep `zygote64` in `u:r:ksu:s0`:** Moving it to `u:r:zygote:s0` breaks `zygisk-ptrace64` injection in Enforcing mode.
6. **ART compilation & `ensure_app_storage` lock:** Compiling `Launcher3` and `SystemUI` with `cmd package compile -m speed -f` removes first-launch jank.
7. **Never call `hl up` before `hl back` completes:** Wait until `hl status` reports `MagicOS 11 (host)` (or `MagicOS 10 (host)` on Android 16).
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
14. **Android 17 `zygote_next` Host/Guest isolation (`native/zygote_exec.c`):** Android 17 `NativeZygoteProcess` spawns `zygote_next` over `/dev/socket/zygote_next` (`SOCK_SEQPACKET`). Host MagicOS 11's `zygote_next` cannot see Guest `/data/app/...`, panics, and sends `ActivityManager:procStart` into a massive `Connection refused` retry loop freezing all app launches. Suppress Host `zygote_next` in `switch.sh`/`hl_watchdogs.sh`, start Guest `zygote_next` via `setsid /system/bin/sh -c '/data/local/hlbin/zygote_exec --zygote-next; ...'` (non-session-leader child to avoid `setpgid(0,0)` `EPERM`) before `setenforce 1`, and keep the 6 `native_app_zygote`/`zygote_next_socket` rules in `runtime/selinux_rules.txt` (see [TROUBLESHOOTING.md](TROUBLESHOOTING.md) §37).
15. **MagicOS 11 `framework-res-hnext.apk` `0x0112xxxx` attribute collision remap:** MagicOS 11 private framework attributes collide with Android 17 AOSP `^attr-private/*` IDs and crash `HnCamera2` (`NumberFormatException`). `scripts/patch_hncamera_res.py` (`remap_colliding_priv_attrs()`) moves colliding keys in `resources.arsc` into unused `0x01120fXX` slots while preserving exact byte size (see [TROUBLESHOOTING.md](TROUBLESHOOTING.md) §36).
16. **Clean `apexdata` directories, `host_build_fp` guard & `return.sh` `netd` refresh:**
    - Pre-create `$GDATA/misc/apexdata/{com.android.tethering/netstats,com.android.permission,com.android.wifi}` (`1000:1000`, `0700`) so fresh `data/` doesn't crash `NetworkStatsServiceInitializer`.
    - Clear stale `host_backup/{orig_*,snap,host_vold.pid}` whenever Host `ro.build.fingerprint` changes (prevents stale `orig_sdk_full` triggering RescueParty/"optimizing apps").
    - Run `ctl.stop netd` → `sleep 1` → `ctl.start netd` before `ctl.start zygote` in `return.sh` so MagicOS 11 avoids `IDnsResolver.getUnstableInterface: Already called by AID_SYSTEM`.
17. **Zero-data-loss ABX `packages.xml` migration & post-upgrade ART AOT compilation:** When moving between differently signed GSIs, update only system packages and shared system users via `abx2xml` → replace signing certs → `xml2abx` (leaving third-party apps and `15000+` UIDs untouched). Afterward, compile core UI packages (`com.android.systemui`, `com.android.launcher3`, `com.android.settings`, `com.android.phone`, `com.google.android.gms`, `com.android.vending`) with `cmd package compile -m speed -f` to eliminate `status=verify` stutter (see [TROUBLESHOOTING.md](TROUBLESHOOTING.md) §39).
