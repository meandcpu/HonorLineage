# HonorLineage Bring-Up Troubleshooting & Fixes Catalog

This document records the real symptoms, root causes, and permanent fixes discovered while bringing up **LineageOS 23.2 (Android 16 EXT4 GSI)** inside an isolated container on the **Honor 400 (`DNY-NX9`)** running **MagicOS 10 (`10.0.0.208`)**.

---

## 0. Early Boot, Boot-Animation Hangs, and Full-Reboot Issues

### 0.1 Honor Kernel Watchdog Panics (`hangdetect_userpet` / `honor_hung_task`)
- **Symptom:** USB disconnects and the device performs a full reboot back into stock MagicOS ~15–30 seconds into the boot animation.
- **Root Cause:** Host MagicOS `system_server` normally feeds `/dev/RT_Monitor` every ~15 s. Stopping the Host framework triggers `hangdetect_userpet` and `honor_hung_task` (`AP_S_PANIC`).
- **Fix:** `runtime/switch.sh` disables `/proc/hangdetect/userpet_disable=1`, `/sys/kernel/hungtask/enable=off`, and `/sys/kernel/hungtask/ctl_hung_task_panic=off` before `prepare.sh` (`return.sh` restores them before a clean reboot).

### 0.2 Honor 400 `IApexService` Binder ABI Shift
- **Symptom:** `system_server` crashes during early `ApexManager` / `PackageManager` scanning.
- **Root Cause:** Honor's `apexd` `IApexService` AIDL Binder transaction codes differ from AOSP/LineageOS 23.2.
- **Fix:** `patcher/HonorApexBinderProxy.smali` + `patch_honor_apex_abi` in `patcher/build_overlays.py` wrap every `IApexService$Stub;->asInterface` call in `services_patched.jar`.

### 0.3 Host `/product/apex` & `/system_ext/apex` Path Mismatch and Guest `apex.raw`
- **Symptom:** `system_server` or `zygote` hangs on boot animation; APEX classes (`BOOTCLASSPATH` / `SYSTEMSERVERCLASSPATH`), `artd`, `tzdata`, `i18n`, or `conscrypt` fail to resolve.
- **Root Cause:** LineageOS 23.2 GSI lacks `/system/product/apex`, while Host `apexd` reports non-canonical `/product/...` and `/system_ext/...` paths.
- **Fix:** `patch_honor_apex_partition_paths` + `patch_honor_apex_and_res_hooks` normalize Host APEX paths in `InitAppsHelper.resolveApexToScanPartition` and hook `appendGuestApexInfos`. `runtime/prepare.sh` packs 25+ GSI APEX payloads into a read-only ext4 `apex.raw`, labels them, binds Host stubs (`vndk.v33`, `vndk.v34`, `adbd`, `sharedlibs`), and mounts `/product/apex` via a tmpfs farm.

### 0.4 `vold` → `gvld` Isolation and `try_start` `tbz` Patch
- **Symptom:** Storage services deadlock or crash against Host's `vold` socket.
- **Fix:** `patch_vold_to_gvld` renames `\0vold\0` → `\0gvld\0` in `vold_patched` and `service.incremental_patched.so`, patches the `try_start` branch (`tbz` → `b`), and redirects `services_patched.jar` (`guest_own_vold.py`) to `gvld`.

### 0.5 `zygote_exec` `setsid` / `Os.setpgid(0, 0)` `EPERM` and `sdk_full=36.1`
- **Symptom:** `zygote_exec` exits immediately with `EPERM`, or framework/APEX rejects SDK version mismatch.
- **Fix:** `runtime/inner.sh` runs `zygote_exec` as a **child process** (never `exec` as a `setsid` leader where `pid == sid`). `runtime/switch.sh` sets memory-only `ro.build.version.sdk_full=36.1` (`return.sh` restores `orig_sdk_full`).

### 0.6 Host Screen Lock, `ISecretkeeper.deleteAll()`, and `RescueParty`
- **Fix:**
  - `runtime/switch.sh` fails closed if Host screen lock is enabled (`CredentialType: NONE`, `PasswordHandleCount: 0`, no `spblob/*.pwd`) and snapshots `locksettings.db` / `spblob` / `gatekeeper` / `keystore`.
  - Sets `persist.sys.disable_rescue=true` and `sys.rescue_boot_count=0`.
  - `patcher/build_overlays.py` NOPs out `ISecretkeeper.deleteAll()`, alongside `guest_no_gatekeeper.py`, `guest_no_vold_keys.py`, `guest_no_wipe_secrets.py`, and `guard_verifier.py`.

### 0.7 Loop Device SELinux Gate & Host `netd` Leftover Networks
- **Fix:** `switch.sh` temporarily runs `setenforce 0` so kernel loop threads can mount `system.raw` (`inner.sh` restores `setenforce 1` before `zygote_exec`), and destroys Host `netd` networks `>=100` via `ndc network destroy`.

---

## 1. Apps Fail to Open, APK Install Fails, and Storage Shows "Computing..."
- **Root Cause:** Guest framework talked to Host `installd`, which cannot see Guest's `pivot_root` `/data` directories or UIDs.
- **Fix:** `patch_installd_to_hlinstld` / `patch_guest_own_installd` and `honor_storage_guards.py` route per-app `Installer.smali` calls to isolated Guest `hlinstld` (`installd_patched`, `\0installd\0` → `\0hlinstld\0`). `prepare.sh` generates `ensure_app_storage.sh`, `pkg_event_handler.sh`, and `app_storage_loop.sh` (`inotifyd /data/system`) to maintain CE/DE/profile/storage dirs and SELinux contexts automatically.

## 2. `Settings > Search` / `Notifications` Crash & Missing Gesture Back
- **Root Cause:** Missing gestural navbar overlay/`navigation_mode=2`, missing CE/DE/resource-cache SELinux labels, and Guest `audioserver` dependency.
- **Fix:** `app_storage_loop.sh` enables `me.phh.treble.overlay.navbar`, `com.android.internal.systemui.navbar.gestural`, and `navigation_mode=2`. `prepare.sh` labels Guest `/data` trees properly (`system_data_file`, `app_data_file`, `resourcecache_data_file`, `apk_data_file`).

