#!/system/bin/sh
# honorlineage prepare.sh — Honor 400 (DNY-NX9) hardened read-only GSI staging & overlay setup.
# Fails closed if manifest.sha256 fails, any target escapes $ROOTFS via symlink, or host mounts change.
set -u

STAGE="${HL_STAGE:-/data/local/tmp/honorlineage}"
ROOTFS="$STAGE/rootfs"
OUT="$STAGE/out"
RT="${HL_RT:-$STAGE/runtime}"
BB="${BB:-/data/adb/ksu/bin/busybox}"
[ -x "$BB" ] || BB=$(command -v busybox 2>/dev/null || echo busybox)

HL_ENABLE_IMS="${HL_ENABLE_IMS:-0}"
HL_ENABLE_HNCAMERA="${HL_ENABLE_HNCAMERA:-0}"
HL_ENABLE_NFC="${HL_ENABLE_NFC:-1}"
HL_ENABLE_MICROG="${HL_ENABLE_MICROG:-1}"
HL_GMS_MODE="${HL_GMS_MODE:-}"
if [ -z "$HL_GMS_MODE" ]; then
  if [ "$HL_ENABLE_MICROG" = "1" ]; then HL_GMS_MODE="microg"; else HL_GMS_MODE="none"; fi
fi

say() { echo "[prepare] $*"; }
die() { echo "[prepare] ERROR: $*" >&2; exit 1; }

# Allocate a free loop device and wait for ueventd to create /dev/block/loopN
alloc_free_loop() {
  local _l="" _w=0
  _l=$("$BB" losetup -f) || return 1
  while [ ! -b "$_l" ] && [ "$_w" -lt 40 ]; do
    "$BB" usleep 50000 2>/dev/null || sleep 1
    _w=$((_w + 1))
  done
  [ -b "$_l" ] || return 1
  printf '%s\n' "$_l"
}

