# Optional Features Guide

> [!NOTE]
> The add-ons documented below (including GApps/microG layering, Honor Camera, VoLTE/IMS, Charge Control, SUSFS, NyaZygisk, and Shizuku-Next) were built for personal use and experimentation. **No guarantee of functionality, compatibility, or security is provided** — they are shared purely as experimental reference.

All optional features can be toggled interactively via `./build.sh` or by editing `config.env` (see `config.env.example`). Features that are also runtime toggles (`HL_GMS_MODE`, `HL_ENABLE_IMS`, `HL_ENABLE_HNCAMERA`, `HL_ENABLE_NFC`, `HL_ENABLE_SUSFS`) are read by `hl` from `/data/local/tmp/honorlineage/config.env` on both `hl up` and `hl reload`.

---

## 1. Google Services Mode (`HL_GMS_MODE`)
Choose one of three modes:

- **`none` (default — Vanilla):** No Google services are layered. Cleanest and smallest setup.
- **`gapps` (Minimal Core GApps):** Enables Play Store, Play Services, FusedLocation/NLP, and push notifications.
  - Because Google APKs cannot be redistributed, supply your own ARM64 Android 17 (API 37) core GApps tree under `gapps/core/`:
    ```text
    gapps/core/
    ├── etc/
    │   ├── permissions/
    │   └── sysconfig/
    ├── overlay/
    └── priv-app/
        ├── GoogleServicesFramework/
        ├── Phonesky/
        └── PrebuiltGmsCore/
    ```
  - `./deploy.sh` pushes `gapps/core/` automatically when `HL_GMS_MODE=gapps`.
- **`microg`:** Uses `microg/` if provided locally. Note that `patcher/build_overlays.py` includes LineageOS's restricted microG signature-spoofing patch for `user` builds (`ro.debuggable=0`).

---

## 2. Honor VoLTE & 5G IMS (`HL_ENABLE_IMS`)
- **What it does:** Patches Honor's `ims.apk` (`PhoneStateListener()` compatibility via `scripts/patch_ims_apk.py`), builds `honor_ims_shim.jar`, adds a path-gated signature carve-out for `/system_ext/priv-app/HonorQtiIms` in `services_patched.jar`, copies `libSurfaceUtil_jni.so` (MagicOS 11), sets memory-only `persist.sys.phh.ims.caf=true`, and configures `ro.telephony.default_network="33,33"` (NR/5G + LTE + VoLTE).
- **Disable if:** You only use Wi-Fi or don't want Honor's IMS stack (`HL_ENABLE_IMS=0`).

---

## 3. Real APEX NFC (`HL_ENABLE_NFC`)
- **What it does:** Unpacks `com.android.nfcservices.apex` from the LineageOS GSI into `system_ext.raw` alongside `libnfc_nci_jni.so` and applies the minimal `nfc ↔ system_suspend` SELinux rules.
- **Disable if:** You don't use NFC (`HL_ENABLE_NFC=0`).

---

## 4. Honor Stock Camera (`HL_ENABLE_HNCAMERA`)
- **What it does:**
  - Patches `cameraserver` (`scripts/patch_cameraserver.py`), `framework.jar`, and `libcamera_client.so` for `ICameraService` Binder alignment.
  - Builds `honor_cam_shim.jar` and `framework_magic_patched.jar` (`scripts/build_cam_shim.py`).
  - Replaces Honor-only custom interpolators and incompatible `alert_dialog*_magic.xml` layouts in `framework-res-hnext.apk` and `HnCamera2.apk`, and remaps colliding MagicOS 11 `0x0112xxxx` private framework attributes in `resources.arsc` to unused `0x01120fXX` slots (`scripts/patch_hncamera_res.py`).
  - Patches `HnCamera2` thumbnail preview fallback from `ACTION_VIEW` to `android.provider.action.REVIEW`, bypasses the MagicOS 11 `"gallery is uninstalled"` check in `classes2.dex`, and disables the MagicOS-only shared-element gallery animation (`HnRenderNodeAnimator` `onPause` crash fix) (`scripts/patch_hncamera_gallery.py`) so LineageOS `Glimpse` opens the full swipeable Camera album.
- **Disable if:** LineageOS's built-in `Aperture` camera is enough for you (`HL_ENABLE_HNCAMERA=0`).

---

## 5. Charge Control App (`HL_ENABLE_BYPASS_TILE`)
- **What it does:** Builds `out/HonorBypassTile.apk` (`dev.honorlineage.bypasscharge` v2.4), a lightweight Material 3 Quick Settings dialog backed by `runtime/hl_charge.sh` (staged to `/data/local/hlbin/hl_charge`):
  - **Bypass Charging:** Cuts battery charging (`enable_charger = default all 0`) while powering the device directly from USB — works screen-on and screen-off.
  - **3-Mode Charging Speed:**
    - **Fast (80 W):** 4:1 SuperCharge Turbo (`hsc 1`, `charge_turbo_enable = default dcp 1`) with automatic `sc 0` / `lvc 0` renegotiation pulse when upgrading from Balanced.
    - **Balanced (~25 W):** 2:1 charge pump (`hsc 0`, `sc 1`, `iin_thermal sc 6000`).
    - **Slow (~7–10 W):** Cool DCP charging (`hsc 0`, `sc 0`, `lvc 0`, `iin_thermal dcp 1200/1500`).
  - **Battery Saver toggle** + live `V / A / mA / W` telemetry (distinguishes truly full battery from active top-off charging).