## 3. Volume Frozen, Silent Alarms/Ringtones, Recorder Crash & No Bluetooth Audio
- **Root Cause:** Missing isolated Guest `audioserver`, stopped `vendor.audio-hal`, missing `audio.offload.disable=1` / `audio.deep_buffer.media=false`, missing `/data/misc/audioserver` ownership (`1041:1005`), unsynced BT LinkKeys, and missing `hal_audio_default ↔ bluetooth/ksu` SELinux rules.
- **Fix:** `switch.sh` restarts `vendor.audio-hal` and sets audio props; `inner.sh` starts Guest `/system/bin/audioserver`; `prepare.sh` sets `/data/misc/audioserver` ownership and syncs newer Host `bt_config.conf` LinkKeys one-way; `selinux_rules.txt` permits required binder/fd/socket IPC.

## 4. Disabled Flashlight & `HnCamera2` Rear-Camera Crashes
- **Root Cause:** `ICameraService` Binder `+3` index offset, float→int bug (`fcvtzs x20, s0`) in Honor `cameraserver`, Honor-only custom XML interpolators in `HnCamera2`, and missing Honor camera framework jars.
- **Fix (`HL_ENABLE_HNCAMERA=1`):** `patch_camera_abi` aligns `framework_patched.jar` and `libcamera_client_patched.so`; `scripts/patch_cameraserver.py` replaces `1400389e` (`fcvtzs x20, s0`) with `f40316aa` (`mov x20, x22`); `patch_hncamera_res.py` replaces custom interpolators with `pathInterpolator`; `build_cam_shim.py` produces `honor_cam_shim.jar` and `framework_magic_patched.jar`; `switch.sh` sets `persist.vendor.camera.privapp.list`.

## 5. Delayed Incoming Calls/SMS (10 s – 2 min) & Missing 5G Option
- **Root Cause:** `HonorQtiIms` (`org.codeaurora.ims`) rejected by LineageOS platform-signature check (disabling VoLTE and forcing slow CS fallback); `ro.telephony.default_network` lacked NR (5G).
- **Fix (`HL_ENABLE_IMS=1`):** Path-gated carve-out in `services_patched.jar` (`patch_honor_qti_ims_signature`), `scripts/patch_ims_apk.py` (`PhoneStateListener()` constructor), `honor_ims_shim.jar`, `ro.telephony.default_network="33,33"`, `persist.dbg.ims_volte_enable=1`, and `cmd phone set-allowed-network-types-for-users -s "$slot" 11001111101111111111`.

## 6. Screen Recording Fails ("Error Saving Video")
- **Root Cause:** `libstagefright.so` `media.player` lookup and high-fps `media_codecs_crow_v0.xml` encoder limits break muxing inside the container.
- **Fix:** `patch_stagefright` patches `media.player` → `media.nolist` in `libstagefright_patched.so`. `scripts/patch_media_codecs.py` caps `c2.qti.{avc,hevc}.encoder` to 60 fps (`720p`/`1080p`), bind-mounted read-only over `/vendor/etc/media_codecs_crow_v0.xml`, paired with `overlay_systemui` (`config_screenRecorderMaxFramerate=60`).

## 7. NFC Not Working
- **Root Cause:** Compressed `com.android.nfcservices.capex` payload and `libnfc_nci_jni.so` not loaded in container; missing `nfc ↔ system_suspend` binder rule.
- **Fix (`HL_ENABLE_NFC=1`):** `prepare.sh` unpacks `original_apex` + `libnfc_nci_jni.so` into `system_ext.raw`; `selinux_rules.txt` allows `nfc ↔ system_suspend` binder.

## 8. No Indoor GPS Fix
- **Fix:** `overlay_honor400/gps_debug.conf` is baked into `/system/etc/gps_debug.conf`, and optional `HL_GMS_MODE=gapps` enables FusedLocation/NLP for fast indoor locks (~5–6 s).

## 9. Slow First Launches, UI Jank, Heat, and Background Load
- **Fixes:**
  - `dalvik.vm.dex2oat-flags=""`, `dalvik.vm.usap_pool_enabled=true`, `dalvik.vm.madvise.{odex,vdex}file.size=104857600`.
  - Stop MagicOS bloat services (`MAGIC_BLOAT_SVCS`: `dubaid`, `hiview`, `hwpged`, `powerlogd`, `emcomd`, `traced`, etc.).
  - Pin `surfaceflinger` to `cpuset:/top-app` (`0-7`), `cpu:/top-app` (`uclamp.min=15.00`), `ro.surface_flinger.uclamp.min=200`, `SCHED_FIFO` prio `2`.
  - Optimize `ensure_app_storage.sh` with atomic `mkdir` lock + `.ensure_app_storage.prev` diffing (`~36.7 s → ~0.18 s`).
  - `vm.swappiness=60`, `vm.vfs_cache_pressure=80`, `speed` compile for `Launcher3`/`SystemUI`, silence noisy `log.tag.*` tags (`gsl`, `AGM`, `SDM`, `PAL`, `CLSTC`, `APM_AudioPolicyManager`).

## 10. Enabling SELinux `Enforcing` Breaks Wi-Fi, Mobile Data, and `SystemUI`
- **Root Cause:** Mismatched Mainline signatures (`plat_mac_permissions.xml`), unlabeled APEX binaries, and missing minimal rules between system daemons and `ksu`/`tmpfs`/`memfd`.
- **Fix:** `prepare.sh` injects `HOST_NS_SIGNER` into `plat_mac_permissions.xml`, bind-mounts Host `NetworkStackGoogle` & `CaptivePortalLoginGoogle` read-only, runs `fix_apex_selinux`, and `switch.sh` applies `runtime/selinux_rules.txt` before `inner.sh` runs `setenforce 1`.