# Ensure every mount target resolves strictly inside $ROOTFS (never follows absolute symlinks onto host!)
assert_inside_rootfs() {
  local p="$1" rp="" rr=""
  rr=$(readlink -f "$ROOTFS" 2>/dev/null || echo "$ROOTFS")
  rp=$(readlink -f "$p" 2>/dev/null || echo "$p")
  case "$rp" in
    "$rr"|"$rr"/*) return 0 ;;
    *) die "SAFETY ABORT: mount target '$p' resolved outside rootfs -> '$rp'" ;;
  esac
}

# Remount a bind mount read-only reliably (2-arg bind,remount,ro avoids Toybox superblock lookup and BusyBox 512B buffer limit)
remount_ro_bind() {
  local target="$1"
  is_ro_mnt() {
    awk -v p="$1" '$5==p && $6 ~ /(^|,)ro(,|$)/ {f=1} END{exit !f}' /proc/self/mountinfo 2>/dev/null
  }
  is_ro_mnt "$target" && return 0
  /system/bin/mount -o bind,remount,ro "$target" "$target" 2>/dev/null || true
  is_ro_mnt "$target" && return 0
  /system/bin/mount -o bind,remount,ro,nosuid,nodev,noatime "$target" "$target" 2>/dev/null || true
  is_ro_mnt "$target" && return 0
  /system/bin/mount -o remount,ro,bind "$target" 2>/dev/null || true
  is_ro_mnt "$target" && return 0
  "$BB" mount -o remount,ro,bind "$target" 2>/dev/null || true
  is_ro_mnt "$target" && return 0
  /system/bin/mount -o remount,ro,nosuid,nodev,noatime,bind "$target" 2>/dev/null || true
  is_ro_mnt "$target" && return 0
  "$BB" mount -o remount,ro,nosuid,nodev,noatime,bind "$target" 2>/dev/null || true
  is_ro_mnt "$target" && return 0
  say "WARN: still rw: $target"
  return 1
}

# Bind-mount helper: immediately isolates (rprivate) and optionally remounts read-only.
safe_bind() {
  local mode="$1" src="$2" dst="$3" ro="${4:-0}"
  assert_inside_rootfs "$dst"
  if ! grep -q " $dst " /proc/mounts 2>/dev/null; then
    "$BB" mount "$mode" "$src" "$dst" || die "mount $mode $src -> $dst failed"
  fi
  "$BB" mount --make-rprivate "$dst" || die "mount --make-rprivate $dst failed"
  if [ "$ro" = "1" ]; then
    remount_ro_bind "$dst" || true
  fi
}

# 1. Fail-closed SHA-256 verification of all patched artifacts
[ -f "$OUT/manifest.sha256" ] || die "missing $OUT/manifest.sha256"
say "Verifying SHA-256 manifest..."
(cd "$OUT" && sha256sum -c manifest.sha256) || die "SHA-256 verification FAILED; refusing to stage!"

[ -f "$STAGE/system.raw" ] || die "missing $STAGE/system.raw"
[ -f "$OUT/host_installd_honor.txt" ] || die "missing $OUT/host_installd_honor.txt"

# Record host mount snapshot on protected partitions before staging
host_mounts_sig() {
  awk '$5 ~ /^\/(system|system_ext|product|product_h|vendor|odm)(\/|$)/ {print $5}' /proc/self/mountinfo | sort
}
HOST_MOUNTS_BEFORE=$(host_mounts_sig)

# Disable softlockup/hung-task panic during staging (reset on hard reboot)
echo 0 > /proc/sys/kernel/softlockup_panic 2>/dev/null || true
echo 0 > /proc/sys/kernel/hung_task_panic 2>/dev/null || true

# 2. Loop mount & idempotently bake system.raw patches (before host binds!)
GDATA="${HL_DATA_DIR:-$STAGE/data}"
mkdir -p "$ROOTFS" "$GDATA"

HOST_NS_SIGNER=$(grep -o '<signer signature="[0-9a-fA-F]*"><seinfo value="network_stack"/></signer>' /system/etc/selinux/plat_mac_permissions.xml 2>/dev/null | head -n 1)
_h_fp=$(getprop ro.build.fingerprint 2>/dev/null || echo "")
_h_desc=$(getprop ro.build.description 2>/dev/null || echo "")
_h_disp=$(getprop ro.build.display.id 2>/dev/null || echo "")
_h_sp=$(getprop ro.build.version.security_patch 2>/dev/null || echo "")
_h_user=$(getprop ro.build.user 2>/dev/null || echo ""); [ -n "$_h_user" ] || _h_user="root"
_h_host=$(getprop ro.build.host 2>/dev/null || echo ""); [ -n "$_h_host" ] || _h_host="honor"
_h_brand=$(getprop ro.product.brand 2>/dev/null || echo ""); [ -n "$_h_brand" ] || _h_brand="HONOR"
_h_model=$(getprop ro.product.model 2>/dev/null || echo ""); [ -n "$_h_model" ] || _h_model="DNY-NX9"
_h_dev=$(getprop ro.product.device 2>/dev/null || echo ""); [ -n "$_h_dev" ] || _h_dev="HNDNYX"

_sys_hashes=$(
  for _hf in "$OUT/services_patched.jar" "$OUT/libstagefright_patched.so" \
             "$OUT/libsensorservice_patched.so" "$OUT/service.incremental_patched.so" \
             "$OUT/gps_debug.conf" "$OUT/vold_patched" "$OUT/installd_patched" \
             "$OUT/cameraserver_patched" "$OUT/display_id_4630946177425694594.xml"; do
    [ -f "$_hf" ] && sha256sum "$_hf" 2>/dev/null
  done
  if [ "${HL_GUEST_CAMERA:-1}" = "0" ]; then
    [ -f "$OUT/framework_patched.jar" ] && sha256sum "$OUT/framework_patched.jar" 2>/dev/null
    [ -f "$OUT/libcamera_client_patched.so" ] && sha256sum "$OUT/libcamera_client_patched.so" 2>/dev/null
  fi
)
SYS_PATCH_SIG=$(printf 'v2|cam=%s|fp=%s|desc=%s|disp=%s|sp=%s|u=%s|h=%s|b=%s|m=%s|d=%s|ns=%s\n%s\n' \
  "${HL_GUEST_CAMERA:-1}" "$_h_fp" "$_h_desc" "$_h_disp" "$_h_sp" "$_h_user" "$_h_host" \
  "$_h_brand" "$_h_model" "$_h_dev" "$HOST_NS_SIGNER" "$_sys_hashes" | sha256sum | awk '{print $1}')
CUR_SYS_SIG=$(cat "$STAGE/system_patch.sig" 2>/dev/null || echo "")

if grep -q " $ROOTFS " /proc/mounts 2>/dev/null; then
  if [ ! -f "$ROOTFS/system/bin/sh" ] || [ "$CUR_SYS_SIG" != "$SYS_PATCH_SIG" ]; then
    "$BB" mount --make-rprivate "$ROOTFS" 2>/dev/null || true
    "$BB" umount -l "$ROOTFS" 2>/dev/null || true
  fi
fi

if ! grep -q " $ROOTFS " /proc/mounts 2>/dev/null; then
  for l in $("$BB" losetup -a 2>/dev/null | grep "honorlineage/system.raw" | cut -d: -f1); do
    "$BB" losetup -d "$l" 2>/dev/null || true
  done
  if [ "$CUR_SYS_SIG" != "$SYS_PATCH_SIG" ]; then
    say "Baking patched /system files & mountpoints into system.raw (sig=$SYS_PATCH_SIG)..."
    LOOP=$(alloc_free_loop) || die "no free loop device for rw system.raw"
    "$BB" losetup "$LOOP" "$STAGE/system.raw" || die "losetup rw system.raw failed"
    "$BB" mount -t ext4 -o rw "$LOOP" "$ROOTFS" || { "$BB" losetup -d "$LOOP" 2>/dev/null || true; die "ext4 rw mount failed on $LOOP"; }

    for hp in product_h cust version preas; do
      mkdir -p "$ROOTFS/$hp"
      chmod 755 "$ROOTFS/$hp"
      chcon u:object_r:system_file:s0 "$ROOTFS/$hp" 2>/dev/null || true
    done
    if [ -d "$ROOTFS/system/product" ]; then
      mkdir -p "$ROOTFS/system/product/apex"
      chmod 755 "$ROOTFS/system/product/apex"
      chcon u:object_r:system_file:s0 "$ROOTFS/system/product/apex" 2>/dev/null || true
    fi

    # Back up pristine GSI originals once (NEVER overwrite existing backups)
    SYS_ORIG="$STAGE/sys_orig"
    for rel in \
      system/etc/selinux/plat_mac_permissions.xml \
      system/build.prop \
      system/product/etc/build.prop \
      system/framework/services.jar \
      system/framework/framework.jar \
      system/framework/oat/arm64/services.art \
      system/framework/oat/arm64/services.odex \
      system/framework/oat/arm64/services.vdex \
      system/lib64/libstagefright.so \
      system/lib64/libsensorservice.so \
      system/lib64/service.incremental.so \
      system/lib64/libcamera_client.so \
      system/etc/gps_debug.conf \
      system/bin/vold \
      system/bin/installd \
      system/bin/cameraserver; do
      if [ -e "$ROOTFS/$rel" ] && [ ! -e "$SYS_ORIG/$rel" ]; then
        mkdir -p "$(dirname "$SYS_ORIG/$rel")"
        /system/bin/cp -a --preserve=all "$ROOTFS/$rel" "$SYS_ORIG/$rel.tmp" || die "backup failed: $rel"
        mv -f "$SYS_ORIG/$rel.tmp" "$SYS_ORIG/$rel" || die "backup mv failed: $rel"
      fi
    done

    # Free ~30MB first by truncating precompiled services.{art,odex,vdex} to 0-byte 0444
    for oatf in services.art services.odex services.vdex; do
      if [ -f "$ROOTFS/system/framework/oat/arm64/$oatf" ]; then
        : > "$ROOTFS/system/framework/oat/arm64/$oatf" || die "truncate $oatf failed"
        chown 0:0 "$ROOTFS/system/framework/oat/arm64/$oatf" 2>/dev/null || true
        chmod 0444 "$ROOTFS/system/framework/oat/arm64/$oatf"
        chcon u:object_r:system_file:s0 "$ROOTFS/system/framework/oat/arm64/$oatf" 2>/dev/null || true
      fi
    done

    bake_sys_file() {
      local src="$1" dst="$2" mode="$3" ctx="$4"
      [ -f "$src" ] || die "missing patched artifact for bake: $src"
      [ -e "$dst" ] || die "missing target in GSI for bake: $dst"
      assert_inside_rootfs "$dst"
      rm -f "$dst"
      cp -f "$src" "$dst" || die "copy failed: $src -> $dst"
      chown 0:0 "$dst" 2>/dev/null || true
      chmod "$mode" "$dst" || die "chmod failed: $dst"
      chcon "$ctx" "$dst" 2>/dev/null || true
    }

    # Merged plat_mac_permissions.xml
    if [ -n "$HOST_NS_SIGNER" ] && [ -f "$SYS_ORIG/system/etc/selinux/plat_mac_permissions.xml" ]; then
      if ! grep -Fq "$HOST_NS_SIGNER" "$SYS_ORIG/system/etc/selinux/plat_mac_permissions.xml" 2>/dev/null; then
        MERGED_MAC="$STAGE/plat_mac_permissions_merged.xml"
        "$BB" sed 's|</policy>||' "$SYS_ORIG/system/etc/selinux/plat_mac_permissions.xml" > "$MERGED_MAC"
        printf '%s</policy>\n' "$HOST_NS_SIGNER" >> "$MERGED_MAC"
        if grep -Fq "$HOST_NS_SIGNER" "$MERGED_MAC" && grep -Fq '</policy>' "$MERGED_MAC"; then
          bake_sys_file "$MERGED_MAC" "$ROOTFS/system/etc/selinux/plat_mac_permissions.xml" 0644 u:object_r:system_file:s0
        else
          die "Failed to generate merged plat_mac_permissions.xml"
        fi
      fi
    fi

    # Sanitized /system/build.prop
    if [ -f "$SYS_ORIG/system/build.prop" ]; then
      "$BB" awk -v fp="$_h_fp" -v desc="$_h_desc" -v disp="$_h_disp" -v sp="$_h_sp" \
                -v usr="$_h_user" -v hst="$_h_host" -v brd="$_h_brand" -v mdl="$_h_model" -v dev="$_h_dev" '
        /^#.*(phh|treble|GSI|lineage)/ { next }
        /^ro\.lineage\./ { next }
        /^persist\.sys\.phh\./ { next }
        /^ro\.build\.type=/ { print "ro.build.type=user"; next }
        /^ro\.build\.tags=/ { print "ro.build.tags=release-keys"; next }
        /^ro\.system\.build\.type=/ { print "ro.system.build.type=user"; next }
        /^ro\.system\.build\.tags=/ { print "ro.system.build.tags=release-keys"; next }
        /^ro\.build\.flavor=/ { print "ro.build.flavor=magic-user"; next }
        /^ro\.product\.system\.name=/ { print "ro.product.system.name=" mdl; next }
        /^ro\.product\.system\.brand=/ { print "ro.product.system.brand=" brd; next }
        /^ro\.product\.system\.manufacturer=/ { print "ro.product.system.manufacturer=" brd; next }
        /^ro\.product\.system\.device=/ { print "ro.product.system.device=" dev; next }
        /^ro\.product\.system\.model=/ { print "ro.product.system.model=" mdl; next }
        sp != "" && /^ro\.build\.version\.security_patch=/ { print "ro.build.version.security_patch=" sp; next }
        /^ro\.build\.user=/ { print "ro.build.user=" usr; next }
        /^ro\.build\.host=/ { print "ro.build.host=" hst; next }
        fp != "" && /^ro\.build\.fingerprint=/ { print "ro.build.fingerprint=" fp; next }
        fp != "" && /^ro\.system\.build\.fingerprint=/ { print "ro.system.build.fingerprint=" fp; next }
        desc != "" && /^ro\.build\.description=/ { print "ro.build.description=" desc; next }
        disp != "" && /^ro\.build\.display\.id=/ { print "ro.build.display.id=" disp; next }
        { print }
      ' "$SYS_ORIG/system/build.prop" > "$STAGE/build_prop_clean"
      if [ -s "$STAGE/build_prop_clean" ] && grep -q '^ro\.build\.version\.sdk_full=' "$STAGE/build_prop_clean"; then
        bake_sys_file "$STAGE/build_prop_clean" "$ROOTFS/system/build.prop" 0644 u:object_r:system_file:s0
      else
        die "Failed to generate sanitized build_prop_clean"
      fi
    fi

    # Sanitized /system/product/etc/build.prop (mode 0600)
    if [ -f "$SYS_ORIG/system/product/etc/build.prop" ]; then
      "$BB" awk -v fp="$_h_fp" -v desc="$_h_desc" -v disp="$_h_disp" -v sp="$_h_sp" \
                -v usr="$_h_user" -v hst="$_h_host" -v brd="$_h_brand" -v mdl="$_h_model" -v dev="$_h_dev" '
        /^ro\.lineage/ { next }
        /^ro\.product\.product\.brand=/ { print "ro.product.product.brand=" brd; next }
        /^ro\.product\.product\.device=/ { print "ro.product.product.device=" dev; next }
        /^ro\.product\.product\.manufacturer=/ { print "ro.product.product.manufacturer=" brd; next }
        /^ro\.product\.product\.model=/ { print "ro.product.product.model=" mdl; next }
        /^ro\.product\.product\.name=/ { print "ro.product.product.name=" mdl; next }
        /^ro\.product\.build\.type=/ { print "ro.product.build.type=user"; next }
        /^ro\.product\.build\.tags=/ { print "ro.product.build.tags=release-keys"; next }
        fp != "" && /^ro\.product\.build\.fingerprint=/ { print "ro.product.build.fingerprint=" fp; next }
        /^ro\.build\.type=/ { print "ro.build.type=user"; next }
        /^ro\.build\.tags=/ { print "ro.build.tags=release-keys"; next }
        /^ro\.build\.flavor=/ { print "ro.build.flavor=magic-user"; next }
        sp != "" && /^ro\.build\.version\.security_patch=/ { print "ro.build.version.security_patch=" sp; next }
        /^ro\.build\.user=/ { print "ro.build.user=" usr; next }
        /^ro\.build\.host=/ { print "ro.build.host=" hst; next }
        fp != "" && /^ro\.build\.fingerprint=/ { print "ro.build.fingerprint=" fp; next }
        desc != "" && /^ro\.build\.description=/ { print "ro.build.description=" desc; next }
        disp != "" && /^ro\.build\.display\.id=/ { print "ro.build.display.id=" disp; next }
        { print }
      ' "$SYS_ORIG/system/product/etc/build.prop" > "$STAGE/product_build_prop_clean"
      if [ -s "$STAGE/product_build_prop_clean" ] && grep -q '^ro\.build\.version\.sdk_full=' "$STAGE/product_build_prop_clean"; then
        bake_sys_file "$STAGE/product_build_prop_clean" "$ROOTFS/system/product/etc/build.prop" 0600 u:object_r:system_file:s0
      fi
    fi

    # Remove duplicate universal GSI GApps/microG/IMS payloads so only curated
    # HL_GMS_MODE + HonorQtiIms are present (also frees ~300MB inside system.raw).
    for _dup in \
      system/product/apex/com.google.android.gmssystem.prodvic.apex \
      system/product/priv-app/Phonesky \
      system/product/priv-app/GooglePartnerSetup \
      system/system_ext/priv-app/GoogleServicesFramework \
      system/product/etc/gsi_payloads/ims \
      system/product/etc/gsi_payloads/microg \
      system/product/etc/permissions/privapp-permissions-google-product.xml \
      system/product/etc/permissions/privapp-permissions-mtg.xml \
      system/system_ext/etc/permissions/privapp-permissions-google-system_ext.xml \
      system/product/etc/sysconfig/google.xml \
      system/product/etc/sysconfig/sysconfig-mtg.xml \
      system/product/etc/sysconfig/google-hiddenapi-package-allowlist.xml \
      system/product/etc/sysconfig/allowed_apex_com.google.android.gmssystem.xml \
      system/product/etc/default-permissions/default-permissions-google.xml \
      system/product/etc/default-permissions/default-permissions-mtg.xml; do
      if [ -e "$ROOTFS/$_dup" ]; then
        assert_inside_rootfs "$ROOTFS/$_dup"
        rm -rf "$ROOTFS/$_dup"
      fi
    done

    bake_sys_file "$OUT/services_patched.jar" "$ROOTFS/system/framework/services.jar" 0644 u:object_r:system_file:s0
    [ -f "$OUT/libstagefright_patched.so" ] && \
      bake_sys_file "$OUT/libstagefright_patched.so" "$ROOTFS/system/lib64/libstagefright.so" 0644 u:object_r:system_lib_file:s0
    [ -f "$OUT/libsensorservice_patched.so" ] && \
      bake_sys_file "$OUT/libsensorservice_patched.so" "$ROOTFS/system/lib64/libsensorservice.so" 0644 u:object_r:system_lib_file:s0
    [ -f "$OUT/service.incremental_patched.so" ] && \
      bake_sys_file "$OUT/service.incremental_patched.so" "$ROOTFS/system/lib64/service.incremental.so" 0644 u:object_r:system_lib_file:s0
    [ -f "$OUT/gps_debug.conf" ] && [ -e "$ROOTFS/system/etc/gps_debug.conf" ] && \
      bake_sys_file "$OUT/gps_debug.conf" "$ROOTFS/system/etc/gps_debug.conf" 0644 u:object_r:system_file:s0
    if [ -f "$OUT/display_id_4630946177425694594.xml" ] && [ -d "$ROOTFS/system/product/etc" ]; then
      _dc_dir="$ROOTFS/system/product/etc/displayconfig"
      _dc_dst="$_dc_dir/display_id_4630946177425694594.xml"
      assert_inside_rootfs "$_dc_dir"
      mkdir -p "$_dc_dir"
      chmod 0755 "$_dc_dir"
      chcon u:object_r:system_file:s0 "$_dc_dir" 2>/dev/null || true
      assert_inside_rootfs "$_dc_dst"
      cp -f "$OUT/display_id_4630946177425694594.xml" "$_dc_dst" || die "copy displayconfig xml failed"
      chown 0:0 "$_dc_dst" 2>/dev/null || true
      chmod 0644 "$_dc_dst" || die "chmod displayconfig xml failed"
      chcon u:object_r:system_file:s0 "$_dc_dst" 2>/dev/null || true
    fi
    [ -f "$OUT/vold_patched" ] && \
      bake_sys_file "$OUT/vold_patched" "$ROOTFS/system/bin/vold" 0755 u:object_r:vold_exec:s0
    [ -f "$OUT/installd_patched" ] && \
      bake_sys_file "$OUT/installd_patched" "$ROOTFS/system/bin/installd" 0755 u:object_r:installd_exec:s0

    if [ "${HL_GUEST_CAMERA:-1}" = "1" ]; then
      [ -f "$OUT/cameraserver_patched" ] && \
        bake_sys_file "$OUT/cameraserver_patched" "$ROOTFS/system/bin/cameraserver" 0755 u:object_r:cameraserver_exec:s0
      [ -f "$SYS_ORIG/system/framework/framework.jar" ] && \
        bake_sys_file "$SYS_ORIG/system/framework/framework.jar" "$ROOTFS/system/framework/framework.jar" 0644 u:object_r:system_file:s0
      [ -f "$SYS_ORIG/system/lib64/libcamera_client.so" ] && \
        bake_sys_file "$SYS_ORIG/system/lib64/libcamera_client.so" "$ROOTFS/system/lib64/libcamera_client.so" 0644 u:object_r:system_lib_file:s0
    else
      [ -f "$SYS_ORIG/system/bin/cameraserver" ] && \
        bake_sys_file "$SYS_ORIG/system/bin/cameraserver" "$ROOTFS/system/bin/cameraserver" 0755 u:object_r:cameraserver_exec:s0
      [ -f "$OUT/framework_patched.jar" ] && \
        bake_sys_file "$OUT/framework_patched.jar" "$ROOTFS/system/framework/framework.jar" 0644 u:object_r:system_file:s0
      [ -f "$OUT/libcamera_client_patched.so" ] && \
        bake_sys_file "$OUT/libcamera_client_patched.so" "$ROOTFS/system/lib64/libcamera_client.so" 0644 u:object_r:system_lib_file:s0
    fi

    sync
    "$BB" umount "$ROOTFS" || "$BB" umount -l "$ROOTFS" || die "unmount rw system.raw failed"
    "$BB" losetup -d "$LOOP" 2>/dev/null || true
    printf '%s\n' "$SYS_PATCH_SIG" > "$STAGE/system_patch.sig"
    say "Baked patched /system files & mountpoints into system.raw"
  fi

  LOOP=$(alloc_free_loop) || die "no free loop device"
  "$BB" losetup -r "$LOOP" "$STAGE/system.raw" || die "losetup failed"
  "$BB" mount -t ext4 -o ro "$LOOP" "$ROOTFS" || die "ext4 mount failed on $LOOP"
  say "Mounted system.raw on $ROOTFS via $LOOP (ro)"
fi

"$BB" mount --make-rprivate "$ROOTFS" || die "mount --make-rprivate $ROOTFS failed"

# 3. Core host binds into guest rootfs (EVERY bind immediately rprivate; RO partitions remounted ro!)
grep -q " $ROOTFS/proc " /proc/mounts || "$BB" mount -t proc proc "$ROOTFS/proc"
safe_bind --rbind /sys          "$ROOTFS/sys"          0
safe_bind --rbind /dev          "$ROOTFS/dev"          0
safe_bind --rbind /linkerconfig "$ROOTFS/linkerconfig" 1
safe_bind --bind  /vendor       "$ROOTFS/vendor"       1
safe_bind --bind  /odm          "$ROOTFS/odm"          1
[ -d /vendor_dlkm ] && safe_bind --bind /vendor_dlkm "$ROOTFS/vendor_dlkm" 1
for hp in product_h cust version preas; do
  [ -d "/$hp" ] && [ -d "$ROOTFS/$hp" ] && safe_bind --bind "/$hp" "$ROOTFS/$hp" 1
done
safe_bind --rbind /mnt          "$ROOTFS/mnt"          0

# 3b. Guest /apex: pack LineageOS GSI APEX payloads + host stub dirs into single RO ext4 apex.raw
if grep -q " $ROOTFS/system/apex " /proc/mounts 2>/dev/null; then
  "$BB" mount --make-rprivate "$ROOTFS/system/apex" 2>/dev/null || true
  "$BB" umount -l "$ROOTFS/system/apex" 2>/dev/null || true
fi

assert_inside_rootfs "$ROOTFS/apex"

if [ -f /apex/apex-info-list.xml ]; then
  awk '/<apex-info / && /com\.hihonor\.|com\.android\.(q|ux)performance/ {if ($0 ~ /\/>|<\/apex-info>/) next; skip=1; next} skip && /<\/apex-info>/ {skip=0; next} !skip {print}' \
    /apex/apex-info-list.xml > "$STAGE/apex-info-list.filtered.xml" || die "filter apex-info-list.xml failed"
fi

fix_apex_selinux() {
  local full="$1" dir="$2"
  find "$dir" -type l -exec chcon -h u:object_r:system_file:s0 {} + 2>/dev/null || true
  find "$dir" \( -name lib -o -name lib64 \) -type d -exec chcon -hR u:object_r:system_lib_file:s0 {} + 2>/dev/null || true
  case "$full" in
    com.android.runtime)
      chcon u:object_r:crash_dump_exec:s0 "$dir/bin/crash_dump32" "$dir/bin/crash_dump64" 2>/dev/null || true
      chcon u:object_r:system_linker_exec:s0 "$dir/bin/linker" "$dir/bin/linker64" 2>/dev/null || true
      chcon u:object_r:linkerconfig_exec:s0 "$dir/bin/linkerconfig" 2>/dev/null || true
      ;;
    com.android.art)
      chcon u:object_r:art_boot_exec:s0 "$dir/bin/art_boot" 2>/dev/null || true
      chcon u:object_r:art_exec_exec:s0 "$dir/bin/art_exec" 2>/dev/null || true
      chcon u:object_r:artd_exec:s0 "$dir/bin/artd" 2>/dev/null || true
      chcon u:object_r:dex2oat_exec:s0 "$dir/bin/dex2oat" "$dir/bin/dex2oat64" 2>/dev/null || true
      chcon u:object_r:dexopt_chroot_setup_exec:s0 "$dir/bin/dexopt_chroot_setup" 2>/dev/null || true
      chcon u:object_r:dexoptanalyzer_exec:s0 "$dir/bin/dexoptanalyzer" 2>/dev/null || true
      chcon u:object_r:odrefresh_exec:s0 "$dir/bin/odrefresh" 2>/dev/null || true
      chcon u:object_r:profman_exec:s0 "$dir/bin/profman" 2>/dev/null || true
      ;;
  esac
  touch "$dir/.hl_se_v2"
}

APEX_UNPACK="$STAGE/apex_unpacked"
APEX_MNT="$STAGE/apex_mnt"
mkdir -p "$APEX_UNPACK" "$APEX_MNT"
GSI_APEX_LIST="art i18n runtime sdkext conscrypt tzdata nfcservices crashrecovery extservices permission wifi appsearch mediaprovider adservices rkpd healthfitness ondevicepersonalization configinfrastructure bt telephonycore media media.swcodec resolv ipsec os.statsd scheduling profiling uprobestats npumanager webapp"
APEX_EXTRACTED=0
for name in $GSI_APEX_LIST; do
  full="com.android.$name"
  unpacked="$APEX_UNPACK/$full"
  if [ ! -f "$unpacked/.hl_ready" ]; then
    img="$APEX_UNPACK/${name}.img"
    rm -f "$img"
    if [ -f "$ROOTFS/system/apex/${full}.capex" ]; then
      tmp_orig="$APEX_UNPACK/${name}.orig.apex"
      "$BB" unzip -p "$ROOTFS/system/apex/${full}.capex" original_apex > "$tmp_orig" || die "capex unzip original_apex failed: $full"
      "$BB" unzip -p "$tmp_orig" apex_payload.img > "$img" || die "capex unzip apex_payload.img failed: $full"
      rm -f "$tmp_orig"
    elif [ -f "$ROOTFS/system/apex/${full}.apex" ]; then
      "$BB" unzip -p "$ROOTFS/system/apex/${full}.apex" apex_payload.img > "$img" || die "apex unzip apex_payload.img failed: $full"
    else
      say "WARN: GSI APEX not found for $full, will fall back to host /apex"
      continue
    fi
    [ -s "$img" ] || die "empty apex_payload.img for $full"
    ALOOP=$(alloc_free_loop) || die "no free loop device for APEX $full"
    "$BB" losetup -r "$ALOOP" "$img" || die "losetup -r failed for $full ($ALOOP)"
    if ! "$BB" mount -t ext4 -o ro "$ALOOP" "$APEX_MNT" 2>/dev/null && \
       ! "$BB" mount -t erofs -o ro "$ALOOP" "$APEX_MNT" 2>/dev/null && \
       ! "$BB" mount -o ro "$ALOOP" "$APEX_MNT" 2>/dev/null; then
      "$BB" losetup -d "$ALOOP" 2>/dev/null || true
      rm -f "$img"
      die "mount failed for APEX $full on $ALOOP"
    fi
    "$BB" mount --make-rprivate "$APEX_MNT" 2>/dev/null || true
    rm -rf "$unpacked.tmp" "$unpacked"
    mkdir -p "$unpacked.tmp"
    if ! "$BB" cp -a "$APEX_MNT/." "$unpacked.tmp/"; then
      "$BB" umount "$APEX_MNT" 2>/dev/null || "$BB" umount -l "$APEX_MNT" 2>/dev/null || true
      "$BB" losetup -d "$ALOOP" 2>/dev/null || true
      rm -rf "$unpacked.tmp" "$img"
      die "cp -a failed for APEX $full"
    fi
    "$BB" umount "$APEX_MNT" 2>/dev/null || "$BB" umount -l "$APEX_MNT" 2>/dev/null || true
    "$BB" losetup -d "$ALOOP" 2>/dev/null || true
    rm -f "$img"
    chmod -R a+rX "$unpacked.tmp" 2>/dev/null || true
    chcon -hR u:object_r:system_file:s0 "$unpacked.tmp" 2>/dev/null || true
    touch "$unpacked.tmp/.hl_ready"
    mv "$unpacked.tmp" "$unpacked" || die "mv failed for APEX $full"
    fix_apex_selinux "$full" "$unpacked"
  elif [ ! -f "$unpacked/.hl_se_v2" ]; then
    fix_apex_selinux "$full" "$unpacked"
  fi
  APEX_EXTRACTED=$((APEX_EXTRACTED + 1))
done

rm -f "$GDATA/apex/active/com.android.nfcservices.apex" "$GDATA/apex/active/com.android.telephonycore.apex" 2>/dev/null || true
if [ ! -s "$STAGE/nfcservices.apex" ]; then
  if [ -f "$ROOTFS/system/apex/com.android.nfcservices.capex" ]; then
    "$BB" unzip -p "$ROOTFS/system/apex/com.android.nfcservices.capex" original_apex > "$STAGE/nfcservices.apex" 2>/dev/null || rm -f "$STAGE/nfcservices.apex"
  elif [ -f "$ROOTFS/system/apex/com.android.nfcservices.apex" ]; then
    cp -f "$ROOTFS/system/apex/com.android.nfcservices.apex" "$STAGE/nfcservices.apex" 2>/dev/null || rm -f "$STAGE/nfcservices.apex"
  fi
fi

is_gsi_apex() {
  local _b="$1" _n
  case "$_b" in
    com.android.*)
      _n="${_b#com.android.}"
      case " $GSI_APEX_LIST " in
        *" $_n "*) return 0 ;;
      esac
      ;;
  esac
  return 1
}

HOST_APEX_STUBS=$(
  for a in /apex/*; do
    [ -d "$a" ] || continue
    base=$(basename "$a")
    case "$base" in
      *hihonor*|*@*|*qperformance*|*uxperformance*) continue ;;
    esac
    is_gsi_apex "$base" && continue
    printf '%s\n' "$base"
  done | sort | tr '\n' ','
)
APEX_INFO_HASH=$(sha256sum "$STAGE/apex-info-list.filtered.xml" 2>/dev/null | awk '{print $1}')
APEX_SIG="v3|list=${GSI_APEX_LIST}|stubs=${HOST_APEX_STUBS}|info=${APEX_INFO_HASH}"
CUR_APEX_SIG=$(cat "$STAGE/apex.sig" 2>/dev/null || echo "")

if ! awk -v p="$ROOTFS/apex" '$5==p {for(i=7;i<=NF;i++) if($i=="-") {if($(i+1)=="ext4") f=1; break}} END{exit !f}' /proc/self/mountinfo 2>/dev/null || \
   [ ! -s "$STAGE/apex.raw" ] || [ "$CUR_APEX_SIG" != "$APEX_SIG" ]; then
  if awk -v p="$ROOTFS/apex" '$5==p {f=1} END{exit !f}' /proc/self/mountinfo 2>/dev/null; then
    "$BB" mount --make-rprivate "$ROOTFS/apex" 2>/dev/null || true
    "$BB" umount -l "$ROOTFS/apex" 2>/dev/null || true
  fi
fi

if [ ! -s "$STAGE/apex.raw" ] || [ "$CUR_APEX_SIG" != "$APEX_SIG" ]; then
  for l in $("$BB" losetup -a 2>/dev/null | grep -E "honorlineage/apex\.raw(\.tmp)?$" | cut -d: -f1); do
    "$BB" losetup -d "$l" 2>/dev/null || true
  done
  APEX_BUILD_MNT="$STAGE/apex_build_mnt"
  if awk -v p="$APEX_BUILD_MNT" '$5==p {f=1} END{exit !f}' /proc/self/mountinfo 2>/dev/null; then
    "$BB" mount --make-rprivate "$APEX_BUILD_MNT" 2>/dev/null || true
    "$BB" umount -l "$APEX_BUILD_MNT" 2>/dev/null || true
  fi
  rm -rf "$APEX_BUILD_MNT" "$STAGE/apex.raw.tmp"
  mkdir -p "$APEX_BUILD_MNT"

  ORIG_APEX_MB=$(du -sm "$APEX_UNPACK" 2>/dev/null | awk '{print $1}')
  [ -n "$ORIG_APEX_MB" ] || ORIG_APEX_MB=400
  APEX_IMG_MB=$((ORIG_APEX_MB + 128))
  [ "$APEX_IMG_MB" -lt 520 ] && APEX_IMG_MB=520

  say "Building ext4 image $STAGE/apex.raw (${APEX_IMG_MB}MB; payloads=${ORIG_APEX_MB}MB)..."
  dd if=/dev/zero of="$STAGE/apex.raw.tmp" bs=1M count=0 seek="$APEX_IMG_MB" 2>/dev/null || die "dd apex.raw.tmp failed"
  /system/bin/mke2fs -t ext4 -m 0 -F "$STAGE/apex.raw.tmp" >/dev/null || die "mke2fs apex.raw failed"

  APEX_RW_LOOP=$(alloc_free_loop) || die "no free loop device for apex.raw build"
  "$BB" losetup "$APEX_RW_LOOP" "$STAGE/apex.raw.tmp" || die "losetup rw apex.raw.tmp failed"
  "$BB" mount -t ext4 -o rw "$APEX_RW_LOOP" "$APEX_BUILD_MNT" || {
    "$BB" losetup -d "$APEX_RW_LOOP" 2>/dev/null || true
    die "mount rw apex.raw.tmp failed"
  }
  "$BB" mount --make-rprivate "$APEX_BUILD_MNT" 2>/dev/null || true

  for name in $GSI_APEX_LIST; do
    full="com.android.$name"
    if [ -d "$APEX_UNPACK/$full" ]; then
      /system/bin/cp -a --preserve=all "$APEX_UNPACK/$full" "$APEX_BUILD_MNT/" || {
        "$BB" umount -l "$APEX_BUILD_MNT" 2>/dev/null || true
        "$BB" losetup -d "$APEX_RW_LOOP" 2>/dev/null || true
        die "cp -a --preserve=all failed for APEX $full"
      }
      rm -f "$APEX_BUILD_MNT/$full/.hl_ready" "$APEX_BUILD_MNT/$full/.hl_se_v1" "$APEX_BUILD_MNT/$full/.hl_se_v2"
    fi
  done

  if [ -f "$STAGE/apex-info-list.filtered.xml" ]; then
    cp -f "$STAGE/apex-info-list.filtered.xml" "$APEX_BUILD_MNT/apex-info-list.xml" || die "copy apex-info-list.xml failed"
    chown 0:0 "$APEX_BUILD_MNT/apex-info-list.xml" 2>/dev/null || true
    chmod 644 "$APEX_BUILD_MNT/apex-info-list.xml"
    chcon u:object_r:apex_info_file:s0 "$APEX_BUILD_MNT/apex-info-list.xml" 2>/dev/null || true
  fi

  for a in /apex/*; do
    [ -d "$a" ] || continue
    base=$(basename "$a")
    case "$base" in
      *hihonor*|*@*|*qperformance*|*uxperformance*) continue ;;
    esac
    is_gsi_apex "$base" && continue
    mkdir -p "$APEX_BUILD_MNT/$base"
    chown 0:0 "$APEX_BUILD_MNT/$base" 2>/dev/null || true
    chmod 755 "$APEX_BUILD_MNT/$base"
    if [ "$base" = "sharedlibs" ]; then
      chcon u:object_r:apex_mnt_dir:s0 "$APEX_BUILD_MNT/$base" 2>/dev/null || true
    else
      chcon u:object_r:system_file:s0 "$APEX_BUILD_MNT/$base" 2>/dev/null || true
    fi
  done

  chown 0:0 "$APEX_BUILD_MNT" 2>/dev/null || true
  chmod 0755 "$APEX_BUILD_MNT"
  chcon u:object_r:apex_mnt_dir:s0 "$APEX_BUILD_MNT" 2>/dev/null || true
  find "$APEX_BUILD_MNT" -type l -exec chcon -h u:object_r:system_file:s0 {} + 2>/dev/null || true
  find "$APEX_BUILD_MNT" \( -path "*/lib/*" -o -path "*/lib64/*" \) -type l -exec chcon -h u:object_r:system_lib_file:s0 {} + 2>/dev/null || true
  [ -d "$APEX_BUILD_MNT/lost+found" ] && chcon u:object_r:system_file:s0 "$APEX_BUILD_MNT/lost+found" 2>/dev/null || true

  sync
  "$BB" umount "$APEX_BUILD_MNT" || "$BB" umount -l "$APEX_BUILD_MNT" || die "unmount apex_build_mnt failed"
  "$BB" losetup -d "$APEX_RW_LOOP" 2>/dev/null || true
  rmdir "$APEX_BUILD_MNT" 2>/dev/null || rm -rf "$APEX_BUILD_MNT"
  mv -f "$STAGE/apex.raw.tmp" "$STAGE/apex.raw" || die "mv apex.raw failed"
  printf '%s\n' "$APEX_SIG" > "$STAGE/apex.sig"
  say "Built $STAGE/apex.raw cleanly ($APEX_EXTRACTED GSI APEX payloads)"
fi

if ! awk -v p="$ROOTFS/apex" '$5==p {for(i=7;i<=NF;i++) if($i=="-") {if($(i+1)=="ext4") f=1; break}} END{exit !f}' /proc/self/mountinfo 2>/dev/null; then
  for l in $("$BB" losetup -a 2>/dev/null | grep "honorlineage/apex.raw" | cut -d: -f1); do
    "$BB" losetup -d "$l" 2>/dev/null || true
  done
  APEX_LOOP=$(alloc_free_loop) || die "no free loop device for apex.raw"
  "$BB" losetup -r "$APEX_LOOP" "$STAGE/apex.raw" || die "losetup -r apex.raw failed"
  "$BB" mount -t ext4 -o ro "$APEX_LOOP" "$ROOTFS/apex" || {
    "$BB" losetup -d "$APEX_LOOP" 2>/dev/null || true
    die "mount ext4 ro apex.raw failed"
  }
  "$BB" mount --make-rprivate "$ROOTFS/apex" || die "mount --make-rprivate $ROOTFS/apex failed"
  say "Mounted guest apex.raw (ext4 ro) on $ROOTFS/apex via $APEX_LOOP"
fi

# Bind remaining host /apex/* entries (e.g. vndk.v33, vndk.v34, adbd, sharedlibs) into pre-created RO stubs
for a in /apex/*; do
  [ -d "$a" ] || continue
  base=$(basename "$a")
  case "$base" in
    *hihonor*|*@*|*qperformance*|*uxperformance*) continue ;;
  esac
  is_gsi_apex "$base" && continue
  dst="$ROOTFS/apex/$base"
  if [ -d "$dst" ] && ! grep -q " $dst " /proc/mounts 2>/dev/null; then
    safe_bind --bind "$a" "$dst" 1
  fi
done

# Host APEX package dirs — ALWAYS bound AFTER GSI payload extraction, using real directories under $ROOTFS/system/...
[ -d /system/apex ] && [ -d "$ROOTFS/system/apex" ] && \
  safe_bind --bind /system/apex "$ROOTFS/system/apex" 1
[ -d /system_ext/apex ] && [ -d "$ROOTFS/system/system_ext/apex" ] && \
  safe_bind --bind /system_ext/apex "$ROOTFS/system/system_ext/apex" 1

# Expose host /product/apex into $ROOTFS/system/product/apex via tmpfs farm_dir
# (LineageOS GSI may have no /system/product/apex, while host apexd reports /product/apex/*.apex)
farm_dir() {
  local fd_t="$1" fd_w="$2" extra="$3" fd_f="$2/farm" fd_o="$2/orig" fd_e fd_n
  assert_inside_rootfs "$fd_t"
  "$BB" mount --make-rprivate "$fd_f" 2>/dev/null || true
  "$BB" umount -l "$fd_f" 2>/dev/null || true
  "$BB" mount --make-rprivate "$fd_o" 2>/dev/null || true
  "$BB" umount -l "$fd_o" 2>/dev/null || true
  mkdir -p "$fd_f" "$fd_o" || return 1
  "$BB" mount -t tmpfs -o size=256k,mode=755 tmpfs "$fd_f" || return 1
  "$BB" mount --make-rprivate "$fd_f" || { "$BB" umount -l "$fd_f"; return 1; }
  for fd_e in "$fd_t"/*; do
    [ -e "$fd_e" ] || [ -L "$fd_e" ] || continue
    fd_n="${fd_e##*/}"
    if [ -L "$fd_e" ]; then cp -P "$fd_e" "$fd_f/$fd_n"
    elif [ -d "$fd_e" ]; then mkdir -p "$fd_f/$fd_n"
    else : > "$fd_f/$fd_n"; fi || { "$BB" umount -l "$fd_f"; return 1; }
  done
  mkdir -p "$fd_f/$extra" || { "$BB" umount -l "$fd_f"; return 1; }
  chmod 755 "$fd_f"
  chcon -R u:object_r:system_file:s0 "$fd_f" 2>/dev/null || true
  "$BB" mount --rbind "$fd_t" "$fd_o" || { "$BB" umount -l "$fd_f"; return 1; }
  "$BB" mount --make-rprivate "$fd_o" || { "$BB" umount -l "$fd_o"; "$BB" umount -l "$fd_f"; return 1; }
  "$BB" mount --bind "$fd_f" "$fd_t" || { "$BB" umount -l "$fd_o"; "$BB" umount -l "$fd_f"; return 1; }
  "$BB" mount --make-rprivate "$fd_t" || true
  for fd_e in "$fd_o"/*; do
    [ -e "$fd_e" ] && [ ! -L "$fd_e" ] || continue
    fd_n="${fd_e##*/}"
    "$BB" mount --rbind "$fd_e" "$fd_t/$fd_n" || return 1
    "$BB" mount --make-rprivate "$fd_t/$fd_n" 2>/dev/null || true
  done
  "$BB" mount -o remount,ro "$fd_f" 2>/dev/null || true
  /system/bin/mount -o remount,ro "$fd_t" 2>/dev/null || true
  remount_ro_bind "$fd_t" || true
  return 0
}

