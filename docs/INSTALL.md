# Installation & Daily Usage Guide

This guide is written step by step so even readers with minimal developer experience can build and run LineageOS 24.0 on a **Honor 400 (`DNY-NX9`)** running **MagicOS 11 (`11.0.0.131`)**.

> [!NOTE]
> Still on **MagicOS 10 (`10.0.0.208`) / Android 16 / DFRoot**? Use the archived **[`magicos10-a16` branch](https://github.com/pl44typus/HonorLineage/tree/magicos10-a16)** (`v1.0-magicos10-a16`).

> [!WARNING]
> **Read the Safety Rules (Section 7) before running anything.** Always keep your Host MagicOS screen lock and automatic OTA updates **disabled**.

---

## 1. Phone Prerequisites (Host MagicOS 11)
1. **Confirm model & firmware:** Settings → About phone → `DNY-NX9`, MagicOS `11.0.0.131` (Android 17, API 37).
2. **Disable Host screen lock:** Remove PIN, pattern, password, and fingerprint on MagicOS. *(You will set your own isolated PIN/pattern/fingerprint inside LineageOS later — Host stays unlocked and untouched.)*
3. **Disable MagicOS automatic OTA updates:** System & updates → Software update → Settings → turn off auto-download/auto-update.
4. **Developer Options:**
   - Enable **USB debugging**.
   - Enable **Allow ADB debugging in charge only mode** so ADB stays connected during Guest ↔ Host transitions without asking for USB mode.
5. **Obtain temporary root:** Activate **[Sesame Root](https://github.com/Haoyu-UT/sesame-root)** + **[KernelSU Next](https://github.com/KernelSU-Next/KernelSU-Next)** (`v3.5.0`, `uapi: 7`) temp root.
6. **Keep Host MagicOS vanilla:** Disable any KernelSU modules on Host MagicOS. Do not install system-modifying modules on the Host side. (Optionally install **Termux** on Host for convenient menu control.)

---

## 2. PC Prerequisites (Linux / Windows WSL2 / macOS VM)
The build scripts expect an **x86_64 Linux** environment (`bash`, `debugfs`, `simg2img`, and the `linux-x86_64` Android NDK).

> [!TIP]
> You do **not** need a dedicated Linux PC:
> - **Windows:** Run `./build.sh` inside **WSL2** (e.g., Ubuntu) or a Linux VM. For ADB pull/push, pass USB through with `usbipd-win` or run native Windows `adb.exe`.
> - **macOS:** Run `./build.sh` inside an **x86_64 Linux VM** (e.g., **UTM**, **OrbStack**, or **Lima**) or **Docker** (`--platform linux/amd64` on Apple Silicon). You can still use native macOS `adb` for device pull/push.

Install these tools inside your Linux environment:

- **JDK 21** (`java`, `javac`, `keytool`)
- **Android SDK** with:
  - `platforms;android-37.0` (`android.jar` — note the dotted directory name; integer SDK flags use `ANDROID_SDK_INT=37`)
  - `build-tools;37.0.0` (`aapt2`, `d8`, `zipalign`, `apksigner`)
  - **Android NDK** (e.g., `ndk;30.0.16248370` or another recent NDK with `aarch64-linux-android*-clang`)
- **`apktool.jar`** (download from the official Apktool releases and place it at `tools/patch/apktool.jar`, or export `APKTOOL_JAR=/path/to/apktool.jar`)
- **System packages:** `python3`, `adb` (`android-tools`), `e2fsprogs` (`debugfs`), and `simg2img` (if converting a sparse `.img` GSI)

Default lookup paths in `scripts/toolchain.env` (override any variable if your setup differs):
- `JAVA_HOME`: `~/.local/opt/jdk21`, `/usr/lib/jvm/java-21-openjdk`, or auto-detected from `javac` on `PATH`
- `ANDROID_SDK_ROOT`: `~/.local/opt/android-sdk` or `~/Android/Sdk`
- `ANDROID_BUILD_TOOLS_VER`: prefers `37.0.0` or highest installed version
- `ANDROID_API` / `ANDROID_SDK_INT`: defaults to `37.0` / `37`
- `ANDROID_NDK_HOME`: auto-picks highest version under `$ANDROID_SDK_ROOT/ndk/`
- `APKTOOL_JAR`: `./tools/patch/apktool.jar`

A debug signing keystore (`~/.android/debug.keystore`) is generated automatically if missing.

---

## 3. Obtain a LineageOS 24.0 GSI
1. Download a **LineageOS 24.0 (Android 17, API 37) ARM64 A/B EXT4 GSI** image from a trusted community source (Vanilla is cleanest; universal GSIs with bundled GApps/microG/IMS payloads are also stripped cleanly by `prepare.sh` during `system.raw` baking).
2. Extract the archive so you have the `.img` file, and place it inside the `gsi/` folder of this repo:
   ```bash
   mkdir -p gsi
   mv /path/to/lineage-24.0-*.img gsi/
   ```
3. You can either leave it as `gsi/*.img` (and `./build.sh` will automatically convert sparse images with `simg2img` or symlink raw EXT4 images to `gsi/system.raw`), or name it `gsi/system.raw` directly.

> **Why Vanilla?** Using a Vanilla GSI lets `./build.sh` and `prepare.sh` cleanly layer your chosen Google services mode (`none`, `gapps`, or `microg`) without conflicting with pre-baked packages.

---

## 4. Pull Required Files from Your Own Honor 400 (Read-Only)
Because proprietary Honor/Qualcomm files cannot be redistributed on GitHub, pull them straight from your own phone over ADB. This script performs **zero writes** to the device:

```bash
./scripts/pull_host_dump.sh
```

Required files pulled into `host_dump/` (ignored by Git):
- `framework/services.jar`, `framework/framework.jar`, `framework/framework-magic.jar`
- `etc/media_codecs_crow_v0.xml`
- Optional (for VoLTE, Honor Camera, NFC): `framework-res-hnext.apk`, `apps/HnCamera2.apk`, `apps/ims.apk`, `system_ext/framework/*.jar`, native camera libs

---

## 5. Configure & Build
Run the interactive setup wizard and build pipeline:

```bash
./build.sh
```

The wizard asks simple yes/no questions for every optional feature and saves your answers to `config.env` (ignored by Git):
- Google services mode: **Vanilla (`none`)**, **Minimal Core GApps (`gapps`)**, or **microG (`microg`)**
- Honor VoLTE / 5G IMS (`HL_ENABLE_IMS`)
- Real APEX NFC (`HL_ENABLE_NFC`)
- Honor stock camera `HnCamera2` (`HL_ENABLE_HNCAMERA`)
- Material 3 Charge Control app (`HL_ENABLE_BYPASS_TILE`)
- Guest-only SUSFS Guard LKM (`HL_ENABLE_SUSFS`)
- Advanced add-ons: Guest-Native NyaZygisk patch and Shizuku-Next patcher

To rebuild later without re-answering questions:
```bash
./build.sh --yes
```
To wipe `work/` and `out/` and rebuild cleanly:
```bash
./build.sh --clean --yes
```

Every build automatically runs `patcher/guard_verifier.py` (must report **`0 violations`**) and generates a fresh `out/manifest.sha256`.

---

## 6. Deploy & First Boot
Connect your temp-rooted Honor 400 via USB and run:

```bash
./deploy.sh
```

This verifies `out/manifest.sha256` on both PC and device, pushes `runtime/`, `out/`, `config.env`, `gsi/system.raw`, and (if enabled and present) `gapps/core/` or `microg/`, then installs `/data/adb/ksu/bin/hl`.

Now boot LineageOS 24.0:
```bash
adb shell "su -c 'hl up'"
```
Wait **~30–45 seconds** for the first boot (the screen turns off and comes up with LineageOS). You can monitor progress with:
```bash
adb shell "su -c 'hl status'"
adb shell "su -c 'hl logs'"
```

### Optional post-boot conveniences
- **Install the interactive Termux menu** (works inside both Guest and Host Termux):
  ```bash
  adb shell "su -c 'hl install-termux'"
  ```
  Afterward, just type `hl` inside Termux to switch OSes, reload Guest, check status, or reboot.
- **Install the Material 3 Charge Control app** (if built):
  ```bash
  adb install -r out/HonorBypassTile.apk
  adb shell "su -c 'hl grant-tile'"
  ```
  Add the **Charging** tile in Quick Settings.
- **Set up Guest lock screen & optical fingerprint:** Go to LineageOS Settings → Security & privacy → Screen lock / Fingerprint. It is stored strictly in Guest data and isolated `UID 90` (`/data/vendor_de/90/fpdata`), never touching Host `User 0`.

---

## 7. Critical Safety Rules & Recovery
1. **Never run `ksud susfs unload`.** Unloading `susfs_guard_lkm` while a daemon like `port-bridge` sleeps inside a hooked syscall triggers a delayed `IABT` kernel panic (`AP_S_PANIC`). `hl back` safely disarms `/proc/susfs_*` rules and leaves the module in pass-through mode.
2. **Wait for `hl back` to finish before calling `hl up`.** Check `hl status` until it reports `MagicOS 11 (host)` before switching back to LineageOS.
3. **Never run global `mount --make-rprivate /` or `ksud soft-reboot`.**
4. **Always use `hl` to switch OSes.** It sets a sterile `/init.environ.rc` environment (`ASEC_MOUNTPOINT=/mnt/asec`) and strips Termux's `PATH`/`LD_PRELOAD` so `hlinstld` does not crash.
5. **Instant recovery:** If anything ever looks stuck or wrong, simply **reboot the phone** (`adb reboot` or hold Power). Temporary root resets and your phone boots cleanly into 100% stock MagicOS 11.
6. **Updating scripts/overlays without re-pushing the GSI:**
   ```bash
   ./deploy.sh --skip-gsi
   adb shell "su -c 'hl reload'"
   ```