## 11. Stock `NyaZygisk` Conflicts with Host PID 1
- **Root Cause:** Stock `NyaZygisk` calls `switch_mount_namespace(1)` and `take_over_umount()`, affecting Host MagicOS.
- **Fix:** `patcher/nyazygisk_hl_guest_mode.patch` (`HL_GUEST_MODE=1`, targeting `v2.7.2` / `508`) keeps `zygiskd64_guest` in the Guest mount namespace, skips `take_over_umount()` and Host `CONTROLLER_SOCKET` takeover, and auto-generates `/data/system_de/0/.nz/.salt` (`0600`) for salted abstract UNIX socket IPC. `native/zygote_exec.c` performs the `PTRACE_TRACEME → SIGSTOP → zygisk-ptrace64 trace <pid> --spawn` handoff. `inner.sh` generates `/data/system_de/0/.nz/module.prop` using `basename "$_d"` (matching `mergeModules()` expectations) so WebUI displays accurate status without duplicate entries.

## 12. KeyMint `CANNOT_ATTEST_IDS` & `hl back` / `hl up` Race
- **Root Cause:** Empty `ro.product.*_for_attestation` fell back to `qti`/`crow`/`QUALCOMM`, causing KeyMint rejection. Calling `hl up` before `return.sh` exited triggered a clean reboot failsafe.
- **Fix:** `switch.sh` sets `ro.product.{brand,device,name,manufacturer,model}_for_attestation` to `HONOR` / `HNDNYX` / `DNY-NX9` (`return.sh` clears them). Always wait until `hl status` prints `MagicOS 10 (host)` before calling `hl up`.

## 13. Guest-Only SUSFS Guard LKM & Play Integrity `BASIC` Limit
- **Setup:** When `ksud` embeds **SUSFS Guard LKM (`v2.3.0`)** matching the kernel KMI (`android13-5.15`), `switch.sh` loads it strictly for the Guest session (no `autoload`, no `ksud feature save`). `inner.sh` + `native/susfs_ctl.c` (`SYS_reboot` supercall `0x55561`) set `susfs_enable_log=0`, `susfs_avc_spoof=1`, `hide_modules` (`kernelsu`, `susfs_guard_lkm`), `sus_path=/data/adb`, and 7 safe mount prefixes hidden from non-root processes. *(See §32 for why `ksud susfs unload` was removed.)*
- **Play Integrity Analysis (`MEETS_BASIC_INTEGRITY`):**
  - Hardware TEE/RKP passes cleanly (Host MagicOS gets `3/3 STRONG` with pass-through SUSFS).
  - Ruled-out hypotheses (all still returned `MEETS_BASIC_INTEGRITY`):
    1. `susfs_open_redirect` on `/proc/<pid>/{mountinfo,mounts}` — failed because Linux `procfs` assigns dynamic inodes per lookup while `susfs_open_redirect` matches static `(ino, dev, i_generation)`.
    2. `PlayIntegrityFix v4.10-inject-s` (`spoofSignature=true` alone, Honor identity `PROP-VIRT`, and Pixel 7 Canary fingerprint with `spoofProvider=false`).
    3. Matching `ro.build.version.sdk_full=36.0` to Host.
  - Remaining difference: **container `procfs` mount visibility** (`/` on loop device, `/data` on staging path).

## 14. Host Entries Visible in Guest KernelSU Allowlist
- **Explanation:** Shared kernel `kernelsu.ko` keeps Host's `10000–10999` UID allowlist in RAM. Guest apps run at `15000+` UIDs, so those Host entries grant **no** root access to Guest apps — it is strictly a read-only display artifact.

## 15. Shizuku-Next "Start via Root" Fails (`setns(1)` + `BOOTCLASSPATH`)
- **Root Cause:** `libshizuku.so` calls `access("/proc/1/ns/mnt", R_OK)` + `setns()` into Host PID 1 (missing Guest APK), and `su` passes Host's `BOOTCLASSPATH` (`framework-magic.jar`), crashing `app_process64` with `DEX2OATBOOTCLASSPATH must be a prefix of BOOTCLASSPATH`.
- **Fix:** `scripts/patch_shizuku_guest.py` patches the unique ARM64 `access("/proc/1/ns/mnt", R_OK)` site to `mov w0, #-1` (`00 00 80 12`), fail-closed, and `--write-wrapper` generates a `0755` `libshizuku.so` wrapper that runs `nsenter -t $(pidof system_server) -m`, clears `LD_PRELOAD`/`LD_LIBRARY_PATH`, and exports Guest `/data/local/tmp/classpath.rc`. Verified through `v14.0.48-next` on Android 17. Re-apply after app updates or major Android SDK upgrades because PackageManager re-extracts the stock binary.

## 16. Honor Camera (`HnCamera2`) Crashes (`HwServiceHost` & `alert_dialog_magic.xml`)
- **Root Cause 1:** After `hl reload`, Host `HwServiceHost` remained alive and rejected Guest `com.hihonor.camera` with `SecurityException` (missing `HW_SERVICE_HOST` permission).
  - **Fix:** `switch.sh` stops and kills `HwServiceHost` under `HL_GUEST_CAMERA=1` (`return.sh` restarts it when returning to MagicOS).
- **Root Cause 2:** At `<=15%` battery, `HnCamera2` shows a flash-disabled dialog using `framework-res-hnext.apk`'s `alert_dialog*_magic.xml`, whose MagicOS `0x0102xxxx` IDs don't match AOSP/LineageOS `R.id.*`, causing a `NullPointerException` in `AlertController.setupView`.
  - **Fix:** `scripts/patch_hncamera_res.py` extracts the 4 AOSP Material dialog layouts from the GSI's `framework-res.apk` and replaces all 8 `alert_dialog*_magic.xml` entries in `out/framework_res_hnext_patched.apk`.

## 17. Excessive Battery Drain & Heat (Stuck `tr -d \0` + Crash-Looping Host Services)
- **Root Cause:** A one-off shell glob passed a directory to `tr -d "\0"`, spinning forever on `EISDIR`, plus 12 crash-looping/polling MagicOS-only services (`vendor.qcrild3`, `vendor.ss_ramdump`, `storage_info`, `tui_comm-1-0`, `ot-daemon`, `aoservice`, `hw_diag_server`, `mdlogserviceaidl`, `distributed_net`, `aiservice`, `hwupdate-hal-1-0`, `kds-hal-1-0`).
- **Fix:** Extended `MAGIC_BLOAT_SVCS` in `switch.sh` (restarting the 7 healthy ones in `return.sh`) and added `hl power` / `hl health` diagnostics. *(Lesson: always guard shell glob redirections with `[ -f "$f" ]`.)*
- **Note:** SM7550 has hardware `c2.qti.{avc,hevc,vp9}.decoder` but no hardware AV1 decoder (AV1 uses software `c2.android.av1-dav1d.decoder`).