if [ -d /product/apex ] && [ -d "$ROOTFS/system/product" ]; then
  if [ ! -e "$ROOTFS/system/product/apex" ] && [ ! -L "$ROOTFS/system/product/apex" ]; then
    farm_dir "$ROOTFS/system/product" "$STAGE/product_farm" "apex" || die "farm_dir on $ROOTFS/system/product failed"
  fi
  if [ -d "$ROOTFS/system/product/apex" ]; then
    safe_bind --bind /product/apex "$ROOTFS/system/product/apex" 1
    say "Bound host /product/apex -> $ROOTFS/system/product/apex (ro)"
  fi
fi

# Align android.uid.networkstack (UID 1073) to one signer (host Google Mainline signer):
# Host tethering & cellbroadcast APEXes are kept above; swap guest NetworkStack & CaptivePortalLogin
# with host's Google-signed copies (falling back to /data/app update if system APK is a stub).
bind_host_app() {
  local src="$1" dst="$2" pkg="$3" a="" u="" ok=0 x=""
  [ -d "$src" ] && [ -d "$dst" ] || return 1
  assert_inside_rootfs "$dst"
  a="$src/$(basename "$src").apk"
  [ -f "$a" ] || a=$(ls "$src"/*.apk 2>/dev/null | head -n 1)
  if [ -n "$a" ] && [ "$("$BB" head -c 2 "$a" 2>/dev/null)" = "PK" ] && \
     [ "$("$BB" stat -c %s "$a" 2>/dev/null || echo 0)" -gt 65536 ] && \
     "$BB" unzip -l "$a" AndroidManifest.xml >/dev/null 2>&1; then
    ok=1
    for x in "$src"/*.apk; do
      [ -f "$x" ] || continue
      if [ "$("$BB" head -c 2 "$x" 2>/dev/null)" != "PK" ] || ! "$BB" unzip -l "$x" AndroidManifest.xml >/dev/null 2>&1; then
        ok=0
        break
      fi
    done
  fi
  if [ "$ok" = "1" ]; then
    safe_bind --bind "$src" "$dst" 1
    say "Bound host $(basename "$src") -> $dst (ro)"
    return 0
  fi
  if [ -n "$pkg" ]; then
    u=$(ls -d /data/app/*/"$pkg"-*/base.apk /data/app/"$pkg"-*/base.apk 2>/dev/null | head -n 1)
    if [ -n "$u" ] && [ "$("$BB" head -c 2 "$u" 2>/dev/null)" = "PK" ] && \
       "$BB" unzip -l "$u" AndroidManifest.xml >/dev/null 2>&1; then
      "$BB" mount --make-rprivate "$dst" 2>/dev/null || true
      "$BB" umount -l "$dst" 2>/dev/null || true
      if "$BB" mount -t tmpfs -o size=64k,mode=755 tmpfs "$dst"; then
        "$BB" mount --make-rprivate "$dst" 2>/dev/null || true
        : > "$dst/$(basename "$src").apk" && chmod 644 "$dst/$(basename "$src").apk" && \
          "$BB" mount --bind "$u" "$dst/$(basename "$src").apk" && \
          "$BB" mount --make-rprivate "$dst/$(basename "$src").apk" 2>/dev/null || true
        "$BB" mount -o remount,ro,bind "$dst/$(basename "$src").apk" 2>/dev/null || true
        "$BB" mount -o remount,ro "$dst" 2>/dev/null || true
        say "Bound host $pkg update ($u) -> $dst (ro)"
        return 0
      fi
    fi
  fi
  safe_bind --bind "$src" "$dst" 1
  say "Bound host $(basename "$src") (fallback) -> $dst (ro)"
  return 0
}