- **Install on Guest:**
  ```bash
  adb install -r out/HonorBypassTile.apk
  adb shell "su -c 'hl grant-tile'"
  ```
  Then add the **Charging** tile from Quick Settings edit mode. `return.sh` automatically restores stock charging settings (`hl_charge.sh reset-stock`) when returning to MagicOS.
- **CLI equivalents:** `hl bypass [status|on|off|toggle]` and `hl charge [status|fast|balanced|slow|cycle]`.

---

## 6. Guest-Only SUSFS Guard LKM (`HL_ENABLE_SUSFS`)
- **What it does:** If your KernelSU Next `ksud` includes an embedded **SUSFS Guard LKM** (matching your kernel KMI, e.g., `android13-5.15`), `switch.sh` loads it into RAM strictly for the Guest session (no `autoload`, no `ksud feature save`). On `<6.13` kernels (such as `5.15`), `switch.sh` extracts the module with `ksud debug extract-binary` and loads it via `ksud insmod <ko> fail_layer=7` to skip the upstream KernelSU Next `v3.5.0` `create_gate` `filename_parentat` ABI bug (`AP_S_PANIC`) while keeping all other layers active (never falling back to unsafe bare `ksud susfs load`). `inner.sh` + `susfs_ctl` enable:
  - `susfs_enable_log=0`, `susfs_avc_spoof=1`
  - `hide_modules` (`kernelsu`, `susfs_guard_lkm`)
  - `sus_path=/data/adb`
  - 7 safe mount prefixes hidden from non-root processes (`hide_sus_mnts_for_non_su_procs=1`)
- **On `hl back`:** Rules are disarmed to **pass-through** mode. The LKM is **never unloaded** because `rmmod` causes a delayed `port-bridge` `IABT` kernel panic (see [TROUBLESHOOTING.md](TROUBLESHOOTING.md) §32).
- **Disable if:** Your `ksud` doesn't embed SUSFS or you prefer not to load it (`HL_ENABLE_SUSFS=0`).

---

## 7. Guest-Native NyaZygisk (Advanced — `patcher/nyazygisk_hl_guest_mode.patch`)
Stock Zygisk / NyaZygisk switches into Host PID 1's mount namespace (`switch_mount_namespace(1)`) and calls `take_over_umount()`, which breaks Host MagicOS isolation.

The provided patch (`patcher/nyazygisk_hl_guest_mode.patch`, targeting **NyaZygisk v2.7.2 / 508**) adds **`HL_GUEST_MODE=1`**:
- Keeps `zygiskd64_guest` inside the Guest mount namespace.
- Skips `take_over_umount()` and Host `CONTROLLER_SOCKET` takeover.
- Generates `/data/system_de/0/.nz/.salt` (`0600`) for salted abstract UNIX socket IPC.
- Pairs with `native/zygote_exec.c` (`PTRACE_TRACEME` → `SIGSTOP` → `zygisk-ptrace64 trace <pid> --spawn` handoff).

### How to build & enable
1. Clone upstream **NyaZygisk** at the matching `v2.7.2` tag/commit (e.g. `d647123`).
2. Set `HL_ENABLE_NYAZYGISK=1` and `NYAZYGISK_SRC=/path/to/NyaZygisk` in `config.env`, or apply the patch directly:
   ```bash
   git -C /path/to/NyaZygisk apply /path/to/HonorLineage/patcher/nyazygisk_hl_guest_mode.patch
   ```
3. Cross-compile `zygiskd` for `aarch64-linux-android` using your NDK (16 KB page alignment, `--hash-style=both`) following NyaZygisk's build instructions.
4. Copy the resulting binary to `out/zygiskd64_guest`.
5. Run `./build.sh --yes` (or update `out/manifest.sha256`), then `./deploy.sh --skip-gsi`.
6. Install the NyaZygisk module inside **Guest** `/data/local/tmp/honorlineage/data/adb/modules/zygisksu/` (never enable it on Host MagicOS).

---

## 8. Shizuku-Next Guest Mode (Advanced — `scripts/patch_shizuku_guest.py`)
Stock Shizuku-Next calls `setns()` into `/proc/1/ns/mnt` (Host PID 1) when started via root, failing to see Guest APKs and inheriting Host's `BOOTCLASSPATH`.

To patch a Shizuku-Next `libshizuku.so` safely (fail-closed ARM64 pattern matcher) and generate the matching Guest wrapper script (verified up to `v14.0.48-next` on Android 17):
```bash
python3 scripts/patch_shizuku_guest.py -i /path/to/libshizuku.so \
  -o out/libshizuku.real --write-wrapper out/libshizuku.so
```
Or set `HL_SHIZUKU_APK=/path/to/shizuku-next.apk` (or a `.so` path) in `config.env` before running `./build.sh`.

Inside the Guest, place the generated `libshizuku.real` and `libshizuku.so` wrapper inside Shizuku-Next's `lib/arm64/` directory (`chown 1000:1000`, `chmod 0755`, `chcon u:object_r:apk_data_file:s0`). The wrapper safely runs `nsenter -t $(pidof system_server) -m`, clears `LD_PRELOAD`/`LD_LIBRARY_PATH`, exports Guest `/data/local/tmp/classpath.rc`, and execs `libshizuku.real`.
*(Re-apply after any Shizuku-Next app update or major Android SDK upgrade because PackageManager re-extracts the stock `libshizuku.so`.)*