## 18. Slow `hl reload` & Full-Reboot Risk
- **Root Cause:** Three 900-process `/proc/[0-9]*` shell loops (~2.5–3 min), unnecessary MagicOS restart during Guest reload, and no atomic lock/`planned_exit` flag.
- **Fix:**
  - Single-pass `stat -L -c '%d:%i %n' /proc/[0-9]*/root` comparing against `HOST_ROOT_INO` kills strictly Guest processes in `<1 s` (avoids Toybox `ls -l` column traps and shared-`ns/mnt` false positives on Host daemons).
  - Atomic `$STAGE/.hl.lock` with stale PID + `boot_id` cleanup and `$BACKUP/planned_exit`.
  - Direct Guest → Guest `hl reload` (`HL_GUEST_ONLY=1` + `HL_FROM_RELOAD=1`) keeps MagicOS down and SUSFS loaded (~59–70 s total).

## 19. Auto-Brightness & Proximity Sensor (`Tag::data` vs `Tag::scalar`)
- **Root Cause:** Honor's `sensors-service.multihal` packs `LIGHT (5)` and `PROXIMITY (8)` as AIDL `EventPayload::Tag::data (0x0a)` whenever `ro.product.system.name != "mainline"`. Guest `libsensorservice.so` discarded `0x0a` (reporting `0.00`), even though `data.values[0]` shares offset `[x0, #0x18]` with `scalar`. Additionally, AOSP's gamma slider doubled the OLED panel's curve and pushed 100% into `DBV 4095` HBM overdrive.
- **Fix:**
  - `scripts/patch_sensorservice.py` preserves the anti-abort guard and NOPs the `cbnz w8, 0x362bc` rejection so `Tag::data` is read cleanly.
  - `overlay_honor400/display_id_4630946177425694594.xml` defines the 11-point Honor 400 `DBVNIT` spline (`evenDimmer` enabled with `transitionPoint=0.0`, `highBrightnessMode` capped cleanly at `transitionPoint=0.78` / `DBV 3194 ≈ 675 nits`, `minimumLux=15000`).
  - `overlay_honor400/res/values/config.xml` sets `config_autoBrightnessAdjustmentMaxGamma=160%`, `60000 ms` short-term timeout, `800/2000 ms` debounce, and a tuned 14-threshold / 15-point lux curve.

## 20. `HnCamera2` Thumbnail Preview Cannot Swipe Through Album
- **Root Cause:** Fallback intent used `ACTION_VIEW` + `setDataAndType(uri, "image/*")`, which makes LineageOS `Glimpse` open a single-item view instead of the full album.
- **Fix:** `scripts/patch_hncamera_gallery.py` patches `Util.transToGallery :catch_0` in `classes2.dex` to `android.provider.action.REVIEW` + `setData(uri)`.

## 21. Hardware Bypass Charging (`hl bypass` + Quick Settings Tile)
- **Hardware Node:** `/sys/class/hw_power/interface/enable_charger` (`default all 0` = bypass ON, `default all 1` = normal charging). *Never use `enable_hiz` or `charge_enable_hz` — they disconnect USB power and drain the battery.*
- **Fix:** Integrated into `runtime/hl_charge.sh` + `hl bypass` + `HonorBypassTile.apk` (`return.sh` restores stock charging on return to MagicOS). Background `TileService` toasts are suppressed on Android 16, so feedback lives inside the dialog UI.

## 22. Honor Microphone Pre-Processing (`audio_effects.xml` & `RECORD_SCENE`)
- **Root Cause:** Honor Audio HAL opens mics on the low-gain `self-algo-speaker-dmic` path expecting `honor_pre_processing` from `/odm/etc/audio/audio_effects.xml`, whereas Guest reads `/vendor/etc/audio/sku_crow/audio_effects.xml`. Additionally, `libhonorprocessing_9.0.so` defaults to `<scene name="off">` (both `GAIN` and `IMEDIA` bypassed) unless `AudioSystem.setParameters("RECORD_SCENE=<scene>")` is sent — stock MagicOS sends this from `HnRecordingActivityMonitor`, which AOSP/LineageOS omits.
- **Fix:**
  - `overlay_honor400/audio_effects_honor400.xml` (without AOSP-rejected `<stream type="default">` and without `music_helper`) is packaged in `system_ext.raw` and bind-mounted read-only over Guest `/vendor/etc/audio/sku_crow/audio_effects.xml` with `u:object_r:vendor_configs_file:s0`.
  - `patcher/guards/HonorGuestRecordScene.java` + `honor_guest_record_scene.py` (single top-level class, `1 class, 1 smali`) hook `RecordingActivityMonitor.<init>` to pre-warm `RECORD_SCENE=default` and `onRecordingConfigurationChanged` to dispatch `voice_message`, `video_message`, `karaoke`, `live_telecast`, or `default` per app (skipping self-managed apps like `com.hihonor.camera`). Note: the `.locals 0 → 1` patch is tailored to LineageOS and should be checked for conflicts on other ROMs.

## 23. 3-Mode 80 W SuperCharge Speed Control (`hl charge`)
- **Calibrated Modes:**
  - **Fast (80 W Turbo):** `charge_turbo_enable = default dcp 1`, `enable_charger = default all 1`, stock `iin_thermal` (`hsc 20000/16000`, `sc 12400`, `dcp 1400/2000`).
  - **Balanced (~25 W):** `charge_turbo_enable = default dcp 0`, `enable_charger` `hsc 0, sc/lvc/dcp/hvc 1`, `iin_thermal sc 6000`.
  - **Slow (~7–10 W):** `charge_turbo_enable = default dcp 0`, `enable_charger` `hsc/sc/lvc 0, dcp/hvc 1`, `iin_thermal dcp 1200/1500`.