for d in /system/priv-app/NetworkStackGoogle /system/priv-app/NetworkStack /product/priv-app/NetworkStackGoogle /system_ext/priv-app/NetworkStackGoogle; do
  if [ -d "$d" ] && [ -d "$ROOTFS/system/priv-app/NetworkStack" ]; then
    bind_host_app "$d" "$ROOTFS/system/priv-app/NetworkStack" com.google.android.networkstack && break
  fi
done
for d in /system/app/CaptivePortalLoginGoogle /system/app/CaptivePortalLogin /product/app/CaptivePortalLoginGoogle /system_ext/app/CaptivePortalLoginGoogle; do
  if [ -d "$d" ] && [ -d "$ROOTFS/system/app/CaptivePortalLogin" ]; then
    bind_host_app "$d" "$ROOTFS/system/app/CaptivePortalLogin" com.google.android.captiveportallogin && break
  fi
done

# 4. (All patched /system/* files are baked directly into $STAGE/system.raw in Step 2)

# 5. Modular system_ext ext4 image: HonorQtiIms (VoLTE), HnCamera2, NFC APEX, microG, RRO overlays, vendor codecs xml
SEXT_DIR="$ROOTFS/system/system_ext"
assert_inside_rootfs "$SEXT_DIR"
if [ "$HL_ENABLE_IMS" = "1" ] || [ "$HL_ENABLE_HNCAMERA" = "1" ] || [ "$HL_ENABLE_NFC" = "1" ] || [ "$HL_GMS_MODE" = "microg" ] || [ "$HL_GMS_MODE" = "gapps" ] || [ -f "$OUT/honor400-framework-overlay.apk" ] || [ -f "$OUT/media_codecs_crow_v0_patched.xml" ] || [ -f "$OUT/audio_effects_honor400.xml" ] || [ -f "$OUT/audio_policy_configuration_honor400.xml" ] || [ -f "$OUT/Vendor_2888_Product_2000.kl" ]; then
  if ! awk -v p="$SEXT_DIR" '$5==p {for(i=7;i<=NF;i++) if($i=="-") {if($(i+1)=="ext4") f=1; break}} END{exit !f}' /proc/self/mountinfo 2>/dev/null; then
    OV_SRC="$STAGE/sext_overlay_src"
    rm -rf "$OV_SRC" "$STAGE/sext_overlay_tmpfs"
    mkdir -p "$OV_SRC/framework" "$OV_SRC/etc/permissions" "$OV_SRC/etc/sysconfig"
    if [ -f "$OUT/media_codecs_crow_v0_patched.xml" ]; then
      cp -f "$OUT/media_codecs_crow_v0_patched.xml" "$OV_SRC/etc/media_codecs_crow_v0.xml"
      say "Staged media_codecs_crow_v0.xml into system_ext.raw"
    fi
    if [ -f "$OUT/audio_effects_honor400.xml" ]; then
      cp -f "$OUT/audio_effects_honor400.xml" "$OV_SRC/etc/audio_effects_honor400.xml"
      say "Staged audio_effects_honor400.xml into system_ext.raw"
    fi
    if [ -f "$OUT/audio_policy_configuration_honor400.xml" ]; then
      cp -f "$OUT/audio_policy_configuration_honor400.xml" "$OV_SRC/etc/audio_policy_configuration_honor400.xml"
      say "Staged audio_policy_configuration_honor400.xml into system_ext.raw"
    fi
    if [ -f "$OUT/Vendor_2888_Product_2000.kl" ]; then
      mkdir -p "$OV_SRC/usr/keylayout"
      cp -f "$OUT/Vendor_2888_Product_2000.kl" "$OV_SRC/usr/keylayout/Vendor_2888_Product_2000.kl"
      chown 0:0 "$OV_SRC/usr/keylayout/Vendor_2888_Product_2000.kl" 2>/dev/null || true
      chmod 0644 "$OV_SRC/usr/keylayout/Vendor_2888_Product_2000.kl" 2>/dev/null || true
      chcon u:object_r:system_file:s0 "$OV_SRC/usr/keylayout/Vendor_2888_Product_2000.kl" 2>/dev/null || true
      say "Staged Vendor_2888_Product_2000.kl into system_ext.raw"
    fi
    cat > "$OV_SRC/etc/sysconfig/honorlineage-cellbroadcast.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<config>
    <allow-in-power-save package="com.google.android.cellbroadcastreceiver" />
</config>
XML

    if [ "$HL_ENABLE_IMS" = "1" ] && { [ -f "$OUT/HonorQtiIms_patched.apk" ] || [ -f /system_ext/priv-app/ims/ims.apk ]; }; then
      mkdir -p "$OV_SRC/priv-app/HonorQtiIms/lib/arm64" "$OV_SRC/lib64"
      if [ -f "$OUT/HonorQtiIms_patched.apk" ]; then
        cp -f "$OUT/HonorQtiIms_patched.apk" "$OV_SRC/priv-app/HonorQtiIms/HonorQtiIms.apk"
      else
        cp -f /system_ext/priv-app/ims/ims.apk "$OV_SRC/priv-app/HonorQtiIms/HonorQtiIms.apk"
      fi
      for lib in libimsmedia_jni.so libimscamera_jni.so libSurfaceUtil_jni.so lib-imsvt.so lib-imsvideocodec.so lib-imsvtutils.so lib-imsvtextutils.so; do
        [ -f "/system_ext/lib64/$lib" ] && cp -f "/system_ext/lib64/$lib" "$OV_SRC/lib64/$lib"
      done
      for lib in libimsmedia_jni.so libimscamera_jni.so libSurfaceUtil_jni.so; do
        [ -f "/system_ext/lib64/$lib" ] && cp -f "/system_ext/lib64/$lib" "$OV_SRC/priv-app/HonorQtiIms/lib/arm64/$lib"
      done
      for j in ims-ext-common.jar qti-telephony-hidl-wrapper.jar qti-telephony-utils.jar; do
        [ -f "/system_ext/framework/$j" ] && cp -f "/system_ext/framework/$j" "$OV_SRC/framework/$j"
      done
      [ -f "$OUT/honor_ims_shim.jar" ] && cp -f "$OUT/honor_ims_shim.jar" "$OV_SRC/framework/honor-ims-shim.jar"
      cat > "$OV_SRC/etc/permissions/honorlineage-qti-ims.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<permissions>
    <library name="honor-ims-shim" file="/system_ext/framework/honor-ims-shim.jar" />
    <library name="ims-ext-common" file="/system_ext/framework/ims-ext-common.jar" dependency="honor-ims-shim" />
    <library name="qti-telephony-hidl-wrapper" file="/system_ext/framework/qti-telephony-hidl-wrapper.jar" />
    <library name="qti-telephony-utils" file="/system_ext/framework/qti-telephony-utils.jar" />
</permissions>
XML
      say "Staged HonorQtiIms (org.codeaurora.ims + QTI jars + honor-ims-shim + 6 IMS native libs)"
    fi

    if [ "$HL_ENABLE_NFC" = "1" ] && [ -s "$STAGE/nfcservices.apex" ]; then
      mkdir -p "$OV_SRC/etc" "$OV_SRC/lib64"
      cp -f "$STAGE/nfcservices.apex" "$OV_SRC/etc/com.android.nfcservices.apex"
      [ -f "$APEX_UNPACK/com.android.nfcservices/lib64/libnfc_nci_jni.so" ] && \
        cp -f "$APEX_UNPACK/com.android.nfcservices/lib64/libnfc_nci_jni.so" "$OV_SRC/lib64/libnfc_nci_jni.so"
      say "Staged com.android.nfcservices.apex + libnfc_nci_jni.so for real APEX NFC"
    fi

    if [ "$HL_ENABLE_HNCAMERA" = "1" ] && [ -f /product_h/region_comm/oversea/app/HnCamera2/HnCamera2.apk ]; then
      mkdir -p "$OV_SRC/priv-app/HnCamera2" "$OV_SRC/priv-app/HnCameraExtension" "$OV_SRC/lib64"
      if [ -f "$OUT/HnCamera2_patched.apk" ]; then
        cp -f "$OUT/HnCamera2_patched.apk" "$OV_SRC/priv-app/HnCamera2/HnCamera2.apk"
      else
        cp -f /product_h/region_comm/oversea/app/HnCamera2/HnCamera2.apk "$OV_SRC/priv-app/HnCamera2/HnCamera2.apk"
      fi
      [ -f /system/priv-app/HnCameraExtension/HnCameraExtension.apk ] && \
        cp -f /system/priv-app/HnCameraExtension/HnCameraExtension.apk "$OV_SRC/priv-app/HnCameraExtension/HnCameraExtension.apk"
      if [ -f "$OUT/framework_magic_patched.jar" ]; then
        cp -f "$OUT/framework_magic_patched.jar" "$OV_SRC/framework/framework-magic.jar"
      elif [ -f /system/framework/framework-magic.jar ]; then
        cp -f /system/framework/framework-magic.jar "$OV_SRC/framework/framework-magic.jar"
      fi
      if [ -f "$OUT/framework_res_hnext_patched.apk" ]; then
        cp -f "$OUT/framework_res_hnext_patched.apk" "$OV_SRC/framework/framework-res-hnext.apk"
      elif [ -f /system/framework/framework-res-hnext.apk ]; then
        cp -f /system/framework/framework-res-hnext.apk "$OV_SRC/framework/framework-res-hnext.apk"
      fi
      for j in /system/framework/servicehost.jar /system/framework/camera.extensions.honor.impl.jar \
               /system_ext/framework/postcamera.jar /system_ext/framework/cameramedium.jar /system_ext/framework/dms.jar; do
        [ -f "$j" ] && cp -f "$j" "$OV_SRC/framework/$(basename "$j")"
      done
      [ -f "$OUT/honor_cam_shim.jar" ] && cp -f "$OUT/honor_cam_shim.jar" "$OV_SRC/framework/honor-cam-shim.jar"
      for lib in /system_ext/lib64/libcameramedium_jni.so /system_ext/lib64/cameramedium_native.so \
                 /system_ext/lib64/libPostCamera_jni.so /system/lib64/libServiceHost_jni.so \
                 /system/lib64/libiawareperf_client.so /system/lib64/libiAwareSdkAdapter.so \
                 /system/lib64/libc_secshared.so /system/lib64/libhidltransport.so /system/lib64/libjsoncpp.so \
                 /system/lib64/libhilog_jni.so /system/lib64/libhilog.so \
                 /system/lib64/libhitrace_jni.so /system/lib64/libhitrace.so \
                 /system/lib64/libhwlog_jni.so /system/lib64/libhwlog.so \
                 /system/lib64/libhiview_jni.so /system/lib64/libhiview.so \
                 /system/lib64/libimonitor_jni.so /system/lib64/libiAwareSdk_jni.so /system/lib64/libiAwareSdkCore.so \
                 /system/lib64/libiawareperf_jni.so /system/lib64/libiawareqossched.so \
                 /system/lib64/libhwgallerycache_jni.so /system/lib64/libcolorpicker.so \
                 /system/lib64/libiimagekit_jni.so \
                 /system_ext/lib64/vendor.honor.hardware.camera.cfgsvr@1.0.so /system/lib64/vendor.honor.hardware.camera.cfgsvr@1.0.so \
                 /system_ext/lib64/vendor.honor.hardware.camera.cfgsvr@1.1.so /system/lib64/vendor.honor.hardware.camera.cfgsvr@1.1.so \
                 /system_ext/lib64/vendor.honor.hardware.camera.cfgsvr@1.2.so /system/lib64/vendor.honor.hardware.camera.cfgsvr@1.2.so \
                 /system_ext/lib64/vendor.honor.hardware.camera.cfgsvr@1.3.so /system/lib64/vendor.honor.hardware.camera.cfgsvr@1.3.so \
                 /system_ext/lib64/vendor.honor.hardware.camera.cfgsvr@1.4.so /system/lib64/vendor.honor.hardware.camera.cfgsvr@1.4.so \
                 /system_ext/lib64/vendor.honor.hardware.camera.cfgsvr@1.5.so /system/lib64/vendor.honor.hardware.camera.cfgsvr@1.5.so \
                 /system_ext/lib64/vendor.honor.hardware.camera.cfgsvr@1.6.so /system/lib64/vendor.honor.hardware.camera.cfgsvr@1.6.so \
                 /system_ext/lib64/vendor.honor.hardware.camera.cfgsvr@1.7.so /system/lib64/vendor.honor.hardware.camera.cfgsvr@1.7.so \
                 /system/lib64/vendor.honor.hardware.camera.cfgsvr-V3-ndk.so \
                 /system_ext/lib64/vendor.honor.hardware.camera.cfgsvr-V11-ndk.so /system/lib64/vendor.honor.hardware.camera.cfgsvr-V11-ndk.so \
                 /system_ext/lib64/vendor.honor.hardware.camera.cfgsvr-V12-ndk.so /system/lib64/vendor.honor.hardware.camera.cfgsvr-V12-ndk.so \
                 /system_ext/lib64/vendor.honor.hardware.camera.cfgsvr-V14-ndk.so /system/lib64/vendor.honor.hardware.camera.cfgsvr-V14-ndk.so \
                 /system/lib64/vendor.honor.hardware.iawareperf@1.0.so /system/lib64/vendor.honor.hardware.iawareperf-V1-ndk.so; do
        [ -f "$lib" ] && [ ! -f "$OV_SRC/lib64/$(basename "$lib")" ] && cp -f "$lib" "$OV_SRC/lib64/$(basename "$lib")"
      done
      cat > "$OV_SRC/etc/permissions/honorlineage-hncamera.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<permissions>
    <library name="androidhnext" file="/system_ext/framework/framework-res-hnext.apk" />
    <library name="honor-cam-shim" file="/system_ext/framework/honor-cam-shim.jar" />
    <library name="com.hihonor.postcamera" file="/system_ext/framework/postcamera.jar" dependency="androidhnext" />
    <library name="servicehost" file="/system_ext/framework/servicehost.jar" />
    <library name="com.hihonor.cameramedium" file="/system_ext/framework/cameramedium.jar" />
    <library name="com.hihonor.audioalgo" file="/system_ext/framework/framework-magic.jar" dependency="honor-cam-shim" />
    <privapp-permissions package="com.hihonor.camera">
        <permission name="android.permission.REAL_GET_TASKS" />
        <permission name="android.permission.MODIFY_AUDIO_ROUTING" />
        <permission name="android.permission.BYPASS_CONCURRENT_RECORD_AUDIO_RESTRICTION" />
        <permission name="android.permission.WRITE_SECURE_SETTINGS" />
        <permission name="android.permission.START_ACTIVITIES_FROM_BACKGROUND" />
        <permission name="android.permission.STATUS_BAR" />
        <permission name="android.permission.STOP_APP_SWITCHES" />
    </privapp-permissions>
    <privapp-permissions package="com.hihonor.cameraextension">
        <permission name="android.permission.SUBSTITUTE_NOTIFICATION_APP_NAME" />
        <permission name="android.permission.WRITE_SECURE_SETTINGS" />
    </privapp-permissions>
