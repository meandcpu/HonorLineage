#!/usr/bin/env bash
# Read-only pull of Honor 400 (DNY-NX9) host framework jars, camera/IMS/NFC APKs,
# and key native/config files into host_dump/.
# ZERO writes to the device.
set -uo pipefail

BASE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DUMP="$BASE_DIR/host_dump"

mkdir -p "$DUMP/framework" "$DUMP/system_ext_framework" "$DUMP/apps" "$DUMP/native" "$DUMP/etc"

pull_req() {
  local src="$1" dst="$2"
  echo "[PULL req] $src -> $dst"
  if ! adb pull "$src" "$dst"; then
    echo "ERROR: required pull failed: $src" >&2
    exit 1
  fi
}

pull_opt() {
  local src="$1" dst="$2"
  echo "[PULL opt] $src -> $dst"
  if ! adb pull "$src" "$dst" 2>&1; then
    echo "WARN: optional pull skipped: $src" >&2
  fi
}

# Core framework jars
pull_req /system/framework/services.jar "$DUMP/framework/services.jar"
pull_req /system/framework/framework.jar "$DUMP/framework/framework.jar"
pull_req /system/framework/framework-magic.jar "$DUMP/framework/framework-magic.jar"
pull_opt /system/framework/framework-res-hnext.apk "$DUMP/framework/framework-res-hnext.apk"
pull_opt /system/framework/servicehost.jar "$DUMP/framework/servicehost.jar"
pull_opt /system/framework/telephony-common.jar "$DUMP/framework/telephony-common.jar"
pull_opt /system/framework/ims-common.jar "$DUMP/framework/ims-common.jar"
pull_opt /system/framework/camera.extensions.honor.impl.jar "$DUMP/framework/camera.extensions.honor.impl.jar"
pull_opt /system/framework/com.hihonor.nfc.jar "$DUMP/framework/com.hihonor.nfc.jar"
pull_opt /system/framework/framework-nfc.jar "$DUMP/framework/framework-nfc.jar"

# system_ext framework jars
for j in cameramedium.jar dms.jar postcamera.jar mediaarena.jar mediaarena_framework.jar \
         gimbal.jar ims-ext-common.jar qti-telephony-hidl-wrapper.jar qti-telephony-utils.jar; do
  pull_opt "/system_ext/framework/$j" "$DUMP/system_ext_framework/$j"
done

# Camera / IMS / NFC APKs (optional so builds with those flags disabled still succeed)
pull_opt /product_h/region_comm/oversea/app/HnCamera2/HnCamera2.apk "$DUMP/apps/HnCamera2.apk"
pull_opt /system/priv-app/HnCameraExtension/HnCameraExtension.apk "$DUMP/apps/HnCameraExtension.apk"
pull_opt /system_ext/priv-app/ims/ims.apk "$DUMP/apps/ims.apk"
pull_opt /system/app/NfcNci_45_oversea/NfcNci_45_oversea.apk "$DUMP/apps/NfcNci_45_oversea.apk"

# Native binaries (for ABI inspection)
pull_opt /system/lib64/libcamera_client.so "$DUMP/native/libcamera_client.so"
pull_opt /system/lib64/libcamera_metadata.so "$DUMP/native/libcamera_metadata.so"
pull_opt /system/bin/installd "$DUMP/native/installd"
pull_opt /system/bin/vold "$DUMP/native/vold"
pull_opt /system/bin/cameraserver "$DUMP/native/cameraserver"
pull_opt /system/lib64/libsensorservice.so "$DUMP/native/libsensorservice.so"
pull_opt /system/lib64/libstagefright.so "$DUMP/native/libstagefright.so"

# Config & permission XMLs
pull_req /vendor/etc/media_codecs_crow_v0.xml "$DUMP/etc/media_codecs_crow_v0.xml"
pull_opt /odm/etc/libnfc-hal-st.conf "$DUMP/etc/libnfc-hal-st.conf"
pull_opt /odm/etc/libnfc-nci.conf "$DUMP/etc/libnfc-nci.conf"
pull_opt /system/etc/permissions/camera_extensions.xml "$DUMP/etc/permissions/camera_extensions.xml"
pull_opt /system_ext/etc/permissions/ims_ext_common.xml "$DUMP/etc/permissions/ims_ext_common.xml"

echo "=== Host dump complete ==="
du -sh "$DUMP"/*