## 24. Unified Material 3 Charge Control Panel (`HonorBypassTile` v2.0–v2.4)
- Evolved from two slow tiles into a single Material 3 floating dialog (`ChargePanelActivity`, `@android:style/Theme.DeviceDefault.Dialog`, `launchMode="singleTop"`, `noHistory="true"`) backed by a persistent `RootShell` and single-call `head -n 8` telemetry (`hl_charge.sh`), avoiding `TileService.showDialog()` auto-dismiss and `excessive cpu` kills.
- Includes live `POWER_CONNECTED` / `POWER_DISCONNECTED` / `BATTERY_CHANGED` / `POWER_SAVE_MODE_CHANGED` updates, Battery Saver toggle, and `isBatteryFull()` requiring `Math.abs(battMa) < 80L` so active top-off charging displays live watts even when kernel `status=Full`.

## 25. General Power, CPU, Wakelock & SELinux AVC Flood Sweep
- Fixed 111,800+ SELinux AVC denials (`android.system.suspend-service` reading `/sys/class/wakeup/wakeup*` and `vendor_hal_perf_default` on `sysfs_power`/`vendor_sysfs_kgsl`) with 4 targeted rules in `runtime/selinux_rules.txt`.
- Silenced `log.tag.ALS_UD_ALGO=W` and `log.tag.sensors-hal=W` in `switch.sh` (restored by `return.sh`).

## 26. `Balanced → Fast` Stuck in `2:1 sc` & Why Peak Isn't 80 W at 50% SOC
- **Observation:** At ~48–53% SOC, cell voltage hits `~4.434 V` under 7.5 A load (near the CV ceiling), so ADSP safely regulates `4:1 hsc` to ~33–34 W. Peak 80 W only occurs briefly at lower SOC and cool battery temps.
- **Bug Fix:** Switching directly from `Balanced` (`hsc 0, sc 1`) to `default all 1` stayed stuck in `2:1 sc`. `hl_charge.sh` now sends a `default sc 0` + `default lvc 0` + `sleep 0.6` renegotiation pulse before `default all 1` to trigger clean `4:1 hsc`.

## 27. Pre-Port Cleanup (`hl_charge.sh`, Dynamic KSU UID, Bundled Guards)
- Unified all charging sysfs/thermal/renegotiation logic into single-source `runtime/hl_charge.sh` (staged to `/data/local/hlbin/hl_charge`).
- Replaced hardcoded tile UIDs with dynamic lookup (`hl grant-tile` and `inner.sh`).
- Bundled all 15 pure-stdlib safety guard scripts directly inside `patcher/guards/` and added `-i/-o` CLI args to `patch_cameraserver.py` and `patch_sensorservice.py`.

## 28. Crackle During Simultaneous Audio Playback + Camera Recording
- **Root Cause 1:** Generic QTI `audio_policy_configuration.xml` left the broken `raw` (`FAST|RAW`, `AudioOut_15`) MixPort enabled (Honor disables it on MagicOS), causing 516 ms latency and thousands of underruns on 9 ms FastTracks.
- **Root Cause 2:** Guest `audioserver` started with `SCHED_OTHER` and `RLIMIT_RTPRIO=0`, causing `FastMixer` underruns/overruns.
- **Fix:** `overlay_honor400/audio_policy_configuration_honor400.xml` removes `<mixPort name="raw">` and its 16 route references (bind-mounted RO over Guest `sku_crow_qssi` and `sku_crow`). `inner.sh` moves `audioserver` to `/dev/cpuset/foreground` + `/dev/blkio/foreground`, sets `ionice -c 1 -n 4`, and grants `FastMixer`/`FastCapture` threads `chrt -f -p <tid> 3` (`SCHED_FIFO 3`).

## 29. Isolated Guest Lock Screen & Honor 400 Optical UDFPS (`UID 90` / `gid=90`)
- **Geometry:** `overlay_honor400/res/values/config.xml` sets `config_udfps_sensor_props=[632, 2469, 100]`.
- **Local Lock (`OneOSGuestLock` + `guest_local_lock.py`):** Android 16 `LockSettingsService` lacks `invalidateCredentialTypeCaches(I)V`, leaving `mCredentialTypeCache` stuck at `-1 (NONE)` (`mSecure: false`). Fixed by calling `LockPatternUtils.invalidateCredentialTypeCache()V`.
- **Isolated `gid=90` FP (`HonorGuestFp` + `honor_guest_fp.py` + `guest_fp_own_cleanup.py`):** Uses `IGateKeeperService$Stub.asInterface(b)` reflection on `UID 90`, redirects `HidlToAidlSessionAdapter` active group to `gid=90` (`/data/vendor_de/90/fpdata`), and uses `oneos_guest_fp_own` marker so Host `User 0` Gatekeeper/FP data is never touched.
- **LHBM + TP Switch:** Calls `IExtBiometricsFingerprint@2.2::sendCmdToHal(52/62)` (HIDL tx `20`) and `vendor.honor.hardware.tp@1.0::ITouchscreen::hwSetFeatureConfig(2, "1,1"/"1,0")` (HIDL tx `39`, sysfs fallback `/sys/touchscreen/fingerprint_switch_ctrl`).
- **Clipped White Artifact on Sensor Icon (`pixel_pitch=-1`):** Fixed by adding `<item name="pixel_pitch" format="float" type="dimen">55.28</item>` (`25400 / 459.44 dpi`) in `overlay_systemui/res/values/config.xml`.

## 30. Termux `app_process` `libc++.so` Not Found & `crash_dump64` `unlabeled` Symlinks
- **Root Cause:** `chcon -R` without `-h` skipped symlinks, leaving 22 entries in `apex.raw` and 4 in `system_ext.raw` labeled `u:object_r:unlabeled:s0`, blocked under Enforcing.
- **Fix:** Switched `prepare.sh` to `chcon -hR` and explicit `find ... -type l -exec chcon -h` labeling (`system_lib_file` for `lib`/`lib64` symlinks, `system_file` for others).