</permissions>
XML
      say "Staged HnCamera2 + framework-res-hnext.apk + servicehost.jar + compat jars, honor-cam-shim & native libs"
    fi

    if [ "$HL_GMS_MODE" = "microg" ] && [ -s "$STAGE/microg/GmsCore.apk" ]; then
      mkdir -p "$OV_SRC/priv-app/GmsCore/lib/arm64" "$OV_SRC/etc/sysconfig" "$OV_SRC/etc/default-permissions"
      ln -f "$STAGE/microg/GmsCore.apk" "$OV_SRC/priv-app/GmsCore/GmsCore.apk" 2>/dev/null || \
        cp -f "$STAGE/microg/GmsCore.apk" "$OV_SRC/priv-app/GmsCore/GmsCore.apk"
      if "$BB" unzip -l "$STAGE/microg/GmsCore.apk" 'lib/arm64-v8a/*.so' >/dev/null 2>&1; then
        "$BB" unzip -joq "$STAGE/microg/GmsCore.apk" 'lib/arm64-v8a/*.so' -d "$OV_SRC/priv-app/GmsCore/lib/arm64" || \
          die "extract GmsCore arm64 libs failed"
      fi
      if [ -s "$STAGE/microg/FakeStore.apk" ]; then
        mkdir -p "$OV_SRC/priv-app/FakeStore"
        ln -f "$STAGE/microg/FakeStore.apk" "$OV_SRC/priv-app/FakeStore/FakeStore.apk" 2>/dev/null || \
          cp -f "$STAGE/microg/FakeStore.apk" "$OV_SRC/priv-app/FakeStore/FakeStore.apk"
      fi
      if [ -s "$STAGE/microg/GsfProxy.apk" ]; then
        mkdir -p "$OV_SRC/app/GsfProxy"
        ln -f "$STAGE/microg/GsfProxy.apk" "$OV_SRC/app/GsfProxy/GsfProxy.apk" 2>/dev/null || \
          cp -f "$STAGE/microg/GsfProxy.apk" "$OV_SRC/app/GsfProxy/GsfProxy.apk"
      fi
      cat > "$OV_SRC/etc/permissions/privapp-permissions-microg.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<permissions>
    <privapp-permissions package="com.google.android.gms">
        <permission name="android.permission.PROVIDE_REMOTE_CREDENTIALS" />
        <permission name="android.permission.PROVIDE_DEFAULT_ENABLED_CREDENTIAL_SERVICE" />
        <permission name="android.permission.CHANGE_DEVICE_IDLE_TEMP_WHITELIST" />
        <permission name="android.permission.UPDATE_APP_OPS_STATS" />
        <permission name="android.permission.LOCATION_HARDWARE" />
        <permission name="android.permission.INSTALL_LOCATION_PROVIDER" />
        <permission name="android.permission.NETWORK_SCAN" />
        <permission name="android.permission.MODIFY_PHONE_STATE" />
        <permission name="android.permission.DUMP" />
        <permission name="android.permission.MANAGE_USB" />
        <permission name="android.permission.START_ACTIVITIES_FROM_BACKGROUND" />
        <permission name="android.permission.UPDATE_DEVICE_STATS" />
        <permission name="android.permission.WATCH_APPOPS" />
        <permission name="android.permission.INTERACT_ACROSS_USERS" />
    </privapp-permissions>
    <privapp-permissions package="com.android.vending">
        <permission name="android.permission.INSTALL_PACKAGES" />
        <permission name="android.permission.DELETE_PACKAGES" />
        <permission name="android.permission.INTERACT_ACROSS_USERS" />
    </privapp-permissions>
</permissions>
XML
      cat > "$OV_SRC/etc/sysconfig/microg.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<config>
    <allow-in-power-save package="com.google.android.gms" />
    <allow-in-data-usage-save package="com.google.android.gms" />
    <allow-in-power-save package="com.android.vending" />
</config>
XML
      cat > "$OV_SRC/etc/default-permissions/default-permissions-microg.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<exceptions>
    <exception package="com.google.android.gms">
        <permission name="android.permission.ACCESS_COARSE_LOCATION" fixed="false" />
        <permission name="android.permission.ACCESS_FINE_LOCATION" fixed="false" />
        <permission name="android.permission.ACCESS_BACKGROUND_LOCATION" fixed="false" />
        <permission name="android.permission.POST_NOTIFICATIONS" fixed="false" />
        <permission name="android.permission.READ_PHONE_STATE" fixed="false" />
    </exception>
</exceptions>
XML
      say "Staged official microG GmsCore + FakeStore + privapp/sysconfig/default-permissions"
    elif [ "$HL_GMS_MODE" = "gapps" ] && [ -d "$STAGE/gapps/core/priv-app" ]; then
      /system/bin/cp -af "$STAGE/gapps/core/." "$OV_SRC/" || die "copy curated Core GApps into OV_SRC failed"
      say "Staged Minimal Core GApps (PrebuiltGmsCore, Phonesky, GoogleServicesFramework, configs)"
    elif [ "$HL_GMS_MODE" = "gapps" ] && [ -d "$STAGE/gapps/priv-app" ]; then
      /system/bin/cp -af "$STAGE/gapps/." "$OV_SRC/" || die "copy curated Core GApps into OV_SRC failed"
      say "Staged Minimal Core GApps (PrebuiltGmsCore, Phonesky, GoogleServicesFramework, configs)"
    fi

    if [ -f "$OUT/honor400-framework-overlay.apk" ] || [ -f "$OUT/honor400-systemui-overlay.apk" ]; then
      mkdir -p "$OV_SRC/overlay/config"
      [ -f "$OUT/honor400-framework-overlay.apk" ] && \
        cp -f "$OUT/honor400-framework-overlay.apk" "$OV_SRC/overlay/honor400-framework-overlay.apk"
      [ -f "$OUT/honor400-systemui-overlay.apk" ] && \
        cp -f "$OUT/honor400-systemui-overlay.apk" "$OV_SRC/overlay/honor400-systemui-overlay.apk"
      {
        cat <<'XML'
<config>
    <overlay package="android.gsi.overlay" mutable="false" enabled="true" />
    <overlay package="com.android.systemui.gsi.overlay" mutable="false" enabled="true" />
    <overlay package="dev.honorlineage.overlay.framework" mutable="false" enabled="true" />
    <overlay package="dev.honorlineage.overlay.systemui" mutable="false" enabled="true" />
XML
        if [ "$HL_GMS_MODE" = "gapps" ]; then
          [ -f "$OV_SRC/overlay/GmsOverlay.apk" ] && \
            echo '    <overlay package="com.mtg.gmsoverlay" mutable="false" enabled="true" />'
          [ -f "$OV_SRC/overlay/GmsSettingsProviderOverlay.apk" ] && \
            echo '    <overlay package="com.mtg.gmssettingsprovideroverlay" mutable="false" enabled="true" />'
        fi
        echo '</config>'
      } > "$OV_SRC/overlay/config/config.xml"
      say "Staged Honor 400 framework & systemui RRO overlays (6000mAh, 120Hz Smooth Display, 60fps screenrecord cap, OLED curve, cutout)"
    fi

    chmod -R a+rX "$OV_SRC"
    chcon -R u:object_r:system_file:s0 "$OV_SRC" 2>/dev/null || true
    find "$OV_SRC" -name '*.so' -exec chcon u:object_r:system_lib_file:s0 {} \; 2>/dev/null || true

    # Unmount any pre-bound /system/system_ext/apex BEFORE copying or mounting over $SEXT_DIR
    if awk -v p="$SEXT_DIR/apex" '$5==p {f=1} END{exit !f}' /proc/self/mountinfo 2>/dev/null; then
      "$BB" mount --make-rprivate "$SEXT_DIR/apex" 2>/dev/null || true
      "$BB" umount -l "$SEXT_DIR/apex" 2>/dev/null || true
    fi

    SEXT_FILES_HASH=$(
      (
        cd "$OV_SRC" &&
        find . -type f | sort | while IFS= read -r _f; do
          sha256sum "$_f" 2>/dev/null
        done
      ) | sha256sum | awk '{print $1}'
    )
    SEXT_SIG="v7|ims=${HL_ENABLE_IMS}|cam=${HL_ENABLE_HNCAMERA}|nfc=${HL_ENABLE_NFC}|gms=${HL_GMS_MODE}|files=${SEXT_FILES_HASH}"
    CUR_SEXT_SIG=$(cat "$STAGE/system_ext.sig" 2>/dev/null || echo "")

    if [ ! -s "$STAGE/system_ext.raw" ] || [ "$CUR_SEXT_SIG" != "$SEXT_SIG" ]; then
      for l in $("$BB" losetup -a 2>/dev/null | grep -E "honorlineage/system_ext\.raw(\.tmp)?$" | cut -d: -f1); do
        "$BB" losetup -d "$l" 2>/dev/null || true
      done
      for l in $("$BB" losetup -a 2>/dev/null | grep "honorlineage/system_ext.raw" | cut -d: -f1); do
        "$BB" losetup -d "$l" 2>/dev/null || true
      done
      SEXT_MNT="$STAGE/sext_mnt"
      if awk -v p="$SEXT_MNT" '$5==p {f=1} END{exit !f}' /proc/self/mountinfo 2>/dev/null; then
        "$BB" mount --make-rprivate "$SEXT_MNT" 2>/dev/null || true
        "$BB" umount -l "$SEXT_MNT" 2>/dev/null || true
      fi
      rm -rf "$SEXT_MNT" "$STAGE/system_ext.raw.tmp"
      mkdir -p "$SEXT_MNT"

      ORIG_MB=$(du -sm "$SEXT_DIR" 2>/dev/null | awk '{print $1}')
      OV_MB=$(du -sm "$OV_SRC" 2>/dev/null | awk '{print $1}')
      [ -n "$ORIG_MB" ] || ORIG_MB=670
      [ -n "$OV_MB" ] || OV_MB=162
      IMG_MB=$((ORIG_MB + OV_MB + 192))
      [ "$IMG_MB" -lt 900 ] && IMG_MB=900

      say "Building ext4 image $STAGE/system_ext.raw (${IMG_MB}MB; orig=${ORIG_MB}MB + ov=${OV_MB}MB)..."
      dd if=/dev/zero of="$STAGE/system_ext.raw.tmp" bs=1M count=0 seek="$IMG_MB" 2>/dev/null || die "dd system_ext.raw.tmp failed"
      /system/bin/mke2fs -t ext4 -m 0 -F "$STAGE/system_ext.raw.tmp" >/dev/null || die "mke2fs system_ext.raw failed"

      SEXT_RW_LOOP=$(alloc_free_loop) || die "no free loop device for system_ext build"
      "$BB" losetup "$SEXT_RW_LOOP" "$STAGE/system_ext.raw.tmp" || die "losetup rw system_ext.raw.tmp failed"
      "$BB" mount -t ext4 -o rw "$SEXT_RW_LOOP" "$SEXT_MNT" || {
        "$BB" losetup -d "$SEXT_RW_LOOP" 2>/dev/null || true
        die "mount rw system_ext.raw.tmp failed"
      }
      "$BB" mount --make-rprivate "$SEXT_MNT" 2>/dev/null || true

      # Use toybox cp -a --preserve=all to preserve exact original SELinux contexts (hwservicemanager_exec, etc.)
      /system/bin/cp -a --preserve=all "$SEXT_DIR/." "$SEXT_MNT/" || {
        "$BB" umount -l "$SEXT_MNT" 2>/dev/null || true
        "$BB" losetup -d "$SEXT_RW_LOOP" 2>/dev/null || true
        die "cp original system_ext failed"
      }
      /system/bin/cp -af "$OV_SRC/." "$SEXT_MNT/" || {
        "$BB" umount -l "$SEXT_MNT" 2>/dev/null || true
        "$BB" losetup -d "$SEXT_RW_LOOP" 2>/dev/null || true
        die "cp overlay into system_ext.raw failed"
      }
      mkdir -p "$SEXT_MNT/apex"

      # Apply permissions and SELinux labels ONLY on added/overlaid paths from $OV_SRC
      (
        cd "$OV_SRC" &&
        find . -mindepth 1 | while IFS= read -r rel; do
          p="$SEXT_MNT/${rel#./}"
          if [ -d "$p" ]; then
            chmod 755 "$p" 2>/dev/null || true
            chcon u:object_r:system_file:s0 "$p" 2>/dev/null || true
          elif [ -e "$p" ]; then
            chmod 644 "$p" 2>/dev/null || true
            case "$p" in
              *.so) chcon u:object_r:system_lib_file:s0 "$p" 2>/dev/null || true ;;
              */etc/media_codecs_crow_v0.xml|*/etc/audio_effects_honor400.xml|*/etc/audio_policy_configuration_honor400.xml) chcon u:object_r:vendor_configs_file:s0 "$p" 2>/dev/null || true ;;
              *) chcon u:object_r:system_file:s0 "$p" 2>/dev/null || true ;;
            esac
          fi
        done
      )
      chown 0:0 "$SEXT_MNT" 2>/dev/null || true
      chmod 0755 "$SEXT_MNT" 2>/dev/null || true
      chcon u:object_r:system_file:s0 "$SEXT_MNT" 2>/dev/null || true

      if [ -f "$SEXT_MNT/etc/build.prop" ]; then
        _h_fp=$(getprop ro.build.fingerprint 2>/dev/null || echo "")
        _h_brand=$(getprop ro.product.brand 2>/dev/null || echo ""); [ -n "$_h_brand" ] || _h_brand="HONOR"
        _h_model=$(getprop ro.product.model 2>/dev/null || echo ""); [ -n "$_h_model" ] || _h_model="DNY-NX9"
        _h_dev=$(getprop ro.product.device 2>/dev/null || echo ""); [ -n "$_h_dev" ] || _h_dev="HNDNYX"
        "$BB" awk -v fp="$_h_fp" -v brd="$_h_brand" -v mdl="$_h_model" -v dev="$_h_dev" '
          /^#.*GSI/ { next }
          /^ro\.control_privapp_permissions=disable$/ { next }
          /^ro\.product\.system_ext\.brand=/ { print "ro.product.system_ext.brand=" brd; next }
          /^ro\.product\.system_ext\.device=/ { print "ro.product.system_ext.device=" dev; next }
          /^ro\.product\.system_ext\.manufacturer=/ { print "ro.product.system_ext.manufacturer=" brd; next }
          /^ro\.product\.system_ext\.model=/ { print "ro.product.system_ext.model=" mdl; next }
          /^ro\.product\.system_ext\.name=/ { print "ro.product.system_ext.name=" mdl; next }
          /^ro\.system_ext\.build\.type=/ { print "ro.system_ext.build.type=user"; next }
          /^ro\.system_ext\.build\.flavor=/ { print "ro.system_ext.build.flavor=magic-user"; next }
          fp != "" && /^ro\.system_ext\.build\.fingerprint=/ { print "ro.system_ext.build.fingerprint=" fp; next }
          { print }
        ' "$SEXT_MNT/etc/build.prop" > "$SEXT_MNT/etc/build.prop.tmp" && \
          mv -f "$SEXT_MNT/etc/build.prop.tmp" "$SEXT_MNT/etc/build.prop" && \
          chmod 600 "$SEXT_MNT/etc/build.prop" && \
          chcon u:object_r:system_file:s0 "$SEXT_MNT/etc/build.prop" 2>/dev/null || true
      fi

      find "$SEXT_MNT" -type l -exec chcon -h u:object_r:system_file:s0 {} + 2>/dev/null || true
      find "$SEXT_MNT" \( -path "*/lib/*" -o -path "*/lib64/*" \) -type l -exec chcon -h u:object_r:system_lib_file:s0 {} + 2>/dev/null || true
      [ -d "$SEXT_MNT/lost+found" ] && chcon u:object_r:system_file:s0 "$SEXT_MNT/lost+found" 2>/dev/null || true

      sync
      "$BB" umount "$SEXT_MNT" || "$BB" umount -l "$SEXT_MNT" || die "unmount system_ext build failed"
      "$BB" losetup -d "$SEXT_RW_LOOP" 2>/dev/null || true
      rmdir "$SEXT_MNT" 2>/dev/null || rm -rf "$SEXT_MNT"
      mv -f "$STAGE/system_ext.raw.tmp" "$STAGE/system_ext.raw" || die "mv system_ext.raw failed"
      printf '%s\n' "$SEXT_SIG" > "$STAGE/system_ext.sig"
      say "Built $STAGE/system_ext.raw cleanly (sig=$SEXT_FILES_HASH)"
    fi

    for l in $("$BB" losetup -a 2>/dev/null | grep "honorlineage/system_ext.raw" | cut -d: -f1); do
      "$BB" losetup -d "$l" 2>/dev/null || true
    done
    SEXT_LOOP=$(alloc_free_loop) || die "no free loop device for system_ext.raw"
    "$BB" losetup -r "$SEXT_LOOP" "$STAGE/system_ext.raw" || die "losetup -r system_ext.raw failed"
    "$BB" mount -t ext4 -o ro "$SEXT_LOOP" "$SEXT_DIR" || {
      "$BB" losetup -d "$SEXT_LOOP" 2>/dev/null || true
      die "mount ext4 ro system_ext.raw failed"
    }
    "$BB" mount --make-rprivate "$SEXT_DIR" 2>/dev/null || true
    if [ -d /system_ext/apex ] && [ -d "$SEXT_DIR/apex" ]; then
      safe_bind --bind /system_ext/apex "$SEXT_DIR/apex" 1
    fi
    say "Mounted guest system_ext.raw (ext4 ro) on $SEXT_DIR via $SEXT_LOOP"
  fi
  if [ -f "$SEXT_DIR/etc/media_codecs_crow_v0.xml" ] && [ -e "$ROOTFS/vendor/etc/media_codecs_crow_v0.xml" ]; then
    safe_bind --bind "$SEXT_DIR/etc/media_codecs_crow_v0.xml" "$ROOTFS/vendor/etc/media_codecs_crow_v0.xml" 1
    say "Bound vendor/etc/media_codecs_crow_v0.xml from system_ext.raw (ro)"
  fi
  if [ -f "$SEXT_DIR/etc/audio_effects_honor400.xml" ] && [ -e "$ROOTFS/vendor/etc/audio/sku_crow/audio_effects.xml" ]; then
    safe_bind --bind "$SEXT_DIR/etc/audio_effects_honor400.xml" "$ROOTFS/vendor/etc/audio/sku_crow/audio_effects.xml" 1
    say "Bound vendor/etc/audio/sku_crow/audio_effects.xml from system_ext.raw (ro)"
  fi
  if [ -f "$SEXT_DIR/etc/audio_policy_configuration_honor400.xml" ]; then
    for _apc_tgt in "$ROOTFS/vendor/etc/audio/sku_crow_qssi/audio_policy_configuration.xml" "$ROOTFS/vendor/etc/audio/sku_crow/audio_policy_configuration.xml"; do
      if [ -e "$_apc_tgt" ]; then
        safe_bind --bind "$SEXT_DIR/etc/audio_policy_configuration_honor400.xml" "$_apc_tgt" 1
        say "Bound ${_apc_tgt#$ROOTFS/} from system_ext.raw (ro)"
      fi
    done
  fi
