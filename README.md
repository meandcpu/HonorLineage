# HonorLineage

**LineageOS 24.0 (Android 17 EXT4 GSI)** running inside an isolated `unshare -m` + `pivot_root` container on the **Honor 400 (`DNY-NX9` / `HNDNYX`)** — **MagicOS 11 (`11.0.0.131`)**, **locked bootloader**, and **temporary root** ([Sesame Root](https://github.com/Haoyu-UT/sesame-root) + [KernelSU Next](https://github.com/KernelSU-Next/KernelSU-Next) `v3.5.0`), without modifying Host partitions or Host user data.

> [!IMPORTANT]
> **About This Project & Disclaimer**
> - **Built with AI assistance by a non-developer.** This repository exists to document the working approach and scripts behind a showcase video rather than leave people with nothing to inspect or reproduce.
> - **Personal / experimental scope.** Everything in this repository — especially optional add-ons such as NyaZygisk, Shizuku-Next, Charge Control, and SUSFS — was built for personal use and experimentation. **No guarantee of functionality, compatibility, or security is provided**; it is shared purely as experimental and educational reference.
> - **No active maintenance or support.** This is not a commercial project or a promise to support every Honor device, firmware version, or bug report. Issues and feature requests may not be answered. You are encouraged to **fork it and adapt it** to your needs!
> - **Experimental & AS-IS.** Provided under the [GNU GPL v3.0](LICENSE) with **no warranty of any kind**. A full reboot resets temporary root and boots back into 100% stock MagicOS, but running low-level root/container scripts always carries risk — proceed at your own discretion.

> [!NOTE]
> **Looking for the previous Android 16 / MagicOS 10 / DFRoot baseline?**
> Development has moved to MagicOS 11 (Android 17) + LineageOS 24.0 + Sesame Root, since the device can no longer downgrade back to Android 16. The complete final **MagicOS 10 (`10.0.0.208`) + LineageOS 23.2 + DFRoot** snapshot is permanently archived on the **[`magicos10-a16` branch](https://github.com/pl44typus/HonorLineage/tree/magicos10-a16)** (tag **`v1.0-magicos10-a16`**) so none of that work is lost.

## Acknowledgements & Inspiration
This project stands on the shoulders of generous open-source work from the Android community:

**Core Foundation:**
- **[Sesame Root](https://github.com/Haoyu-UT/sesame-root)** by **Haoyu-UT** — temporary root on locked-bootloader MagicOS 11 (Android 17) devices, powering the current baseline.
- **[DFRoot](https://github.com/diabl0w/DFRoot)** by **diabl0w** — temporary root on locked-bootloader MagicOS 10 (Android 16) devices, which made the original release of this project possible (archived on `magicos10-a16`).
- **[KernelSU Next](https://github.com/KernelSU-Next/KernelSU-Next)** — kernel-based root management powering both Host temp root and Guest root isolation.
- **[OneLineage](https://github.com/WeWaffles/OneLineage)** by **WeWaffles** — architectural inspiration for the `unshare -m` + `pivot_root` GSI container hot-switch concept *(no OneLineage code is redistributed here)*.
- **[OneOS](https://github.com/fahadalijaved/OneOS)** by **fahadalijaved** and contributors (including **`vdcoolok`**, PR #152) — the Apache-2.0 smali Host-protection guards, `OneOSGuestLock`, `guest_fp_own_cleanup.py`, and the `guest_storage_guards.py` foundation adapted for Honor 400's isolated `hlinstld`.
- **[LineageOS](https://lineageos.org/)** & **[TrebleDroid](https://github.com/TrebleDroid)** (Pierre-Hugues Husson and contributors) — the Android 16/17 GSI ecosystem.

**Supporting & Optional Ecosystem Tools:**
- **[SUSFS](https://gitlab.com/simonpunk/susfs4ksu)** — optional Guest-only kernel-level hiding.
- **[NyaZygisk](https://github.com/HSSkyBoy/NyaZygisk)** (GPL-3.0) & **[Shizuku-Next](https://github.com/rushiranpise/Shizuku-Next)** (Apache-2.0) — supported via optional compatibility patchers only *(no upstream source or APKs redistributed)*.

See [NOTICE](NOTICE) for exact file-by-file attribution and modification notes.

---

## Tested Baseline
- **Device:** Honor 400 (`DNY-NX9` / `HNDNYX`, SM7550)
- **Host OS:** MagicOS `11.0.0.131` (Android 17, API 37, `sdk_full=37.0`), Kernel `5.15.194`, locked bootloader
- **Root method:** Temporary root via **[Sesame Root](https://github.com/Haoyu-UT/sesame-root)** + **[KernelSU Next](https://github.com/KernelSU-Next/KernelSU-Next)** (`v3.5.0`, `uapi: 7`)
- **Guest OS:** LineageOS 24.0 (Android 17, API 37) ARM64 A/B **EXT4** GSI

> **Scope & Porting Potential:** Only the exact Honor 400 (`DNY-NX9`) + MagicOS `11.0.0.131` + LineageOS 24.0 combination above is actively targeted here (with MagicOS `10.0.0.208` + LineageOS 23.2 + DFRoot archived on [`magicos10-a16`](https://github.com/pl44typus/HonorLineage/tree/magicos10-a16)), and binary/smali patches fail closed if expected signatures do not match (no guarantees for anything else). That said, with enough effort this approach may potentially be adapted to **other Honor devices, firmware versions, or other Android 16/17 GSI ROMs** — see [docs/GSI_PORTING_GUIDE.md](docs/GSI_PORTING_GUIDE.md) and [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

---

## What Works
- **Host Safety & Isolation:** Host `/system`, `/vendor`, `/odm`, `/product`, `/system_ext`, Host PID 1 (`TracerPid=0`), and Host `User 0` Gatekeeper/fingerprint data remain untouched.
- **Android 17 `zygote_next` & Smoothness:** Guest-native `zygote_next` (`SOCK_SEQPACKET` launcher in `native/zygote_exec.c`) isolates Android 17 `NativeZygoteProcess` apps (e.g. Chromium/WebView native sandboxes) from Host MagicOS 11; periodic `/dev/RT_Monitor` watchdog kicks eliminate `hangdetect_userpet` 102 s `SIG 35` freezes; KGSL `min_pwrlevel` `0664` restores Adreno GPU boost; single-pass `getprop | awk` `hl_watchdogs.sh` keeps watchdog overhead near zero; and `rounded_corner_content_padding=20dp` aligns status-bar corners symmetrically.
- **Connectivity & Daily Hardware:** 5G/LTE data, VoLTE + calls/SMS (optional `HonorQtiIms` with `persist.sys.phh.ims.caf=true` and `libSurfaceUtil_jni.so`), real APEX NFC, Wi-Fi, Bluetooth audio, IR blaster, GPS/NLP location, 120 Hz display, 60 fps screen recording, and working auto-brightness + proximity sensor (`libsensorservice_patched.so` with A16/A17 signatures + Honor 400 OLED display curve).
- **Audio & Microphone:** Honor microphone pre-processing (`audio_effects_honor400.xml` + `HonorGuestRecordScene` `RECORD_SCENE` dispatcher activating `libhonorprocessing_9.0.so` IMEDIA AGC/DRC/beamforming) and live audio+camera recording crackle fix (`audio_policy_configuration_honor400.xml` + `FastMixer`/`FastCapture` `SCHED_FIFO 3`).
- **Camera:** Optional Honor stock camera (`HnCamera2`) port (photo, 4K/1080p video, MagicOS 11 `0x0112xxxx` attr remap in `framework-res-hnext.apk`, gallery swipe fix for LineageOS `Glimpse`) alongside LineageOS `Aperture`.
- **Isolated Screen Lock & Optical UDFPS:** Local PIN/pattern/password lock (`OneOSGuestLock` + `invalidateCredentialTypeCache()V`) and isolated `UID 90` / `gid=90` (`/data/vendor_de/90/fpdata`) Honor 400 optical under-display fingerprint (`HonorGuestFp`, LHBM `52/62`, `ITouchscreen@1.0::hwSetFeatureConfig`, `pixel_pitch=55.28`, `BIOMETRIC_STRONG` Class 3).
- **Hardware DT2W & Screen-Off UDFPS:** Double-tap to wake (`Vendor_2888_Product_2000.kl`, single-tap unmapped, AOD off) plus black-DOZE screen-off optical UDFPS unlocking directly from `DOZING` to `GONE`.
- **Charge Control App (`HonorBypassTile` v2.4):** Optional Material 3 Quick Settings dialog with hardware **Bypass Charging**, 3-mode **80 W SuperCharge** control (Fast / Balanced / Slow with `4:1 HSC` renegotiation), Battery Saver toggle, and live electrical telemetry.
- **Optional Google Services & Root Extras:** Supports Vanilla (`none`), Minimal Core GApps (`gapps`), or microG (`microg`), plus optional Guest-only **SUSFS Guard LKM** (with `<6.13` kernel `fail_layer=7` `create_gate` bypass fixing upstream KSU Next `v3.5.0` Linux 5.15 `AP_S_PANIC`), **Guest-Native NyaZygisk** patch, and **Shizuku-Next** Guest namespace patcher (`--write-wrapper`). Many everyday apps (including banking apps, messaging, maps, and media apps) work normally.

---

## Honest Limitations
- **Host Screen Lock Must Be Disabled:** Host MagicOS requires screen lock and automatic OTA updates to stay disabled while using this setup. A full reboot returns the phone to unlocked stock MagicOS — consider this physical-security trade-off carefully before using it on a primary device.
- **Play Integrity:** Reports **`MEETS_BASIC_INTEGRITY`** inside the Guest container even though hardware TEE/RKP attestation passes cleanly (Host MagicOS stays `3/3 STRONG` when returning with pass-through SUSFS). The remaining signal is the container's `procfs` mount visibility (`/` on loop device, `/data` on staging path). See [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) §13.
- **SELinux Enforcing Caveat:** `setenforce 1` (`Enforcing`) is enabled inside the Guest, but to support container mounts, Android 17 `native_app_zygote`/`zygote_next_socket` IPC, and optional Zygisk injection, `zygote64` runs in `u:r:ksu:s0` and `runtime/selinux_rules.txt` (77 rules, including `vendor_location` `ISensorManager` silence) includes broader-than-stock rules (e.g. `tmpfs` execute, `system_server` `execmem`). Treat this as compatibility hardening, not stock Android MAC isolation.
- **No Face Unlock:** Honor 400 has no standard `IBiometricsFace` HAL; MagicOS uses a proprietary 2D service not available to AOSP/LineageOS.
- **No Built-in Flashlight Strength Slider on LineageOS 23.2/24.0:** The Honor HAL supports 12 levels, but LineageOS 23.2/24.0 GSIs compile `flashlight_strength=false`. Other GSIs compiled with that flag enabled work automatically.
- **No Proprietary Blobs Distributed:** This repo contains only source code, patches, and configs (~1–2 MB). You supply the LineageOS GSI and pull Honor's required files from **your own device**.

---

## Quick Start
1. Prepare your Honor 400 (temp root active via Sesame Root + KernelSU Next, Host screen lock & auto-OTA disabled) and a Linux build environment (native Linux, Windows via WSL2/VM, or macOS via Linux VM/Docker) — see [docs/INSTALL.md](docs/INSTALL.md).
2. Download a LineageOS 24.0 ARM64 A/B **EXT4** GSI and place it at `gsi/system.raw`.
3. Pull required Host files (read-only):
   ```bash
   ./scripts/pull_host_dump.sh
   ```
4. Configure optional features interactively and build everything:
   ```bash
   ./build.sh
   ```
5. Deploy to the phone and boot into LineageOS:
   ```bash
   ./deploy.sh
   adb shell "su -c 'hl up'"
   ```

---

## `hl` CLI Commands
Run on the phone as root (`su -c 'hl ...'`), or install the Termux wrapper with `hl install-termux`:

| Command | Alias | Description |
| :--- | :--- | :--- |
| `hl menu` | bare `hl` (Termux) | Interactive Termux control menu (Guest ↔ Host) |
| `hl up` | `hl u` | Switch from MagicOS 11 to LineageOS 24.0 (~30–45 s) |
| `hl back` | `hl b` | Return in-place to MagicOS 11 keeping temp root (~15–20 s) |
| `hl reload` | `hl r` | Direct Guest → Guest reload without waking MagicOS (~60–75 s) |
| `hl status` | `hl s` / bare `hl` (root) | Active OS, `system_server`, `hlinstld`, `artd`, NFC, SUSFS, battery & net |
| `hl power` | `hl health` | CPU, frequencies, temps, restarting services, suspend/wakeup & freezer |
| `hl bypass` | — | Hardware bypass charging: `status \| on \| off \| toggle` |
| `hl charge` | — | 3-mode charging speed: `status \| fast \| balanced \| slow \| cycle` |
| `hl grant-tile [pkg]` | — | Dynamically resolve package UID and grant KSU `allow_su=true` |
| `hl mods` | `hl m` | List Guest modules under `data/adb/modules` |
| `hl logs` | — | Tail `guest_boot.log`, `switch.log`, and `return.log` |
| `hl install-termux` | — | Install thin `hl` wrapper into Guest and Host Termux |
| `hl reboot` | — | Restore Host state and perform a full reboot into stock MagicOS |

---

## Repository Layout
```text
.
├── build.sh                  # Interactive wizard + full standalone build pipeline
├── deploy.sh                 # SHA-256 verified deployer to /data/local/tmp/honorlineage
├── config.env.example        # Template for optional features
├── runtime/                  # On-device orchestration (hl, hl_menu.sh, hl_charge.sh,
│                             #   prepare.sh, switch.sh, inner.sh, return.sh, selinux_rules.txt)
├── patcher/                  # GSI patcher (build_overlays.py, honor_storage_guards.py,
│   └── guards/               #   guard_verifier.py, 15 safety guards, OneOSGuestLock,
│                             #   HonorGuestFp, HonorGuestRecordScene, HonorApexBinderProxy,
│                             #   NyaZygisk Guest patch)
├── scripts/                  # Modular build & binary/XML patchers (pull_host_dump.sh,
│                             #   toolchain.env, IMS/camera/sensor/codecs/Shizuku patchers)
├── native/                   # Static aarch64 helpers (zygote_exec.c, susfs_ctl.c)
├── shim_ims/                 # Honor IMS/VoLTE Java shim sources
├── apps/bypass_tile/         # Material 3 Charge Control app (HonorBypassTile.apk v2.4)
├── overlay_honor400/         # Framework RRO, OLED curve, audio XMLs, keylayout, gps/installd configs
├── overlay_systemui/         # SystemUI RRO (pixel_pitch=55.28, 60 fps screen recorder)
└── docs/                     # Complete guides & troubleshooting catalog
```

---

## Documentation
- **[docs/INSTALL.md](docs/INSTALL.md)** — Beginner-friendly step-by-step setup, safety rules, and daily usage
- **[docs/OPTIONAL_FEATURES.md](docs/OPTIONAL_FEATURES.md)** — GApps/microG/Vanilla, HnCamera2, VoLTE, NFC, Bypass Charge, SUSFS, NyaZygisk, and Shizuku-Next
- **[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)** — Catalog of 42 real bring-up issues, root causes, and fixes
- **[docs/GSI_PORTING_GUIDE.md](docs/GSI_PORTING_GUIDE.md)** — Porting to another Android 16/17 EXT4 GSI (Golden Lessons #1–#17)
- **[docs/SAFETY_GUARDS.md](docs/SAFETY_GUARDS.md)** — How the Host-protection smali guards and `guard_verifier.py` work

## License
Licensed under the [GNU General Public License v3.0](LICENSE). Third-party licenses, copyright notices, and modification statements are listed in [NOTICE](NOTICE) and [LICENSES/Apache-2.0.txt](LICENSES/Apache-2.0.txt).