## 31. Dual-OS Termux `hl` Menu, `PATH`/`LD_PRELOAD` Leak & KSU `prune_allowlist`
- **Root Cause 1:** Termux passes a `PATH` without `/system/bin` and `LD_PRELOAD=.../libtermux-exec.so`, causing `hl` to fail `dumpsys` and misreport the active OS.
  - **Fix:** `hl` and `hl_menu.sh` force `PATH=/system/bin:/system/xbin`, `unset LD_PRELOAD LD_LIBRARY_PATH`, and use absolute `/system/bin/timeout` / `/system/bin/dumpsys` plus a `/proc/$ss/root != /proc/1/root` fallback.
- **Root Cause 2:** Returning to MagicOS triggers KernelSU's `prune_allowlist`, dropping Guest UIDs `>=15000`.
  - **Fix:** `return.sh` saves active Guest root profiles to `$STAGE/guest_ksu_profiles/*.json` (`save_guest_ksu_profiles`) and `switch.sh` restores them with the full `"root":{...}` JSON schema (`restore_guest_ksu_profiles`).
- **Root Cause 3:** Oneshot `bms_behavior` restarted post-boot; added to `hl_watchdogs` in `switch.sh`.

## 32. Delayed `AP_S_PANIC` After `hl back` (`port-bridge` `IABT` from `susfs_guard_lkm` Unload)
- **Root Cause:** `last_kmsg` showed `Comm: port-bridge`, `EC = 0x21: IABT`, `[last unloaded: susfs_guard_lkm]`. Daemons sleeping inside a hooked syscall return to unmapped memory after `ksud susfs unload` (`rmmod`), panicking minutes later.
- **Fix:** Removed `ksud susfs unload` completely from `runtime/return.sh`. Return now clears `/proc/susfs_*` rules (`avc_spoof=0`, `hide_modules=clear`, `sus_path=clear`, `hide_mounts=reset`) and leaves the LKM loaded in **pass-through** mode. Host MagicOS passes Play Store certification and `3/3 STRONG` Play Integrity in this state.

## 33. `hlinstld` `SIGSEGV` When Launching `hl up` from Host Termux (`ASEC_MOUNTPOINT`)
- **Root Cause:** Termux lacks `ASEC_MOUNTPOINT=/mnt/asec`, `ANDROID_STORAGE`, `ANDROID_ASSETS`, and `ANDROID_BOOTLOGO`, causing `installd::init_globals_from_data_and_root()` to dereference `NULL` (`__strlen_aarch64`).
- **Fix:** `inner.sh` explicitly exports the full sterile `/init.environ.rc` environment after `pivot_root` and fails fast if `hlinstld` does not register within 5 s. `hl` starts `switch.sh`/`return.sh` via `env -i` with the exact same environment.

## 34. Flashlight Brightness Slider Note (`flashlight_strength`)
- Honor 400 HAL supports 12 levels (`android.flash.info.strengthMaximumLevel=12`), but LineageOS 23.2 GSI compiles `com.android.systemui.flashlight_strength=false` (stripped by R8). Other GSIs compiled with it enabled work out of the box. On the current LineageOS 24.0 (Android 17) GSI, the built-in 12-level flashlight strength slider works out of the box.

## 35. Hardware Double-Tap to Wake (DT2W) & Black-DOZE Screen-Off Optical UDFPS
- **Goal:** AOD off, single-tap off, double-tap wake on, single-press screen-off optical UDFPS directly unlocking `DOZING → GONE` with near-zero idle drain.
- **Root Cause:** `thp.ko` (`input_mt_wrapper`, `vendor=0x2888, product=0x2000`) emits `scancode 59` (double-tap), `251` (single-tap), and `705` (`AOD_FINGER_DOWN`). During screen-off wake, both `thp.ko` (`tp_event=6`) and `aptouch_daemon` (`tp_event=1`) send spurious `FINGER_UP` events inside the HAL's 200 ms `do_optical_capture_hbm_wait`, aborting capture. Calling `IPowerManager.wakeUp()` drew the full lockscreen (`~480 ms` flash).
- **Fix:**
  - `overlay_honor400/Vendor_2888_Product_2000.kl` maps only `key 59 WAKEUP` (+ volume/power), leaving `251` and `705` unmapped; overlay enables `config_supportDoubleTapWake=true`, `config_screen_off_udfps_enabled=true`, and `config_screen_off_udfps_default_on=true`.
  - `inner.sh` sets `easy_wakeup_gesture=0x0001` and `udfp_enable=1` (`switch.sh`/`return.sh` save and restore `orig_udfp_enable=0`).
  - `selinux_rules.txt` allows `system_server` access to `sysfs_touchscreen` and `dev_fingerprint`.
  - `HonorGuestFp.onAcquired(6, 1105)` calls `/dev/fingerprint` `FP_IOC_CMD_DISABLE_IRQ` (`0x6602`) to mask spurious `FINGER_UP` events and calls `PowerManagerInternal.setDozeOverrideFromDreamManager(3, 0, 0.0f, false)` (black `Display.STATE_DOZE`), restoring IRQ via `ENABLE_IRQ` (`0x6601`) on completion/cancel/error or a `1500 ms` safety timeout.
- **Verified Overnight Idle:** ~0.27%/hr deep-sleep drain with 0 false triggers and 0 AVC denials (11 h test with radios off).