fi

# 5b. Provision isolated Guest /data/adb + hl_metamodule + Stealth RO ext4 Guest Module Engine
GDATA="${HL_DATA_DIR:-$STAGE/data}"
mkdir -p "$GDATA/adb/ksu/bin" "$GDATA/adb/ksu/lib" "$GDATA/adb/ksu/module_configs" \
         "$GDATA/adb/ksu/profile/templates" "$GDATA/adb/modules/hl_metamodule" \
         "$GDATA/adb/modules_update" "$GDATA/adb/service.d" \
         "$GDATA/adb/post-fs-data.d" "$GDATA/adb/boot-completed.d"
if [ -f /data/adb/ksud ]; then
  if [ ! -f "$GDATA/adb/ksud" ] || [ "$(stat -c %s /data/adb/ksud 2>/dev/null)" != "$(stat -c %s "$GDATA/adb/ksud" 2>/dev/null)" ]; then
    cp -f /data/adb/ksud "$GDATA/adb/ksud"
  fi
fi
for _kb in busybox bootctl; do
  if [ -f "/data/adb/ksu/bin/$_kb" ]; then
    if [ ! -f "$GDATA/adb/ksu/bin/$_kb" ] || [ "$(stat -c %s "/data/adb/ksu/bin/$_kb" 2>/dev/null)" != "$(stat -c %s "$GDATA/adb/ksu/bin/$_kb" 2>/dev/null)" ]; then
      cp -f "/data/adb/ksu/bin/$_kb" "$GDATA/adb/ksu/bin/$_kb"
    fi
  fi
done
[ -d /data/adb/ksu/lib ] && [ -n "$(ls -A /data/adb/ksu/lib 2>/dev/null)" ] && cp -af /data/adb/ksu/lib/. "$GDATA/adb/ksu/lib/" 2>/dev/null || true
[ -f /data/adb/ksu/.feature_config ] && [ ! -f "$GDATA/adb/ksu/.feature_config" ] && cp -f /data/adb/ksu/.feature_config "$GDATA/adb/ksu/.feature_config" 2>/dev/null || true
[ -f "$STAGE/runtime/hl" ] && { rm -f "$GDATA/adb/ksu/bin/hl"; cp -f "$STAGE/runtime/hl" "$GDATA/adb/ksu/bin/hl"; }
rm -f "$GDATA/adb/ksu/bin/znctl" "$GDATA/adb/ksu/bin/rmlwk" 2>/dev/null || true
ln -sfn /data/adb/ksud "$GDATA/adb/ksu/bin/ksud"
ln -sfn /data/adb/ksud "$GDATA/adb/ksu/bin/resetprop"
cat > "$GDATA/adb/modules/hl_metamodule/module.prop" <<'METAPROP'
id=hl_metamodule
name=HonorLineage Stealth Mount Engine
version=v1.0
versionCode=1
author=honorlineage
description=Guest-isolated stealth RO ext4 module mounter (no /adb/ mount leak).
metamodule=1
METAPROP
cat > "$GDATA/adb/modules/hl_metamodule/action.sh" <<'METAACT'
#!/system/bin/sh
echo "=== HonorLineage Guest KernelSU Next ==="
echo "SELinux: $(getenforce 2>/dev/null)"
echo "Active Guest Modules:"
for d in /data/adb/modules/*; do
  [ -d "$d" ] || continue
  id=$(basename "$d")
  [ -f "$d/disable" ] && st=OFF || st=ON
  [ -f "$d/remove" ] && st=PENDING_REMOVE
  echo "  - $id ($st)"
done
echo "Note: To activate newly installed/modified system modules without losing temp root, run: su -c 'hl reload'"
METAACT
ln -sfn /data/adb/modules/hl_metamodule "$GDATA/adb/metamodule"

# Promote queued module updates & prune removed modules in Guest /data/adb
for _upd in "$GDATA/adb/modules_update/"*; do
  [ -d "$_upd" ] || continue
  _mid=$(basename "$_upd")
  [ "$_mid" = "hl_metamodule" ] && continue
  rm -rf "$GDATA/adb/modules/$_mid"
  mv -f "$_upd" "$GDATA/adb/modules/$_mid"
done
for _mod in "$GDATA/adb/modules/"*; do
  [ -d "$_mod" ] || continue
  _mid=$(basename "$_mod")
  [ "$_mid" = "hl_metamodule" ] && continue
  if [ -f "$_mod/remove" ]; then
    rm -rf "$_mod"
    say "Removed Guest module $_mid"
  fi
done

chown -R 0:0 "$GDATA/adb" 2>/dev/null || true
chmod 0700 "$GDATA/adb" "$GDATA/adb/ksu" 2>/dev/null || true
chmod 0755 "$GDATA/adb/ksud" "$GDATA/adb/ksu/bin" "$GDATA/adb/modules" "$GDATA/adb/modules/hl_metamodule" \
           "$GDATA/adb/modules/hl_metamodule/action.sh" "$GDATA/adb/ksu/bin/busybox" \
           "$GDATA/adb/ksu/bin/bootctl" "$GDATA/adb/ksu/bin/hl" 2>/dev/null || true
chmod 0644 "$GDATA/adb/modules/hl_metamodule/module.prop" 2>/dev/null || true
[ -f "$GDATA/adb/ksu/.feature_config" ] && chmod 0600 "$GDATA/adb/ksu/.feature_config" 2>/dev/null || true
chcon -R u:object_r:adb_data_file:s0 "$GDATA/adb" 2>/dev/null || true
for _kf in "$GDATA/adb/ksud" "$GDATA/adb/ksu/bin/busybox" "$GDATA/adb/ksu/bin/bootctl" "$GDATA/adb/ksu/bin/hl"; do
  [ -e "$_kf" ] && chcon u:object_r:ksu_file:s0 "$_kf" 2>/dev/null || true
done

# Redirect ksud/libksud.so /proc/1/ns/mnt switch to /data/1/ns/mnt -> /proc/self/ns/mnt inside Guest
mkdir -p "$GDATA/1/ns"
ln -sfn /proc/self/ns/mnt "$GDATA/1/ns/mnt"
chown -hR 0:0 "$GDATA/1" 2>/dev/null || chown -R 0:0 "$GDATA/1" 2>/dev/null || true
chmod 0700 "$GDATA/1" "$GDATA/1/ns" 2>/dev/null || true
chcon u:object_r:adb_data_file:s0 "$GDATA/1" "$GDATA/1/ns" 2>/dev/null || true

# Clear read-only (0444) libsu DCL cache jar so RootService binds cleanly across boots
rm -f "$GDATA"/user_de/0/com.rifsxd.ksunext*/cache/main.jar \
      "$GDATA"/user_de/0/me.weishu.kernelsu*/cache/main.jar 2>/dev/null || true

patch_ksud_guest_ns() {
  local _f="$1" _ko="" _hdr="" _hdr2="" _ug="" _md="" _ctx=""
  [ -f "$_f" ] || return 0
  _ko=$(grep -obaF /ns/mnt "$_f" 2>/dev/null | cut -d: -f1)
  [ "$(printf '%s\n' "$_ko" | grep -c .)" = 1 ] || return 0
  _hdr=$("$BB" dd if="$_f" bs=1 skip=$((_ko - 9)) count=9 2>/dev/null | "$BB" od -An -tx1 | tr -d ' \n')
  [ "$_hdr" = "062f646174612fc007" ] && return 0
  [ "$_hdr" = "062f70726f632fc007" ] || return 0
  _ug=$(stat -c '%u:%g' "$_f" 2>/dev/null || echo "")
  _md=$(stat -c '%a' "$_f" 2>/dev/null || echo "")
  _ctx=$(ls -Z "$_f" 2>/dev/null | awk '{print $1}')
  cp -f "$_f" "$_f.tmp" || return 1
  printf /data/ | "$BB" dd of="$_f.tmp" bs=1 seek=$((_ko - 8)) conv=notrunc 2>/dev/null || { rm -f "$_f.tmp"; return 1; }
  _hdr2=$("$BB" dd if="$_f.tmp" bs=1 skip=$((_ko - 9)) count=9 2>/dev/null | "$BB" od -An -tx1 | tr -d ' \n')
  [ "$_hdr2" = "062f646174612fc007" ] || { rm -f "$_f.tmp"; return 1; }
  [ -n "$_ug" ] && chown "$_ug" "$_f.tmp" 2>/dev/null || true
  [ -n "$_md" ] && chmod "$_md" "$_f.tmp" 2>/dev/null || true
  [ -n "$_ctx" ] && [ "$_ctx" != "?" ] && chcon "$_ctx" "$_f.tmp" 2>/dev/null || true
  mv -f "$_f.tmp" "$_f"
}

# Clear read-only (0444) libsu DCL cache jar & patch libksud.so for any installed KSU manager (including spoofed packages)
patch_ksud_guest_ns "$GDATA/adb/ksud" || say "WARN: patch_ksud_guest_ns failed on $GDATA/adb/ksud"
for _klib in "$GDATA"/app/*/*/lib/arm64/libksud.so \
             "$GDATA"/app/*/lib/arm64/libksud.so; do
  [ -f "$_klib" ] || continue
  patch_ksud_guest_ns "$_klib" || say "WARN: patch_ksud_guest_ns failed on $_klib"
  _kpkg_dir=$(basename "$(dirname "$(dirname "$(dirname "$_klib")")")")
  _kpkg="${_kpkg_dir%%-*}"
  [ -n "$_kpkg" ] && rm -f "$GDATA/user_de/0/$_kpkg/cache/main.jar" 2>/dev/null || true
done
rm -f "$GDATA"/user_de/0/com.rifsxd.ksunext*/cache/main.jar \
      "$GDATA"/user_de/0/me.weishu.kernelsu*/cache/main.jar 2>/dev/null || true

GMOD_MNT="$STAGE/guest_mods_mnt"
GMOD_SPEC=""
for _mod in "$GDATA/adb/modules/"*; do
  [ -d "$_mod/system" ] || continue
  _mid=$(basename "$_mod")
  [ "$_mid" = "hl_metamodule" ] && continue
  [ -f "$_mod/disable" ] && continue
  [ -f "$_mod/remove" ] && continue
  _mfiles=$(cd "$_mod" && find system -type f -o -type l 2>/dev/null | LC_ALL=C sort)
  [ -n "$_mfiles" ] || continue
  _msig=$(cd "$_mod" && find system \( -type f -o -type l \) -exec stat -c '%n:%s:%Y' {} + 2>/dev/null | LC_ALL=C sort)
  GMOD_SPEC="${GMOD_SPEC}${_mid}:${_msig}
