#!/usr/bin/env bash
set -euo pipefail

BASE="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=toolchain.env
. "$BASE/scripts/toolchain.env"
JDK="$JAVA_HOME/bin"
SDK="$ANDROID_SDK_ROOT"
BT="$SDK/build-tools/$ANDROID_BUILD_TOOLS_VER"
ANDROID_JAR="$SDK/platforms/android-$ANDROID_API/android.jar"
SRC="$BASE/overlay_honor400"
WORK="$BASE/work/overlay_honor400"
OUT_APK="$BASE/out/honor400-framework-overlay.apk"
KEYSTORE="${HL_DEBUG_KEYSTORE:-${HOME}/.android/debug.keystore}"
hl_ensure_debug_keystore "$KEYSTORE"

export PATH="$JDK:$PATH"

rm -rf "$WORK"
mkdir -p "$WORK" "$BASE/out"

"$BT/aapt2" compile --dir "$SRC/res" -o "$WORK/res.zip"
"$BT/aapt2" link \
  -I "$ANDROID_JAR" \
  --manifest "$SRC/AndroidManifest.xml" \
  --min-sdk-version "${ANDROID_SDK_INT:-37}" \
  --target-sdk-version "${ANDROID_SDK_INT:-37}" \
  --auto-add-overlay \
  -o "$WORK/unaligned.apk" \
  "$WORK/res.zip"

"$BT/zipalign" -p -f 4 "$WORK/unaligned.apk" "$WORK/aligned.apk"
"$BT/apksigner" sign \
  --ks "$KEYSTORE" \
  --ks-key-alias androiddebugkey \
  --ks-pass pass:android \
  --key-pass pass:android \
  --out "$OUT_APK" \
  "$WORK/aligned.apk"
rm -f "${OUT_APK}.idsig"
chmod 644 "$OUT_APK"

echo "==> Built $OUT_APK"
"$BT/aapt2" dump badging "$OUT_APK"
"$BT/aapt2" dump resources "$OUT_APK" | grep -E "resource 0x|power_profile|config_automatic_brightness_available|config_evenDimmerEnabled|config_defaultPeakRefreshRate|config_mainBuiltInDisplayCutout|config_autoBrightnessDisplayValuesNits|rounded_corner_content_padding"

if [ -f "$SRC/display_id_4630946177425694594.xml" ]; then
  cp -f "$SRC/display_id_4630946177425694594.xml" "$BASE/out/display_id_4630946177425694594.xml"
  chmod 644 "$BASE/out/display_id_4630946177425694594.xml"
  echo "==> Copied $BASE/out/display_id_4630946177425694594.xml"
fi
if [ -f "$SRC/audio_effects_honor400.xml" ]; then
  cp -f "$SRC/audio_effects_honor400.xml" "$BASE/out/audio_effects_honor400.xml"
  chmod 644 "$BASE/out/audio_effects_honor400.xml"
  echo "==> Copied $BASE/out/audio_effects_honor400.xml"
fi
if [ -f "$SRC/audio_policy_configuration_honor400.xml" ]; then
  cp -f "$SRC/audio_policy_configuration_honor400.xml" "$BASE/out/audio_policy_configuration_honor400.xml"
  chmod 644 "$BASE/out/audio_policy_configuration_honor400.xml"
  echo "==> Copied $BASE/out/audio_policy_configuration_honor400.xml"
fi
if [ -f "$SRC/Vendor_2888_Product_2000.kl" ]; then
  cp -f "$SRC/Vendor_2888_Product_2000.kl" "$BASE/out/Vendor_2888_Product_2000.kl"
  chmod 644 "$BASE/out/Vendor_2888_Product_2000.kl"
  echo "==> Copied $BASE/out/Vendor_2888_Product_2000.kl"
fi
if [ -f "$SRC/gps_debug.conf" ]; then
  cp -f "$SRC/gps_debug.conf" "$BASE/out/gps_debug.conf"
  chmod 644 "$BASE/out/gps_debug.conf"
  echo "==> Copied $BASE/out/gps_debug.conf"
fi
if [ -f "$SRC/host_installd_honor.txt" ]; then
  cp -f "$SRC/host_installd_honor.txt" "$BASE/out/host_installd_honor.txt"
  chmod 644 "$BASE/out/host_installd_honor.txt"
  echo "==> Copied $BASE/out/host_installd_honor.txt"
fi

# Also build static SystemUI RRO overlay (60fps screen recorder cap for SM7550 1-pipe encoder)
SYSUI_SRC="$BASE/overlay_systemui"
SYSUI_WORK="$BASE/work/overlay_systemui"
SYSUI_OUT="$BASE/out/honor400-systemui-overlay.apk"
if [ -d "$SYSUI_SRC" ]; then
  rm -rf "$SYSUI_WORK"
  mkdir -p "$SYSUI_WORK"
  "$BT/aapt2" compile --dir "$SYSUI_SRC/res" -o "$SYSUI_WORK/res.zip"
  "$BT/aapt2" link \
    -I "$ANDROID_JAR" \
    --manifest "$SYSUI_SRC/AndroidManifest.xml" \
    --min-sdk-version "${ANDROID_SDK_INT:-37}" \
    --target-sdk-version "${ANDROID_SDK_INT:-37}" \
    --auto-add-overlay \
    -o "$SYSUI_WORK/unaligned.apk" \
    "$SYSUI_WORK/res.zip"
  "$BT/zipalign" -p -f 4 "$SYSUI_WORK/unaligned.apk" "$SYSUI_WORK/aligned.apk"
  "$BT/apksigner" sign \
    --ks "$KEYSTORE" \
    --ks-key-alias androiddebugkey \
    --ks-pass pass:android \
    --key-pass pass:android \
    --out "$SYSUI_OUT" \
    "$SYSUI_WORK/aligned.apk"
  rm -f "${SYSUI_OUT}.idsig"
  chmod 644 "$SYSUI_OUT"
  echo "==> Built $SYSUI_OUT"
  "$BT/aapt2" dump badging "$SYSUI_OUT"
  "$BT/aapt2" dump resources "$SYSUI_OUT" | grep -E "resource 0x|config_screenRecorder|rounded_corner_content_padding"
fi