## 36. Upgrading to MagicOS 11 (Android 17) & LineageOS 24.0 GSI
- **Context:** Host updated to MagicOS `11.0.0.131` (Android 17, API 37, `sdk_full=37.0`, Kernel `5.15.194`) with LineageOS 24.0 EXT4 GSI (`arm64_buN4`). (Final Android 16 / MagicOS 10 / DFRoot baseline is archived on branch `magicos10-a16`, tag `v1.0-magicos10-a16`.)
- **Toolchain:** `ANDROID_BUILD_TOOLS_VER=37.0.0`, `ANDROID_API=37.0` (`platforms/android-37.0/android.jar`), and integer `ANDROID_SDK_INT=37` for `--min-api` / `--target-sdk-version`.
- **Key Fixes Ported:**
  1. **Smali anchors (`patcher/build_overlays.py`):** Dual A16/A17 register layouts in `ReconcilePackageUtils.smali`, dynamic register matching in `PackageInfoUtils.smali`, `"warmUp": 29` in `ICameraService` check, and graceful skip when `ComputerEngine.isMicrogSigned` is absent in A17.
  2. **`libsensorservice.so` (`scripts/patch_sensorservice.py`):** Dual `A16`/`A17` byte-pattern variants (`convertToSensorEvent` shifted on A17).
  3. **`build_cam_shim.py`:** Filters optional `CAM_BINS` by existence (handles missing `dms.jar` on MagicOS 11) and checks `m_nat >= 49`.
  4. **Universal GSI cleanup (`runtime/prepare.sh`):** Prefers `gapps/core/`, normalizes `test-keys` → `release-keys`, strips duplicate bundled GApps/microG/IMS payloads (`~300 MB` saved), adds `npumanager webapp` to `GSI_APEX_LIST`, and bumps `SYS_PATCH_SIG=v2` / `SEXT_SIG=v7`.
  5. **Stale `orig_sdk_full` RescueParty guard (`runtime/switch.sh`):** Clears stale `host_backup/{orig_*,snap,host_vold.pid}` whenever Host `ro.build.fingerprint` changes (preventing `36.0` from being restored onto Android 17 Host).
  6. **Fresh `apexdata` dirs (`runtime/prepare.sh`):** Pre-creates `$GDATA/misc/apexdata/{com.android.tethering/netstats,com.android.permission,com.android.wifi}` (`1000:1000`, `0700`) to avoid `NetworkStatsServiceInitializer` `IllegalStateException`.
  7. **MagicOS 11 `HnCamera2` `NumberFormatException` (`scripts/patch_hncamera_res.py`):** `remap_colliding_priv_attrs()` remaps colliding Honor `0x0112xxxx` private framework attrs in `resources.arsc` into unused `0x01120fXX` slots.
  8. **`HonorQtiIms` (`runtime/switch.sh`, `runtime/prepare.sh`):** Adds `persist.sys.phh.ims.caf=true` (deleted on return) and copies `libSurfaceUtil_jni.so`.
  9. **MagicOS 11 in-place `hl back` `IDnsResolver` error (`runtime/return.sh`):** Refreshes `netd` (`ctl.stop netd` → `sleep 1` → `ctl.start netd`) before `ctl.start zygote`.
  10. **Zero-data-loss `packages.xml` ABX migration:** System packages and shared system users can be migrated across differently signed GSIs via `abx2xml` → replace signing certs → `xml2abx` while leaving third-party apps and `15000+` UIDs untouched.
  11. **MagicOS 11 `HnCamera2` (`171.0.10.791`) 6 s shutter delay, unsaved 0-byte JPEGs, and work-profile gallery error (`runtime/prepare.sh`, `scripts/patch_hncamera_gallery.py`):**
      - *Missing `cfgsvr-V12-ndk.so`:* MagicOS 11's `libPostCamera_jni.so` links against `vendor.honor.hardware.camera.cfgsvr-V12-ndk.so` (`prepare.sh` previously staged only up to `V11`/`@1.5`). The resulting `dlopen` `UnsatisfiedLinkError` left `PostCamera.nativeRegisterService` unbound, causing `ShutterOptimizationController` to stall for its full 6000 ms timeout (`available cost 6836 ms`) and preventing HAL JPEGs from returning to `PostPictureCallback` (leaving `.thumbnail` files in `DCIM/Camera/cache/` and 0-byte MediaStore placeholders). Staging `cfgsvr-V12-ndk.so`, `cfgsvr-V14-ndk.so`, `cfgsvr@1.6.so`, `cfgsvr@1.7.so`, and `libiAwareSdkCore.so` in `runtime/prepare.sh` restores `PostCamera` (`cfgsvr V1_5`, `return: 0`), drops capture latency from **`6836 ms` → `377 ms`**, and saves valid Exif JPEGs.
      - *`"gallery is uninstalled "` guard & `onPause()` `HnRenderNodeAnimator` crash:* On LineageOS (where only `org.lineageos.glimpse` exists), `AppUtil.getGalleryName()` returns `null`, so `P8/M.smali` displays the work-profile gallery toast and returns before reaching `Util.transToGallery()`. Additionally, the MagicOS-only `HnRenderNodeAnimator.getAnimator()` stub returns `null`, crashing `HnCamera2.onPause()` via `AnimatorSet.playTogether()` when Glimpse opens. `scripts/patch_hncamera_gallery.py` now bypasses `if-nez v3, :cond_1` → `goto :cond_1` in `P8/M.smali` (leaving `getGalleryName()` untouched so `h2/t.smali` and `n.smali` keep working) and forces `CameraUtil.isSupportShareElementGalleryAnim()` to return `false`. Result: `android.provider.action.REVIEW` opens `org.lineageos.glimpse/.ViewActivity` (`result code=0`), and returning via Back keeps the same `com.hihonor.camera` PID with zero crashes.

## 37. Android 17 `zygote_next` Host/Guest Mismatch (App Launch Freezes & `SIG 35`)
- **Symptom:** After upgrading to Android 17, KernelSU Next hung on its splash screen and the entire UI stuttered roughly every ~102 s (`crash_dump64` dumping `system_server` on `signal 35`).
- **Root Cause:** Android 17's `NativeZygoteProcess` launches `zygote_next` over `/dev/socket/zygote_next` (`SOCK_SEQPACKET`) for native-only sandboxed services (e.g. Chromium-based browsers). Host MagicOS 11's `zygote_next` cannot see Guest `/data/app/...`, panics, and sends Guest `ActivityManager:procStart` into a massive `Connection refused` retry loop blocking all new app launches.
- **Fix:**
  - `native/zygote_exec.c`: Added `make_seqpacket_socket()` (`u:object_r:zygote_next_socket:s0`) and `--zygote-next` launcher mode.
  - `runtime/switch.sh` & `hl_watchdogs.sh`: Stop/kill Host `zygote_next`, reset `zygote.zygote_next.server_ready=false`, and suppress Host respawn.
  - `runtime/inner.sh`: Start Guest `zygote_next` via `setsid /system/bin/sh -c '/data/local/hlbin/zygote_exec --zygote-next; ...'` (non-session-leader child to avoid `setpgid(0,0)` `EPERM`) before `setenforce 1`.
  - `runtime/return.sh`: Kill Guest `zygote_next`, remove `/dev/socket/zygote_next`, and delete `zygote.zygote_next.server_ready`.
  - `runtime/selinux_rules.txt`: Added 6 minimal `native_app_zygote` / `zygote_next_socket` rules (prevents `EBADF` under `Enforcing`).