"
done
if [ -n "$GMOD_SPEC" ]; then
  GMOD_SIG=$(printf '%s' "$GMOD_SPEC" | sha256sum | cut -d' ' -f1)
  CUR_GMOD_SIG=$(cat "$STAGE/guest_mods.sig" 2>/dev/null || echo "")
  mkdir -p "$GMOD_MNT"
  if awk -v p="$GMOD_MNT" '$5==p {f=1} END{exit !f}' /proc/self/mountinfo 2>/dev/null; then
    "$BB" mount --make-rprivate "$GMOD_MNT" 2>/dev/null || true
    "$BB" umount -l "$GMOD_MNT" 2>/dev/null || true
  fi
  if [ ! -f "$STAGE/guest_mods.raw" ] || [ "$CUR_GMOD_SIG" != "$GMOD_SIG" ]; then
    for l in $("$BB" losetup -a 2>/dev/null | grep -E "honorlineage/guest_mods\.raw(\.tmp)?$" | cut -d: -f1); do
      "$BB" losetup -d "$l" 2>/dev/null || true
    done
    GMOD_BUILD="$STAGE/guest_mods_build"
    rm -rf "$GMOD_BUILD" "$STAGE/guest_mods.raw.tmp"
    mkdir -p "$GMOD_BUILD/system"
    for _mod in "$GDATA/adb/modules/"*; do
      [ -d "$_mod/system" ] || continue
      _mid=$(basename "$_mod")
      [ "$_mid" = "hl_metamodule" ] && continue
      [ -f "$_mod/disable" ] && continue
      [ -f "$_mod/remove" ] && continue
      /system/bin/cp -af "$_mod/system/." "$GMOD_BUILD/system/" || die "cp Guest module $_mid system failed"
    done
    GMOD_PAYLOAD_MB=$(du -sm "$GMOD_BUILD" 2>/dev/null | awk '{print $1+0}')
    GMOD_IMG_MB=$((GMOD_PAYLOAD_MB + 16))
    [ "$GMOD_IMG_MB" -lt 32 ] && GMOD_IMG_MB=32
    say "Building stealth ext4 image $STAGE/guest_mods.raw (${GMOD_IMG_MB}MB; payload=${GMOD_PAYLOAD_MB}MB)..."
    dd if=/dev/zero of="$STAGE/guest_mods.raw.tmp" bs=1M count=0 seek="$GMOD_IMG_MB" 2>/dev/null || die "dd guest_mods.raw.tmp failed"
    /system/bin/mke2fs -t ext4 -m 0 -F "$STAGE/guest_mods.raw.tmp" >/dev/null || die "mke2fs guest_mods.raw failed"
    GMOD_RW_LOOP=$(alloc_free_loop) || die "no free loop device for guest_mods build"
    "$BB" losetup "$GMOD_RW_LOOP" "$STAGE/guest_mods.raw.tmp" || die "losetup rw guest_mods.raw.tmp failed"
    "$BB" mount -t ext4 -o rw "$GMOD_RW_LOOP" "$GMOD_MNT" || { "$BB" losetup -d "$GMOD_RW_LOOP" 2>/dev/null || true; die "mount rw guest_mods.raw.tmp failed"; }
    "$BB" mount --make-rprivate "$GMOD_MNT" 2>/dev/null || true
    /system/bin/cp -af "$GMOD_BUILD/." "$GMOD_MNT/" || { "$BB" umount -l "$GMOD_MNT" 2>/dev/null || true; "$BB" losetup -d "$GMOD_RW_LOOP" 2>/dev/null || true; die "cp guest_mods_build failed"; }
    find "$GMOD_MNT" -mindepth 1 | while IFS= read -r _p; do
      chown 0:0 "$_p" 2>/dev/null || true
      if [ -d "$_p" ]; then
        chmod 0755 "$_p" 2>/dev/null || true
        chcon u:object_r:system_file:s0 "$_p" 2>/dev/null || true
      elif [ ! -L "$_p" ]; then
        case "$_p" in
          */bin/*|*/xbin/*) chmod 0755 "$_p" 2>/dev/null || true ;;
          *) chmod 0644 "$_p" 2>/dev/null || true ;;
        esac
        case "$_p" in
          */etc/font_fallback.xml) chcon u:object_r:system_font_fallback_file:s0 "$_p" 2>/dev/null || true ;;
          *.so) chcon u:object_r:system_lib_file:s0 "$_p" 2>/dev/null || true ;;
          *) chcon u:object_r:system_file:s0 "$_p" 2>/dev/null || true ;;
        esac
      fi
    done
    chown 0:0 "$GMOD_MNT" 2>/dev/null || true
    chmod 0755 "$GMOD_MNT" 2>/dev/null || true
    chcon u:object_r:system_file:s0 "$GMOD_MNT" 2>/dev/null || true
    sync
    "$BB" umount "$GMOD_MNT" || "$BB" umount -l "$GMOD_MNT" || die "unmount guest_mods build failed"
    "$BB" losetup -d "$GMOD_RW_LOOP" 2>/dev/null || true
    rm -rf "$GMOD_BUILD"
    mv -f "$STAGE/guest_mods.raw.tmp" "$STAGE/guest_mods.raw" || die "mv guest_mods.raw failed"
    printf '%s\n' "$GMOD_SIG" > "$STAGE/guest_mods.sig"
  fi
  for l in $("$BB" losetup -a 2>/dev/null | grep "honorlineage/guest_mods.raw" | cut -d: -f1); do
    "$BB" losetup -d "$l" 2>/dev/null || true
  done
  GMOD_LOOP=$(alloc_free_loop) || die "no free loop device for guest_mods.raw"
  "$BB" losetup -r "$GMOD_LOOP" "$STAGE/guest_mods.raw" || die "losetup -r guest_mods.raw failed"
  "$BB" mount -t ext4 -o ro "$GMOD_LOOP" "$GMOD_MNT" || { "$BB" losetup -d "$GMOD_LOOP" 2>/dev/null || true; die "mount ro guest_mods.raw failed"; }
  "$BB" mount --make-rprivate "$GMOD_MNT" 2>/dev/null || true
  _gmod_cnt=0
  for _rel in $(cd "$GMOD_MNT" && find system -type f 2>/dev/null | LC_ALL=C sort); do
    case "$_rel" in
      system/vendor/*) _dst="$ROOTFS/vendor/${_rel#system/vendor/}" ;;
      system/product/*) _dst="$ROOTFS/system/product/${_rel#system/product/}" ;;
      system/system_ext/*) _dst="$ROOTFS/system/system_ext/${_rel#system/system_ext/}" ;;
      system/*) _dst="$ROOTFS/system/${_rel#system/}" ;;
      *) continue ;;
    esac
    assert_inside_rootfs "$_dst"
    [ -e "$_dst" ] || { say "WARN: skip Guest module target (missing in rootfs): $_dst"; continue; }
    safe_bind --bind "$GMOD_MNT/$_rel" "$_dst" 1
    _gmod_cnt=$((_gmod_cnt + 1))
  done
  say "Mounted $_gmod_cnt stealth Guest module file(s) from $STAGE/guest_mods.raw (ro)"
else
  if [ -d "$GMOD_MNT" ] && awk -v p="$GMOD_MNT" '$5==p {f=1} END{exit !f}' /proc/self/mountinfo 2>/dev/null; then
    "$BB" mount --make-rprivate "$GMOD_MNT" 2>/dev/null || true
    "$BB" umount -l "$GMOD_MNT" 2>/dev/null || true
  fi
  for l in $("$BB" losetup -a 2>/dev/null | grep "honorlineage/guest_mods.raw" | cut -d: -f1); do
    "$BB" losetup -d "$l" 2>/dev/null || true
  done
fi

# 6. Prepare isolated guest /data tree, Honor IInstalld codes & SELinux labels
rm -rf "$GDATA/system/package_cache" 2>/dev/null || true
mkdir -p "$GDATA/apex/active" "$GDATA/dalvik-cache/arm64" "$GDATA/local/tmp" "$GDATA/local/hlbin" \
         "$GDATA/user/0" "$GDATA/user_de/0" "$GDATA/data" "$GDATA/app" \
         "$GDATA/system/users/0" "$GDATA/system_de/0/spblob" "$GDATA/system_ce/0" \
         "$GDATA/misc/user/0" "$GDATA/misc_de/0" "$GDATA/misc_ce/0" \
         "$GDATA/misc_ce/0/apexdata/com.android.wifi" "$GDATA/misc_de/0/apexdata/com.android.wifi" \
         "$GDATA/misc/bluedroid" "$GDATA/misc/bluetooth" "$GDATA/misc/adb" "$GDATA/misc/installd" \
         "$GDATA/nfc/param" "$GDATA/misc/nfc/logs" \
         "$GDATA/anr" "$GDATA/resource-cache" "$GDATA/media/0" "$GDATA/rollback" "$GDATA/incremental"
chown 0:0 "$GDATA/local/hlbin" "$GDATA/misc/installd" 2>/dev/null || true
chmod 0700 "$GDATA/local/hlbin" "$GDATA/misc/installd" 2>/dev/null || true
chcon u:object_r:system_data_file:s0 "$GDATA/local/hlbin" 2>/dev/null || true
chown -R 1027:1027 "$GDATA/nfc" "$GDATA/misc/nfc" 2>/dev/null || true
chmod -R 0770 "$GDATA/nfc" "$GDATA/misc/nfc" 2>/dev/null || true

# Stage zygote_exec & busybox inside root-only 0700 /data/local/hlbin/ (invisible to untrusted apps)
rm -f "$GDATA/zygote_exec" "$GDATA/busybox" 2>/dev/null || true
cp -f "$OUT/zygote_exec" "$GDATA/local/hlbin/zygote_exec"
chmod 0700 "$GDATA/local/hlbin/zygote_exec"
chown 0:0 "$GDATA/local/hlbin/zygote_exec" 2>/dev/null || true
chcon u:object_r:zygote_exec:s0 "$GDATA/local/hlbin/zygote_exec" 2>/dev/null || true

if [ -f "$OUT/susfs_ctl" ]; then
  cp -f "$OUT/susfs_ctl" "$GDATA/local/hlbin/susfs_ctl"
  chmod 0700 "$GDATA/local/hlbin/susfs_ctl"
  chown 0:0 "$GDATA/local/hlbin/susfs_ctl" 2>/dev/null || true
  chcon u:object_r:system_file:s0 "$GDATA/local/hlbin/susfs_ctl" 2>/dev/null || true
fi

cp -f "$BB" "$GDATA/local/hlbin/busybox" || die "copy busybox to $GDATA/local/hlbin/busybox failed"
chmod 0700 "$GDATA/local/hlbin/busybox"
chown 0:0 "$GDATA/local/hlbin/busybox" 2>/dev/null || true
chcon u:object_r:system_file:s0 "$GDATA/local/hlbin/busybox" 2>/dev/null || true

if [ -f "$RT/hl_charge.sh" ]; then
  cp -f "$RT/hl_charge.sh" "$GDATA/local/hlbin/hl_charge" || die "copy hl_charge to $GDATA/local/hlbin/hl_charge failed"
  chmod 0700 "$GDATA/local/hlbin/hl_charge"
  chown 0:0 "$GDATA/local/hlbin/hl_charge" 2>/dev/null || true
  chcon u:object_r:system_file:s0 "$GDATA/local/hlbin/hl_charge" 2>/dev/null || true
fi

# Stage Honor 400's verified IInstalld table for fail-closed OneOSInstalldProxy
cp -f "$OUT/host_installd_honor.txt" "$GDATA/system/oneos_installd_codes"
chmod 644 "$GDATA/system/oneos_installd_codes"
chown 1000:1000 "$GDATA/system/oneos_installd_codes" 2>/dev/null || true

# Stage per-package app storage helper & background sweeper (guest has no installd creating dirs)
cat > "$GDATA/local/tmp/ensure_app_storage.sh" <<'ENSUREAPP'
#!/system/bin/sh
SRC="/data/system/packages.list"
[ -f "$SRC" ] || exit 0
LOCK="/data/local/tmp/.ensure_app_storage.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  now=$(date +%s 2>/dev/null || echo 0)
  mtime=$(stat -c %Y "$LOCK" 2>/dev/null || echo "$now")
  if [ "$((now - mtime))" -gt 30 ]; then
    rmdir "$LOCK" 2>/dev/null || true
    mkdir "$LOCK" 2>/dev/null || exit 0
  else
    exit 0
  fi
fi
PREV="/data/local/tmp/.ensure_app_storage.prev"
TMP_CUR="/data/local/tmp/.ensure_app_storage.cur.$$"
LIST_FILE=""
cleanup() {
  rm -f "$TMP_CUR" "$LIST_FILE" 2>/dev/null || true
  rmdir "$LOCK" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

cp -f "$SRC" "$TMP_CUR" 2>/dev/null || exit 0
if [ -f "$PREV" ] && cmp -s "$TMP_CUR" "$PREV" 2>/dev/null; then
  exit 0
fi
if [ -f "$PREV" ]; then
  LIST_FILE="/data/local/tmp/.ensure_app_storage.diff.$$"
  awk 'NR==FNR{seen[$0]=1; next} !($0 in seen)' "$PREV" "$TMP_CUR" > "$LIST_FILE" 2>/dev/null || cp -f "$TMP_CUR" "$LIST_FILE"
else
  LIST_FILE="$TMP_CUR"
fi

created=0
realigned=0
while read -r pkg auid rest; do
  case "$auid" in ''|*[!0-9]*) continue ;; esac
  for spec in "/data/user/0/$pkg:0771" "/data/user_de/0/$pkg:0700"; do
    p=${spec%:*}; mode=${spec##*:}
    if [ -d "$p" ]; then
      cur=$(stat -c %u "$p" 2>/dev/null)
      if [ -n "$cur" ] && [ "$cur" != "$auid" ]; then
        chown -R "$auid:$auid" "$p" 2>/dev/null && realigned=$((realigned + 1))
        chmod -R go-w "$p" 2>/dev/null || true
        chcon u:object_r:app_data_file:s0 "$p" 2>/dev/null || true
      fi
    else
      if mkdir -p "$p" 2>/dev/null; then
        chown "$auid:$auid" "$p" 2>/dev/null || true
        chmod "$mode" "$p" 2>/dev/null || true
        chcon u:object_r:app_data_file:s0 "$p" 2>/dev/null || true
        created=$((created + 1))
      fi
    fi
  done
  for p in "/data/misc/profiles/cur/0/$pkg" "/data/misc/profiles/ref/0/$pkg"; do
    if [ ! -d "$p" ]; then
      mkdir -p "$p" 2>/dev/null && chown "$auid:$auid" "$p" 2>/dev/null && chmod 0771 "$p" 2>/dev/null && chcon u:object_r:user_profile_data_file:s0 "$p" 2>/dev/null || true
    else
      cur=$(stat -c %u "$p" 2>/dev/null)
      if [ -n "$cur" ] && [ "$cur" != "$auid" ]; then
        chown "$auid:$auid" "$p" 2>/dev/null || true
        chmod 0771 "$p" 2>/dev/null || true
        chcon u:object_r:user_profile_data_file:s0 "$p" 2>/dev/null || true
      fi
    fi
  done
  prof="/data/misc/profiles/cur/0/$pkg/primary.prof"
  if [ ! -f "$prof" ]; then
    : > "$prof" 2>/dev/null && chown "$auid:$auid" "$prof" 2>/dev/null && chmod 0600 "$prof" 2>/dev/null && chcon u:object_r:user_profile_data_file:s0 "$prof" 2>/dev/null || true
  else
    cur=$(stat -c %u "$prof" 2>/dev/null)
    if [ -n "$cur" ] && [ "$cur" != "$auid" ]; then
      chown "$auid:$auid" "$prof" 2>/dev/null && chmod 0600 "$prof" 2>/dev/null && chcon u:object_r:user_profile_data_file:s0 "$prof" 2>/dev/null || true
    fi
  fi
  for kind in data media obb; do
    p="/data/media/0/Android/$kind/$pkg"
    if [ ! -d "$p" ]; then
      mkdir -p "$p" 2>/dev/null && chown "$auid:1078" "$p" 2>/dev/null || true
    fi
  done
done < "$LIST_FILE"
mv -f "$TMP_CUR" "$PREV" 2>/dev/null || true
if [ "$created" -gt 0 ] || [ "$realigned" -gt 0 ]; then
  for root in /data/user/0 /data/user_de/0; do
    [ -d "$root" ] || continue
    find "$root" -type f \( -name '*.apk' -o -name '*.jar' -o -name '*.dex' \) ! -path '*/cache/main.jar' -perm -0200 -exec chmod a-w {} + 2>/dev/null || true
  done
  echo "[ensure_app_storage] created=$created realigned=$realigned"
fi
exit 0
ENSUREAPP

cat > "$GDATA/local/tmp/on_pkg_event.sh" <<'PKGEVENT'
#!/system/bin/sh
# inotifyd passes: $1=events $2=dir $3=filename
[ "${3:-}" = "packages.list" ] || exit 0
exec /system/bin/sh /data/local/tmp/ensure_app_storage.sh
PKGEVENT

cat > "$GDATA/local/tmp/app_storage_loop.sh" <<'APPLOOP'
#!/system/bin/sh
i=0
while [ $i -lt 60 ] && [ ! -f /data/system/packages.list ]; do
  sleep 1
  i=$((i + 1))
done
/system/bin/sh /data/local/tmp/ensure_app_storage.sh
last_sig=$(stat -c '%Y:%s' /data/system/packages.list 2>/dev/null || echo "")
ov_done=0
while [ "$ov_done" = "0" ]; do
  if timeout 5 /system/bin/cmd overlay list >/dev/null 2>&1; then
    timeout 5 /system/bin/cmd overlay enable me.phh.treble.overlay.navbar 2>/dev/null || true
    timeout 5 /system/bin/cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.gestural 2>/dev/null || true
    timeout 5 /system/bin/settings put secure navigation_mode 2 2>/dev/null || true
    timeout 5 /system/bin/settings put global adb_enabled 1 2>/dev/null || true
    timeout 5 /system/bin/settings delete system min_refresh_rate 2>/dev/null || true
    timeout 5 /system/bin/settings put system peak_refresh_rate 120.0 2>/dev/null || true
    for mpkg in com.google.android.gms com.android.vending; do
      if timeout 5 /system/bin/pm path "$mpkg" >/dev/null 2>&1; then
        timeout 5 /system/bin/pm grant "$mpkg" android.permission.POST_NOTIFICATIONS 2>/dev/null || true
      fi
    done
    cur_pnm=$(timeout 5 /system/bin/settings get global preferred_network_mode 2>/dev/null || echo "")
    case "$cur_pnm" in
      ""|null|*65*)
        timeout 5 /system/bin/settings put global preferred_network_mode "33,33" 2>/dev/null || true
        timeout 5 /system/bin/settings put global preferred_network_mode1 33 2>/dev/null || true
        ;;
    esac
    ov_done=1
    echo "[app_storage_loop] navbar overlay, gesture nav & 120Hz Smooth Display configured"
    break
  fi
  sleep 2
  cur_sig=$(stat -c '%Y:%s' /data/system/packages.list 2>/dev/null || echo "")
  if [ -n "$cur_sig" ] && [ "$cur_sig" != "$last_sig" ]; then
    last_sig="$cur_sig"
    /system/bin/sh /data/local/tmp/ensure_app_storage.sh
  fi
done
# Async Telephony 5G/NR allowed-network-types sync once Phone service registers
(
  t=0
  while [ $t -lt 20 ]; do
    any_ok=0
    for slot in 0 1; do
      cur_allowed=$(timeout 5 /system/bin/cmd phone get-allowed-network-types-for-users -s "$slot" 2>/dev/null || echo "")
      case "$cur_allowed" in
        *"No valid subscription"*|"") continue ;;
        *NR*) any_ok=1; continue ;;
        *)
          if timeout 5 /system/bin/cmd phone set-allowed-network-types-for-users -s "$slot" 11001111101111111111 >/dev/null 2>&1; then
            echo "[app_storage_loop] slot $slot set allowed network types NR|LTE|CDMA|EVDO|GSM|WCDMA"
            any_ok=1
          fi
          ;;
      esac
    done
    [ "$any_ok" = "1" ] && exit 0
    sleep 2
    t=$((t + 1))
  done
) </dev/null >/dev/null 2>&1 &
/system/bin/sh /data/local/tmp/ensure_app_storage.sh
if [ -x /system/bin/inotifyd ]; then
  exec /system/bin/inotifyd /data/local/tmp/on_pkg_event.sh /data/system:wny
fi
while true; do
  sleep 30
  cur_sig=$(stat -c '%Y:%s' /data/system/packages.list 2>/dev/null || echo "")
  if [ -n "$cur_sig" ] && [ "$cur_sig" != "$last_sig" ]; then
    last_sig="$cur_sig"
    /system/bin/sh /data/local/tmp/ensure_app_storage.sh
  fi
done
APPLOOP
chmod 755 "$GDATA/local/tmp/ensure_app_storage.sh" "$GDATA/local/tmp/on_pkg_event.sh" "$GDATA/local/tmp/app_storage_loop.sh"

if [ -f /data/misc/adb/adb_keys ]; then
  cp -f /data/misc/adb/adb_keys "$GDATA/misc/adb/adb_keys"
  chmod 640 "$GDATA/misc/adb/adb_keys"
fi

if [ ! -f "$GDATA/system/packages.xml" ]; then
  for pkg in com.android.providers.settings \
             com.android.providers.telephony \
             com.android.phone \
             com.android.systemui \
             com.android.settings \
             com.android.launcher3 \
             com.android.inputmethod.latin \
             com.android.providers.media \
             com.android.providers.contacts \
             com.android.providers.downloads \
             com.google.android.cellbroadcastreceiver \
             com.android.cellbroadcastreceiver \
             com.google.android.networkstack \
             com.google.android.captiveportallogin \
             org.lineageos.setupwizard \
             org.lineageos.lineagesettings \
             org.lineageos.trebuchet; do
    mkdir -p "$GDATA/user/0/$pkg/databases" "$GDATA/user/0/$pkg/shared_prefs" "$GDATA/user/0/$pkg/files" \
             "$GDATA/user_de/0/$pkg/databases" "$GDATA/user_de/0/$pkg/shared_prefs" "$GDATA/user_de/0/$pkg/files"
  done

  chmod -R 777 "$GDATA/user" "$GDATA/user_de" "$GDATA/misc" "$GDATA/misc_de" "$GDATA/misc_ce" \
               "$GDATA/system" "$GDATA/system_de" "$GDATA/system_ce" "$GDATA/anr" "$GDATA/data" 2>/dev/null || true
  chown -R 1000:1000 "$GDATA/resource-cache" "$GDATA/system" "$GDATA/system_de" "$GDATA/system_ce" \
                     "$GDATA/user" "$GDATA/user_de" "$GDATA/misc" "$GDATA/misc_de" "$GDATA/misc_ce" 2>/dev/null || true
  chcon -R u:object_r:system_data_file:s0 "$GDATA/resource-cache" "$GDATA/system" "$GDATA/system_de" \
        "$GDATA/system_ce" "$GDATA/user" "$GDATA/user_de" "$GDATA/misc" "$GDATA/misc_de" \
        "$GDATA/misc_ce" "$GDATA/anr" "$GDATA/data" 2>/dev/null || true
  chcon -R u:object_r:app_data_file:s0 "$GDATA/user/0"/* "$GDATA/user_de/0"/* 2>/dev/null || true
fi
# Re-assert strict ownership/modes on NFC, installd, and adb_keys after clean-data initialization
chown 0:0 "$GDATA/misc/installd" 2>/dev/null || true
chmod 0700 "$GDATA/misc/installd" 2>/dev/null || true
chown -R 1027:1027 "$GDATA/nfc" "$GDATA/misc/nfc" 2>/dev/null || true
chmod -R 0770 "$GDATA/nfc" "$GDATA/misc/nfc" 2>/dev/null || true
if [ -f "$GDATA/misc/adb/adb_keys" ]; then
  chown 1000:2000 "$GDATA/misc/adb/adb_keys" 2>/dev/null || true
  chmod 0640 "$GDATA/misc/adb/adb_keys" 2>/dev/null || true
  chcon u:object_r:adb_keys_file:s0 "$GDATA/misc/adb/adb_keys" 2>/dev/null || true
fi

mkdir -p "$GDATA/app" "$GDATA/app-private" "$GDATA/app-staging" \
         "$GDATA/vendor_de/0/fpdata" "$GDATA/misc/audioserver"
chown 1000:1000 "$GDATA" "$GDATA/app" "$GDATA/app-private" "$GDATA/app-staging" \
                "$GDATA/vendor_de/0" "$GDATA/vendor_de/0/fpdata" 2>/dev/null || true
chmod 0771 "$GDATA" "$GDATA/app" "$GDATA/app-private" "$GDATA/vendor_de/0" 2>/dev/null || true
chmod 0751 "$GDATA/app-staging" 2>/dev/null || true
chmod 0700 "$GDATA/vendor_de/0/fpdata" 2>/dev/null || true
chcon u:object_r:apk_data_file:s0 "$GDATA/app" "$GDATA/app-private" "$GDATA/app-staging" 2>/dev/null || true
# Isolated throwaway uid 90 fingerprint DB dir (Host User 0 /data/vendor_de/0/fpdata untouched)
mkdir -p /data/vendor_de/90/fpdata
chown 1000:1000 /data/vendor_de/90 /data/vendor_de/90/fpdata 2>/dev/null || true
chmod 0771 /data/vendor_de/90 2>/dev/null || true
chmod 0700 /data/vendor_de/90/fpdata 2>/dev/null || true
chcon u:object_r:vendor_data_file:s0 /data/vendor_de/90 2>/dev/null || true
chcon u:object_r:fingerprint_vendor_data_file:s0 /data/vendor_de/90/fpdata 2>/dev/null || true
# Enable HonorGuestFp (throwaway UID 90 Gatekeeper + Honor HIDL gid=90 + LHBM bridge)
touch "$GDATA/system/oneos_guest_fp_own"
chown 1000:1000 "$GDATA/system/oneos_guest_fp_own" 2>/dev/null || true
chmod 0600 "$GDATA/system/oneos_guest_fp_own" 2>/dev/null || true
chcon u:object_r:system_data_file:s0 "$GDATA/system/oneos_guest_fp_own" 2>/dev/null || true
chown 1041:1005 "$GDATA/misc/audioserver" 2>/dev/null || true
chmod 0700 "$GDATA/misc/audioserver" 2>/dev/null || true

chmod 771 "$GDATA/resource-cache" 2>/dev/null || true
chown 1000:1000 "$GDATA/resource-cache" 2>/dev/null || true
chcon -R u:object_r:resourcecache_data_file:s0 "$GDATA/resource-cache" 2>/dev/null || true
chcon u:object_r:media_userdir_file:s0 "$GDATA/media" 2>/dev/null || true
chcon -R u:object_r:media_rw_data_file:s0 "$GDATA/media/0" 2>/dev/null || true
chcon u:object_r:user_profile_root_file:s0 "$GDATA/misc/profiles/cur" "$GDATA/misc/profiles/ref" 2>/dev/null || true
chcon -R u:object_r:user_profile_data_file:s0 "$GDATA/misc/profiles/cur/0" "$GDATA/misc/profiles/ref/0" 2>/dev/null || true
chown -R 1002:1002 "$GDATA/misc/bluedroid" "$GDATA/misc/bluetooth" 2>/dev/null || true
chmod 770 "$GDATA/misc/bluedroid" "$GDATA/misc/bluetooth" 2>/dev/null || true

# Sync newer Bluetooth LinkKeys one-way (Host RO -> Guest) for shared controller MAC
HOST_BT_CONF=/data/misc/bluedroid/bt_config.conf
GUEST_BT_CONF="$GDATA/misc/bluedroid/bt_config.conf"
if [ -r "$HOST_BT_CONF" ] && [ -f "$GUEST_BT_CONF" ]; then
  if "$BB" awk '
    function flush_sec(  i, l, do_sync) {
      if (n == 0) return
      do_sync = (cur_sec != "" && (cur_sec in h_lk) && (h_ts[cur_sec] + 0 > g_ts + 0))
      if (do_sync) updated++
      for (i = 1; i <= n; i++) {
        l = buf[i]
        if (do_sync) {
          if (l ~ /^Timestamp = /) l = "Timestamp = " h_ts[cur_sec]
          else if (l ~ /^LinkKey = /) l = "LinkKey = " h_lk[cur_sec]
          else if (l ~ /^LinkKeyType = / && (cur_sec in h_lkt)) l = "LinkKeyType = " h_lkt[cur_sec]
        }
        print l > out_file
      }
      n = 0; g_ts = 0
    }
    NR == FNR {
      sub(/\r$/, "")
      if ($0 ~ /^\[[0-9a-fA-F:]+\]$/) { hs = $0; next }
      if ($0 ~ /^\[/) { hs = ""; next }
      if (hs != "") {
        if ($0 ~ /^Timestamp = /) h_ts[hs] = substr($0, 13)
        else if ($0 ~ /^LinkKey = /) h_lk[hs] = substr($0, 11)
        else if ($0 ~ /^LinkKeyType = /) h_lkt[hs] = substr($0, 15)
      }
      next
    }
    {
      sub(/\r$/, "")
      if ($0 ~ /^\[/) {
        flush_sec()
        cur_sec = ($0 ~ /^\[[0-9a-fA-F:]+\]$/) ? $0 : ""
      } else if (cur_sec != "" && $0 ~ /^Timestamp = /) {
        g_ts = substr($0, 13)
      }
      buf[++n] = $0
    }
    END {
      flush_sec()
      exit (updated > 0 ? 0 : 10)
    }
  ' out_file="${GUEST_BT_CONF}.tmp" "$HOST_BT_CONF" "$GUEST_BT_CONF"; then
    if [ -s "${GUEST_BT_CONF}.tmp" ] && grep -q '^\[Adapter\]' "${GUEST_BT_CONF}.tmp"; then
      mv -f "${GUEST_BT_CONF}.tmp" "$GUEST_BT_CONF"
      chown 1002:1002 "$GUEST_BT_CONF" 2>/dev/null || true
      chmod 0660 "$GUEST_BT_CONF" 2>/dev/null || true
      say "Synced newer host Bluetooth LinkKeys into guest bt_config.conf"
    else
      rm -f "${GUEST_BT_CONF}.tmp"
    fi
  else
    rm -f "${GUEST_BT_CONF}.tmp"
  fi
fi

mkdir -p "$GDATA/misc/apexdata/com.android.art/dalvik-cache/arm64" \
         "$GDATA/misc/apexdata/com.android.tethering/netstats" \
         "$GDATA/misc/apexdata/com.android.permission" \
         "$GDATA/misc/apexdata/com.android.wifi"
chown 0:0 "$GDATA/misc/apexdata" 2>/dev/null || true
chmod 0711 "$GDATA/misc/apexdata" 2>/dev/null || true
chown 0:1000 "$GDATA/misc/apexdata/com.android.art" "$GDATA/misc/apexdata/com.android.art/dalvik-cache" "$GDATA/misc/apexdata/com.android.art/dalvik-cache/arm64" 2>/dev/null || true
chmod 0771 "$GDATA/misc/apexdata/com.android.art" 2>/dev/null || true
chmod 0755 "$GDATA/misc/apexdata/com.android.art/dalvik-cache" "$GDATA/misc/apexdata/com.android.art/dalvik-cache/arm64" 2>/dev/null || true
chcon u:object_r:apex_module_data_file:s0 "$GDATA/misc/apexdata" 2>/dev/null || true
chcon -R u:object_r:apex_art_data_file:s0 "$GDATA/misc/apexdata/com.android.art" 2>/dev/null || true
chown -R 1000:1000 "$GDATA/misc/apexdata/com.android.tethering" \
                   "$GDATA/misc/apexdata/com.android.permission" \
                   "$GDATA/misc/apexdata/com.android.wifi" 2>/dev/null || true
chmod 0700 "$GDATA/misc/apexdata/com.android.tethering" \
           "$GDATA/misc/apexdata/com.android.tethering/netstats" \
           "$GDATA/misc/apexdata/com.android.permission" \
           "$GDATA/misc/apexdata/com.android.wifi" 2>/dev/null || true
chcon -R u:object_r:system_data_file:s0 \
         "$GDATA/misc/apexdata/com.android.tethering" \
         "$GDATA/misc/apexdata/com.android.permission" \
         "$GDATA/misc/apexdata/com.android.wifi" 2>/dev/null || true

chcon u:object_r:zygote_exec:s0 "$GDATA/local/hlbin/zygote_exec" 2>/dev/null || true
[ -f "$GDATA/local/hlbin/susfs_ctl" ] && chcon u:object_r:system_file:s0 "$GDATA/local/hlbin/susfs_ctl" 2>/dev/null || true
chcon u:object_r:system_file:s0 "$GDATA/local/hlbin/busybox" 2>/dev/null || true
[ -f "$GDATA/local/hlbin/hl_charge" ] && chcon u:object_r:system_file:s0 "$GDATA/local/hlbin/hl_charge" 2>/dev/null || true
chown 2000:2000 "$GDATA/local/tmp" 2>/dev/null || true
chmod 0771 "$GDATA/local/tmp" 2>/dev/null || true
chcon u:object_r:shell_data_file:s0 "$GDATA/local/tmp" 2>/dev/null || true
chcon u:object_r:system_data_file:s0 "$GDATA/system/oneos_installd_codes" 2>/dev/null || true
chcon u:object_r:anr_data_file:s0 "$GDATA/anr" 2>/dev/null || true
chcon -R u:object_r:apex_data_file:s0 "$GDATA/apex" 2>/dev/null || true
chcon -R u:object_r:dalvikcache_data_file:s0 "$GDATA/dalvik-cache" 2>/dev/null || true
chcon u:object_r:apk_data_file:s0 "$GDATA/incremental" 2>/dev/null || true
chcon -R u:object_r:adb_keys_file:s0 "$GDATA/misc/adb" 2>/dev/null || true
chcon -R u:object_r:bluetooth_data_file:s0 "$GDATA/misc/bluedroid" "$GDATA/misc/bluetooth" 2>/dev/null || true
chcon -R u:object_r:misc_user_data_file:s0 "$GDATA/misc/user" 2>/dev/null || true
[ -d "$GDATA/misc/wifi" ] && chcon -R u:object_r:wifi_data_file:s0 "$GDATA/misc/wifi" 2>/dev/null || true
chcon u:object_r:system_userdir_file:s0 "$GDATA/misc_ce" "$GDATA/misc_de" "$GDATA/system_ce" "$GDATA/system_de" "$GDATA/user" "$GDATA/user_de" 2>/dev/null || true
chcon u:object_r:apex_module_data_file:s0 "$GDATA/misc_ce/0/apexdata" "$GDATA/misc_de/0/apexdata" 2>/dev/null || true
chcon -R u:object_r:apex_system_server_data_file:s0 "$GDATA/misc_ce/0/apexdata/com.android.wifi" "$GDATA/misc_de/0/apexdata/com.android.wifi" 2>/dev/null || true
chcon -R u:object_r:nfc_data_file:s0 "$GDATA/nfc" 2>/dev/null || true
for p in com.google.android.networkstack com.google.android.networkstack.tethering com.google.android.cellbroadcastservice; do
  [ -d "$GDATA/user/0/$p" ] && chcon -R u:object_r:radio_data_file:s0 "$GDATA/user/0/$p" 2>/dev/null || true
  [ -d "$GDATA/user_de/0/$p" ] && chcon -R u:object_r:radio_data_file:s0 "$GDATA/user_de/0/$p" 2>/dev/null || true
done

# Pre-seed sensible official microG defaults on first setup ONLY (never overwrite existing user prefs)
if [ "$HL_GMS_MODE" = "microg" ] && [ -s "$STAGE/microg/GmsCore.apk" ] && \
   [ ! -f "$GDATA/user/0/com.google.android.gms/shared_prefs/com.google.android.gms_preferences.xml" ]; then
  mkdir -p "$GDATA/user/0/com.google.android.gms/shared_prefs"
  cat > "$GDATA/user/0/com.google.android.gms/shared_prefs/com.google.android.gms_preferences.xml" <<'MICROGPREFS'
<?xml version='1.0' encoding='utf-8' standalone='yes' ?>
<map>
    <boolean name="auth_manager_visible" value="true" />
    <boolean name="auth_two_step_verification" value="true" />
    <boolean name="checkin_enable_service" value="true" />
    <boolean name="gcm_enable_mcs_service" value="true" />
    <string name="location_online_source">positon</string>
    <boolean name="location_wifi_mls" value="true" />
    <boolean name="location_wifi_moving" value="true" />
    <boolean name="location_cell_mls" value="true" />
    <boolean name="location_geocoder_nominatim" value="true" />
    <boolean name="droidguard_enabled" value="true" />
    <boolean name="droidguard_block_hw_attestation" value="false" />
    <boolean name="safetynet_enabled" value="true" />
</map>
MICROGPREFS
  chmod 0771 "$GDATA/user/0/com.google.android.gms" "$GDATA/user/0/com.google.android.gms/shared_prefs" 2>/dev/null || true
  chmod 0660 "$GDATA/user/0/com.google.android.gms/shared_prefs/com.google.android.gms_preferences.xml" 2>/dev/null || true
  chcon -R u:object_r:app_data_file:s0 "$GDATA/user/0/com.google.android.gms" 2>/dev/null || true
  say "Pre-seeded microG default preferences (non-destructive)"
fi

# Isolated guest /metadata (never touch host /metadata!)
GMETA="$STAGE/guest_metadata"
mkdir -p "$GMETA/aconfig/flags" "$GMETA/aconfig/maps" "$GMETA/aconfig/boot"
chown -R 1000:1000 "$GMETA" 2>/dev/null || true
safe_bind --bind "$GMETA" "$ROOTFS/metadata" 0
safe_bind --bind "$GDATA" "$ROOTFS/data"     0
# Expose host /data/apex READ-ONLY so updated Mainline APEX paths in apex-info-list.xml resolve safely
[ -d /data/apex ] && safe_bind --bind /data/apex "$ROOTFS/data/apex" 1

# 7. Final host-mount integrity assertion
HOST_MOUNTS_AFTER=$(host_mounts_sig)
if [ "$HOST_MOUNTS_BEFORE" != "$HOST_MOUNTS_AFTER" ]; then
  die "SAFETY ABORT: host partition mount table changed during prepare!"
fi

say "prepare.sh completed cleanly."