## 38. Mobile Data Disabled After In-Place Upgrade (`mobile_data1=0`)
- **Symptom:** Cellular voice/LTE showed `IN_SERVICE`, but mobile data never connected even with `settings get global mobile_data=1`.
- **Root Cause:** Per-subscription `settings get global mobile_data1` remained `0` (`Data disallowed reasons: DATA_DISABLED`).
- **Fix:** Run `cmd phone data enable` and `settings put global mobile_data1 1` inside Guest.

## 39. Post-Upgrade UI Stutter, ART AOT Compilation & `vendor_location` AVC Spam
- **Root Cause:** After clearing `dalvik-cache` during upgrade, apps ran in `status=verify` mode, and `vendor_location` spammed `avc: denied { find }` for `ISensorManager` (`u:object_r:fwk_sensor_hwservice:s0`) once per second.
- **Fix:** Compile core UI packages with `cmd package compile -m speed -f` (`systemui`, `launcher3`, `settings`, `phone`, `gms`, `vending`) followed by `cmd package compile -m speed-profile -a`; add `allow vendor_location fwk_sensor_hwservice hwservice_manager { find }` to `runtime/selinux_rules.txt` (total 77 rules).

## 40. KernelSU Next Second-Launch Spinner / `ANR` Deadlock (`ensure_app_storage.sh` `chmod a-w`)
- **Symptom:** KernelSU Next opened normally right after boot (or after clearing cache), then hung on the spinner and triggered an `ANR` on subsequent launches.
- **Root Cause:** `ensure_app_storage.sh` ran `find ... \( -name '*.apk' -o -name '*.jar' -o -name '*.dex' \) -perm -0200 -exec chmod a-w {} +` over `/data/user_de/0`, stripping the write bit (`0444`) from KernelSU Next's `libsu` DCL cache jar (`user_de/0/<pkg>/cache/main.jar`). On the next launch, `libsu` failed with `EACCES` without signaling its condition variable, deadlocking the UI thread.
- **Fix:** Exclude `! -path '*/cache/main.jar'` in `runtime/prepare.sh`'s `ensure_app_storage.sh` generator.

## 41. Background Watchdog, GPU Boost & Log-Noise Sweep (`RT_Monitor`, KGSL `0664`, `hl_watchdogs.sh`)
- **Issues & Fixes:**
  1. **102.4 s `hangdetect_userpet` `SIG 35` tombstone loop + `honor_hung_task` re-arm:** `/proc/hangdetect/userpet_disable=1` only suppresses panic, not `user_pet_bite()` dumping `system_server` every 102.4 s (`~3.4 MB` per dump), and Host `init.honor.debug.rc` re-enables `/sys/kernel/hungtask/*` on `sys.boot_completed=1`. Added `native/zygote_exec.c --kick-rt-monitor [secs]` (`ioctl("/dev/RT_Monitor", 0x8004700aUL, 150)`), kicked from `switch.sh`, `hl_watchdogs.sh`, and `inner.sh`'s `boot_completed` watcher (which also re-disarms `hungtask`).
  2. **Broken Adreno GPU boost (`ANDR-PERF-UTIL` flood):** `/sys/class/kgsl/kgsl-3d0/min_pwrlevel` was `0644 system:system`, and `perf-hal` (`gid=1000`, `dontaudit dac_override`) could not write it. `switch.sh` sets `chmod 0664` (clean DAC write via existing `system` group) and `return.sh` restores `0644`.
  3. **Noisy `log.tag.*` & watchdog CPU overhead:** Silenced `sensors`, `aptouch_daemon`, `android.system.suspend-service` (`W`), and `afehal` (`S`) in memory (restored on return). Extracted `hl_watchdogs` into `$BACKUP/hl_watchdogs.sh` using a single-pass `getprop | awk` hash lookup (`~0.2%` CPU instead of spawning ~38 `getprop` forks per tick).
  4. **Diagnostics:** Added `WATCHDOG, GPU BOOST & DISPLAY` summary to `hl power`.

## 42. KernelSU Next `v3.5.0` (`uapi: 7`) + Sesame Root & SUSFS `create_gate` Linux 5.15 `AP_S_PANIC` Fix
- **Context:** MagicOS 11 (Android 17) temp root switched to **[Sesame Root](https://github.com/Haoyu-UT/sesame-root)** with KernelSU Next `v3.5.0` (`uapi: 7`). Because spoofed manager package names change across updates, `runtime/prepare.sh` now scans both `$GDATA/app/*/*/lib/arm64/libksud.so` and `$GDATA/app/*/lib/arm64/libksud.so` dynamically to apply `patch_ksud_guest_ns` and clear `user_de/0/<pkg>/cache/main.jar`.
- **Upstream `v3.5.0` `susfs_guard_lkm` Panic on `<6.13` Kernels:**
  - **Symptom:** Opening the KSU Next manager in Guest triggered a `null_pointer` `AP_S_PANIC` inside `mnt_want_write+0x18` ← `susfs_create_vfs_lock` ← `create_wrap_mkdirat` (`x0=0`).
  - **Root Cause:** `v3.5.0` `susfs_create_vfs.c` types `filename_parentat()` as `struct filename *` (Linux `6.13+` ABI). On Linux `5.15`, returning a 32-bit `int` error (`-EACCES` → `0x00000000fffffff3`) bypasses `IS_ERR()` and passes `NULL` to `mnt_want_write()`.
  - **Fix (`runtime/switch.sh`):** On `<6.13` kernels (`5.*|6.[0-9]|6.1[0-2]`), extract the embedded module with `ksud debug extract-binary` and load it via `ksud insmod <ko> fail_layer=7` to skip only the faulty `create_gate` layer (`SUSFS_L_CREATE_GATE=6`, `id+1=7`), keeping all other SUSFS layers active and refusing to fall back to bare `ksud susfs load`.
