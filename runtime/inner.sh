#!/system/bin/sh
# honorlineage inner.sh — Runs inside isolated mount namespace (unshare -m),
# pivots root into LineageOS GSI ext4 image, and launches guest daemons + zygote64.
set -u

STAGE="${HL_STAGE:-/data/local/tmp/honorlineage}"
ROOTFS="$STAGE/rootfs"
BB="${BB:-/data/adb/ksu/bin/busybox}"
[ -x "$BB" ] || BB=$(command -v busybox 2>/dev/null || echo busybox)

_ns_self=$(readlink /proc/self/ns/mnt 2>/dev/null || true)
_ns_init=$(readlink /proc/1/ns/mnt 2>/dev/null || true)
if [ -n "$_ns_self" ] && [ -n "$_ns_init" ] && [ "$_ns_self" = "$_ns_init" ]; then
  echo "[inner] FATAL: refusing to run in Host PID 1 mount namespace (use switch.sh / unshare -m)" >&2
  exit 1
fi

echo "[inner] Pivoting root to $ROOTFS..."
cd "$ROOTFS" || exit 1
"$BB" mount --make-rprivate /
if ! "$BB" pivot_root . postinstall; then
  "$BB" mount --bind . .
  "$BB" pivot_root . postinstall || { echo "[inner] FATAL: pivot_root failed"; exit 1; }
fi
# After pivot_root, /data is guest /data; switch BB to staged /data/local/hlbin/busybox
cd / || true
BB=/data/local/hlbin/busybox
[ -x "$BB" ] || BB=$(command -v busybox 2>/dev/null || echo busybox)
"$BB" umount -l /postinstall 2>/dev/null || true
"$BB" mount -t proc proc /proc
# Remount any long-path /system bind mounts RO now that pivot_root shortened mount paths (avoids BusyBox 512B /proc/mounts truncation)
for _rwm in $(awk '$5 ~ /^\/(system|vendor|product|odm|system_ext)(\/|$)/ && $6 ~ /(^|,)rw(,|$)/ {print $5}' /proc/self/mountinfo 2>/dev/null); do
  "$BB" mount -o remount,ro,bind "$_rwm" 2>/dev/null || true
done
unset LD_PRELOAD LD_LIBRARY_PATH PREFIX TERMUX_VERSION TERMUX_APK_RELEASE TERMUX_APP_PID TERMUX_IS_DEBUGGABLE_BUILD TERMUX_MAIN_PACKAGE_FORMAT
export PATH=/product/bin:/apex/com.android.runtime/bin:/apex/com.android.art/bin:/apex/com.android.virt/bin:/system_ext/bin:/system/bin:/system/xbin:/odm/bin:/vendor/bin:/vendor/xbin
export HOME=/
export SHELL=/system/bin/sh
export TMPDIR=/data/local/tmp
export ANDROID_BOOTLOGO=1
export ANDROID_ROOT=/system
export ANDROID_ASSETS=/system/app
export ANDROID_DATA=/data
export ANDROID_STORAGE=/storage
export ANDROID_ART_ROOT=/apex/com.android.art
export ANDROID_I18N_ROOT=/apex/com.android.i18n
export ANDROID_TZDATA_ROOT=/apex/com.android.tzdata
export EXTERNAL_STORAGE=/sdcard
export ASEC_MOUNTPOINT=/mnt/asec
export CUST_POLICY_DIRS="/system:/vendor:/odm:/product_h:/cust:/version:/preas"

# WALT uclamp tuning for fluid app switching without sacrificing idle battery
echo 15 > /dev/cpuctl/top-app/cpu.uclamp.min 2>/dev/null || true
echo 1  > /dev/cpuctl/top-app/cpu.uclamp.latency_sensitive 2>/dev/null || true
echo 1  > /dev/cpuctl/foreground/cpu.uclamp.latency_sensitive 2>/dev/null || true
echo 50 > /dev/cpuctl/background/cpu.uclamp.max 2>/dev/null || true
echo 60 > /dev/cpuctl/system-background/cpu.uclamp.max 2>/dev/null || true

# Ensure Honor 400 hardware double-tap wake gesture is enabled (0x0001 = double-tap only; single-tap off)
if [ -w /sys/touchscreen/easy_wakeup_gesture ]; then
  _ewg=$(cat /sys/touchscreen/easy_wakeup_gesture 2>/dev/null || true)
  case "$_ewg" in
    0x0001|0x1|1) ;;
    *) echo 1 > /sys/touchscreen/easy_wakeup_gesture 2>/dev/null || true ;;
  esac
fi
# Enable screen-off optical UDFPS zone monitoring in Honor 400 touch IC (pairs with key 705 WAKEUP)
if [ -w /sys/touchscreen/udfp_enable ]; then
  echo 1 > /sys/touchscreen/udfp_enable 2>/dev/null || true
fi

# 1. /data_mirror & emulated storage propagation (same layout as AOSP init.rc)
"$BB" mount --bind /data/user/0 /data/data 2>/dev/null || true
"$BB" mount -t tmpfs tmpfs /data_mirror 2>/dev/null || true
mkdir -p /data_mirror/data_de/null/0 /data_mirror/data_ce/null/0 \
         /data_mirror/cur_profiles /data_mirror/ref_profiles
chmod -R 777 /data_mirror 2>/dev/null || true
"$BB" mount --bind /data/user_de/0 /data_mirror/data_de/null/0 2>/dev/null || true
"$BB" mount --bind /data/user/0    /data_mirror/data_ce/null/0 2>/dev/null || true
mkdir -p /data/misc/profiles/cur /data/misc/profiles/ref
"$BB" mount --bind /data/misc/profiles/cur /data_mirror/cur_profiles 2>/dev/null || true
"$BB" mount --bind /data/misc/profiles/ref /data_mirror/ref_profiles 2>/dev/null || true

mkdir -p /data/media/0/Android /data/media/0/Download /data/media/0/DCIM /data/media/0/Pictures /data/media/0/Documents /data/media/0/Movies/Recordings
chown -R 1023:1023 /data/media 2>/dev/null || true
chmod -R 777 /data/media 2>/dev/null || true
chcon u:object_r:media_userdir_file:s0 /data/media 2>/dev/null || true
chcon -R u:object_r:media_rw_data_file:s0 /data/media/0 2>/dev/null || true
"$BB" mount -t tmpfs tmpfs /storage 2>/dev/null || true
mkdir -p /storage/emulated/0
"$BB" mount --bind /data/media/0 /storage/emulated/0 2>/dev/null || true

mkdir -p /mnt/user/0
"$BB" mount -t tmpfs tmpfs /mnt/user/0 2>/dev/null || true
mkdir -p /mnt/user/0/emulated
"$BB" mount --bind /data/media/0 /mnt/user/0/emulated 2>/dev/null || true
if "$BB" mount --make-shared /mnt 2>/dev/null; then
  for d in installer androidwritable; do
    mkdir -p "/mnt/$d"
    "$BB" mount --bind /mnt/user "/mnt/$d" 2>/dev/null && "$BB" mount --make-slave "/mnt/$d" 2>/dev/null || true
  done
fi

# 2. aconfig feature flags in isolated /metadata
if [ -x /system/bin/aconfigd-system ]; then
  timeout 30 /system/bin/aconfigd-system platform-init >/data/aconfigd.log 2>&1 || true
  chown -R 1000:1000 /metadata/aconfig 2>/dev/null || true
fi

# 3. Start guest core native daemons (gvld, surfaceflinger, bootanimation, wificond, idmap2d)
tune_surfaceflinger() {
  local pid="${1:-$SF_PID}"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null || pid=$(pidof surfaceflinger 2>/dev/null | awk '{print $1}')
  [ -n "$pid" ] || return 0
  for tid in /proc/"$pid"/task/*; do
    tid=${tid##*/}
    [ -n "$tid" ] || continue
    echo "$tid" > /dev/cpuset/top-app/tasks 2>/dev/null || true
    echo "$tid" > /dev/cpuctl/top-app/tasks 2>/dev/null || true
  done
  chrt -f -p "$pid" 2 2>/dev/null || true
}
echo "[inner] Starting guest surfaceflinger..."
/system/bin/surfaceflinger >/dev/null 2>&1 &
SF_PID=$!
sleep 1
tune_surfaceflinger "$SF_PID"

echo "[inner] Starting guest bootanimation..."
setprop service.bootanim.exit 0 2>/dev/null || true
setprop ctl.stop bootanim 2>/dev/null || true
/system/bin/bootanimation >/data/anim.log 2>&1 &
BOOTANIM_PID=$!
(
  i=0
  while [ $i -lt 90 ]; do
    [ "$(getprop service.bootanim.exit 2>/dev/null)" = "1" ] && break
    [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && break
    kill -0 "$BOOTANIM_PID" 2>/dev/null || break
    sleep 1
    i=$((i + 1))
  done
  sleep 1
  kill -9 "$BOOTANIM_PID" 2>/dev/null || true
  setprop ctl.stop bootanim 2>/dev/null || true
) </dev/null >/dev/null 2>&1 &

echo "[inner] Starting guest vold (gvld)..."
/system/bin/vold \
  --blkid_context=u:r:blkid:s0 \
  --blkid_untrusted_context=u:r:blkid_untrusted:s0 \
  --fsck_context=u:r:fsck:s0 \
  --fsck_untrusted_context=u:r:fsck_untrusted:s0 >/data/vold.log 2>&1 &
sleep 1

if [ -x /system/bin/installd ]; then
  echo "[inner] Starting guest installd (hlinstld)..."
  mkdir -p /data/misc/installd && chown 0:0 /data/misc/installd && chmod 0700 /data/misc/installd 2>/dev/null || true
  /system/bin/installd >/data/installd.log 2>&1 &
  HLINST_PID=$!
  _hlinst_ok=0
  i=0
  while [ $i -lt 50 ]; do
    p=$(dumpsys --pid hlinstld 2>/dev/null | tr -dc 0-9)
    if [ -n "$p" ] && [ "$p" = "$HLINST_PID" ]; then
      echo "[inner] hlinstld ready pid=$p"
      _hlinst_ok=1
      break
    fi
    sleep 0.1
    i=$((i + 1))
  done
  if [ "$_hlinst_ok" != "1" ]; then
    echo "[inner] FATAL: hlinstld failed to register within 5s (pid=$HLINST_PID)"
    exit 1
  fi
fi

echo "[inner] Starting guest wificond & idmap2d..."
/system/bin/wificond >/data/wificond.log 2>&1 &
/system/bin/idmap2d  >/data/idmap2d.log  2>&1 &

if [ -f /data/guest_audio.flag ] && [ -x /system/bin/audioserver ]; then
  echo "[inner] Starting guest audioserver..."
  /system/bin/audioserver >/data/audioserver.log 2>&1 &
  AS_PID=$!
  (
    i=0
    while [ $i -lt 60 ]; do
      p=$(dumpsys --pid media.audio_policy 2>/dev/null | tr -dc 0-9)
      if [ "$p" = "$AS_PID" ]; then
        # Place audioserver in foreground cpuset/blkio and grant RT FIFO to FastMixer/FastCapture threads
        echo "$AS_PID" > /dev/cpuset/foreground/tasks 2>/dev/null || true
        echo "$AS_PID" > /dev/blkio/foreground/tasks 2>/dev/null || true
        ionice -c 1 -n 4 -p "$AS_PID" 2>/dev/null || true
        sleep 1
        _rt_applied=""
        for _tdir in /proc/"$AS_PID"/task/*; do
          [ -r "$_tdir/comm" ] || continue
          _tname=$(cat "$_tdir/comm" 2>/dev/null)
          case "$_tname" in
            FastMixer|FastCapture)
              _tid=$(basename "$_tdir")
              if chrt -f -p "$_tid" 3 2>/dev/null; then
                _rt_applied="${_rt_applied} ${_tname}(${_tid})"
              fi
              ;;
          esac
        done
        echo "[inner] audioserver pid=$AS_PID cgroup=foreground ionice=rt:4 rt_fifo3:${_rt_applied:- none}" >> /data/audioserver.log
        exit 0
      fi
      sleep 1
      i=$((i + 1))
    done
    echo "[inner] WARN: guest audioserver failed to register media.audio_policy in 60s; falling back to host" >> /data/audioserver.log
    kill -9 "$AS_PID" 2>/dev/null || true
    rm -f /data/guest_audio.flag
    setprop ctl.start audioserver 2>/dev/null || true
  ) </dev/null >/dev/null 2>&1 &
fi

if [ -f /data/guest_camera.flag ] && [ -x /system/bin/cameraserver ]; then
  echo "[inner] Starting guest cameraserver..."
  /system/bin/cameraserver >/data/cameraserver.log 2>&1 &
  CS_PID=$!
  (
    i=0
    while [ $i -lt 45 ]; do
      p=$(dumpsys --pid media.camera 2>/dev/null | tr -dc 0-9)
      [ "$p" = "$CS_PID" ] && exit 0
      sleep 1
      i=$((i + 1))
    done
    echo "[inner] WARN: guest cameraserver failed to register media.camera in 45s; falling back to host" >> /data/cameraserver.log
    kill -9 "$CS_PID" 2>/dev/null || true
    rm -f /data/guest_camera.flag
    setprop ctl.start cameraserver 2>/dev/null || true
  ) </dev/null >/dev/null 2>&1 &
fi

if [ -f /data/guest_media.flag ] && [ -x /system/bin/mediaserver64 ]; then
  echo "[inner] Starting guest mediaserver64..."
  /system/bin/mediaserver64 >/data/mediaserver.log 2>&1 &
  MS_PID=$!
  (
    i=0
    while [ $i -lt 45 ]; do
      p=$(dumpsys --pid media.player 2>/dev/null | tr -dc 0-9)
      [ "$p" = "$MS_PID" ] && exit 0
      sleep 1
      i=$((i + 1))
    done
    echo "[inner] WARN: guest mediaserver64 failed to register media.player in 45s; falling back to host" >> /data/mediaserver.log
    kill -9 "$MS_PID" 2>/dev/null || true
    rm -f /data/guest_media.flag
    setprop ctl.start media 2>/dev/null || true
  ) </dev/null >/dev/null 2>&1 &
fi
sleep 1

# 4. Derive guest BOOTCLASSPATH / SYSTEMSERVERCLASSPATH dynamically
if [ -x /apex/com.android.sdkext/bin/derive_classpath ]; then
  /apex/com.android.sdkext/bin/derive_classpath /data/local/tmp/classpath.rc 2>/dev/null || true
  if [ -s /data/local/tmp/classpath.rc ]; then
    while read -r kw var val; do
      [ "$kw" = "export" ] && [ -n "$var" ] && export "$var=$val"
    done < /data/local/tmp/classpath.rc
  fi
fi

# Fallback: parse /init.environ.rc if BOOTCLASSPATH is still empty
if [ -z "${BOOTCLASSPATH:-}" ] && [ -f /init.environ.rc ]; then
  while read -r kw var val; do
    [ "$kw" = "export" ] && [ -n "$var" ] && export "$var=$val"
  done < /init.environ.rc
fi

echo "[inner] BOOTCLASSPATH length=${#BOOTCLASSPATH} SYSTEMSERVERCLASSPATH length=${#SYSTEMSERVERCLASSPATH}"
if [ -x /apex/com.android.art/bin/artd ]; then
  echo "[inner] Starting supervised guest artd (with guest classpath)..."
  (
    trap 'exit 0' TERM INT
    while true; do
      /apex/com.android.art/bin/artd >>/data/artd.log 2>&1
      rc=$?
      [ "$rc" -eq 143 ] || [ "$rc" -eq 137 ] && exit 0
      echo "[artd-sup] artd exited rc=$rc; respawning in 1s" >>/data/artd.log
      sleep 1
    done
  ) </dev/null >/dev/null 2>&1 &
fi
rm -f /dev/socket/zygote /dev/socket/usap_pool_primary /dev/socket/zygote_next 2>/dev/null || true

if [ -x /data/local/tmp/app_storage_loop.sh ]; then
  rm -f /data/local/tmp/.ensure_app_storage.prev 2>/dev/null || true
  rm -rf /data/local/tmp/.ensure_app_storage.lock 2>/dev/null || true
  /system/bin/sh /data/local/tmp/app_storage_loop.sh </dev/null >/data/app_storage.log 2>&1 &
fi

# Guest KernelSU Next module lifecycle hooks (post-fs-data -> service -> boot-completed)
GMOD_LOG="/data/guest_modules.log"
: > "$GMOD_LOG" 2>/dev/null || true
for _d in /data/adb/modules/*; do
  [ -d "$_d" ] || continue
  _id=$(basename "$_d")
  [ "$_id" = "hl_metamodule" ] && continue
  [ "$_id" = "zygisksu" ] && continue
  [ -f "$_d/disable" ] && continue
  [ -f "$_d/remove" ] && continue
  if [ -f "$_d/post-fs-data.sh" ]; then
    echo "[inner] post-fs-data: $_id" >> "$GMOD_LOG"
    MODDIR="$_d" timeout 15 /system/bin/sh "$_d/post-fs-data.sh" >> "$GMOD_LOG" 2>&1 || true
  fi
done
for _s in /data/adb/post-fs-data.d/*.sh; do
  [ -x "$_s" ] && timeout 15 /system/bin/sh "$_s" >> "$GMOD_LOG" 2>&1 || true
done
for _d in /data/adb/modules/*; do
  [ -d "$_d" ] || continue
  _id=$(basename "$_d")
  [ "$_id" = "hl_metamodule" ] && continue
  [ "$_id" = "zygisksu" ] && continue
  [ -f "$_d/disable" ] && continue
  [ -f "$_d/remove" ] && continue
  if [ -f "$_d/service.sh" ]; then
    echo "[inner] service: $_id" >> "$GMOD_LOG"
    (
      echo $$ > /sys/fs/cgroup/cgroup.procs 2>/dev/null || true
      setsid env MODDIR="$_d" /system/bin/sh "$_d/service.sh" >> "$GMOD_LOG" 2>&1 </dev/null &
    )
  fi
done
for _s in /data/adb/service.d/*.sh; do
  [ -x "$_s" ] || continue
  (
    echo $$ > /sys/fs/cgroup/cgroup.procs 2>/dev/null || true
    setsid /system/bin/sh "$_s" >> "$GMOD_LOG" 2>&1 </dev/null &
  )
done
(
  echo $$ > /sys/fs/cgroup/cgroup.procs 2>/dev/null || true
  setsid /system/bin/sh -c '
    _i=0
    while [ "$_i" -lt 90 ]; do
      [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && break
      sleep 1
      _i=$((_i + 1))
    done
    [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] || exit 0
    # Host init.honor.debug.rc re-arms honor_hung_task on sys.boot_completed=1; disarm again after it fires
    sleep 2
    [ -w /sys/kernel/hungtask/enable ] && echo off > /sys/kernel/hungtask/enable 2>/dev/null || true
    [ -w /sys/kernel/hungtask/ctl_hung_task_panic ] && echo off > /sys/kernel/hungtask/ctl_hung_task_panic 2>/dev/null || true
    [ -x /data/local/hlbin/zygote_exec ] && [ -e /dev/RT_Monitor ] && /data/local/hlbin/zygote_exec --kick-rt-monitor 150 2>/dev/null || true
    _sfp=$(pidof surfaceflinger 2>/dev/null)
    _sfp=${_sfp%% *}
    if [ -n "$_sfp" ]; then
      for _t in /proc/"$_sfp"/task/*; do
        _t=${_t##*/}
        echo "$_t" > /dev/cpuset/top-app/tasks 2>/dev/null || true
        echo "$_t" > /dev/cpuctl/top-app/tasks 2>/dev/null || true
      done
      chrt -f -p "$_sfp" 2 2>/dev/null || true
    fi
    if [ "'"${HL_ENABLE_SUSFS:-1}"'" = "1" ] && [ -w /proc/susfs_hide_mounts ] && [ -x /data/local/hlbin/susfs_ctl ]; then
      /data/local/hlbin/susfs_ctl 1 2>/dev/null || true
    fi
    for _d in /data/adb/modules/*; do
      [ -d "$_d" ] || continue
      _id=$(basename "$_d")
      [ "$_id" = "hl_metamodule" ] && continue
  [ "$_id" = "zygisksu" ] && continue
      [ -f "$_d/disable" ] && continue
      [ -f "$_d/remove" ] && continue
      if [ -f "$_d/boot-completed.sh" ]; then
        echo "[inner] boot-completed: $_id" >> /data/guest_modules.log
        MODDIR="$_d" timeout 30 /system/bin/sh "$_d/boot-completed.sh" >> /data/guest_modules.log 2>&1 || true
      fi
    done
    for _s in /data/adb/boot-completed.d/*.sh; do
      [ -x "$_s" ] && timeout 30 /system/bin/sh "$_s" >> /data/guest_modules.log 2>&1 || true
    done
  ' </dev/null >/dev/null 2>&1 &
)

# Start Guest-Native NyaZygisk daemon (isolated in Guest mount namespace; never touches Host PID 1)
GZYG="/data/adb/modules/zygisksu"
ZYG_WORK="/data/system_de/0/.nz"
_zyg_sock_ready() {
  if [ -f "$ZYG_WORK/.salt" ] && awk '$4=="00010000" && $5=="0001" && $NF ~ /^@[0-9a-f]{32}$/{f=1} END{exit !f}' /proc/net/unix 2>/dev/null; then
    return 0
  fi
  grep -q "@nz_cp64_" /proc/net/unix 2>/dev/null && return 0
  [ -S "$ZYG_WORK/cp64.sock" ] && return 0
  return 1
}
if [ -d "$GZYG" ] && [ ! -f "$GZYG/disable" ] && [ ! -f "$GZYG/remove" ] \
   && [ -x "$GZYG/bin/zygiskd64" ] && [ -x "$GZYG/bin/zygisk-ptrace64" ] && [ -f "$GZYG/lib64/libzygisk.so" ]; then
  mkdir -p "$ZYG_WORK/lib64" 2>/dev/null || true
  chmod 0550 "$ZYG_WORK" "$ZYG_WORK/lib64" 2>/dev/null || true
  chown 1000:1000 "$ZYG_WORK" "$ZYG_WORK/lib64" 2>/dev/null || true
  chcon u:object_r:system_file:s0 "$ZYG_WORK" "$ZYG_WORK/lib64" 2>/dev/null || true
  cp -f "$GZYG/lib64/libzygisk.so" "$ZYG_WORK/lib64/libzygisk.so.new" && \
    chmod 0644 "$ZYG_WORK/lib64/libzygisk.so.new" && \
    chown 1000:1000 "$ZYG_WORK/lib64/libzygisk.so.new" && \
    chcon u:object_r:system_file:s0 "$ZYG_WORK/lib64/libzygisk.so.new" && \
    mv -f "$ZYG_WORK/lib64/libzygisk.so.new" "$ZYG_WORK/lib64/libzygisk.so"
  rm -f "$ZYG_WORK/cp64.sock" "$ZYG_WORK/daemon64.lock" 2>/dev/null || true
  (
    echo $$ > /sys/fs/cgroup/cgroup.procs 2>/dev/null || true
    setsid env HL_GUEST_MODE=1 TMP_PATH="$ZYG_WORK" "$GZYG/bin/zygiskd64" --workdir "$ZYG_WORK" >/data/nyazygisk_daemon.log 2>&1 </dev/null &
  )
  _zw=0
  while [ "$_zw" -lt 30 ]; do
    _zyg_sock_ready && break
    sleep 0.1
    _zw=$((_zw + 1))
  done
  if _zyg_sock_ready; then
    export HL_ZYGISK_PTRACE="$GZYG/bin/zygisk-ptrace64"
    _zver=$(grep -m1 '^version=' "$GZYG/module.prop" 2>/dev/null | cut -d= -f2- | tr -d '\r')
    _zvcode=$(grep -m1 '^versionCode=' "$GZYG/module.prop" 2>/dev/null | cut -d= -f2- | tr -d '\r')
    [ -n "$_zver" ] || _zver="v2.7.2-hl-guest"
    [ -n "$_zvcode" ] || _zvcode="508"
    _mods_json="["
    _mods_cnt=0
    for _d in /data/adb/modules/*; do
      [ -d "$_d" ] || continue
      [ -f "$_d/disable" ] && continue
      [ -f "$_d/remove" ] && continue
      [ -f "$_d/zygisk/arm64-v8a.so" ] || continue
      _mname=$(basename "$_d")
      _mname=$(printf '%s' "$_mname" | sed 's/\\/\\\\/g; s/"/\\"/g')
      [ "$_mods_cnt" -gt 0 ] && _mods_json="${_mods_json},"
      _mods_json="${_mods_json}{\"name\":\"${_mname}\",\"type\":\"zygisk\",\"target\":\"zygote\",\"companion\":false}"
      _mods_cnt=$((_mods_cnt + 1))
    done
    _mods_json="${_mods_json}]"
    cat > "$ZYG_WORK/module.prop" <<EOF
version=${_zver}
versionCode=${_zvcode}
monitor_status=running
zygote_64_status=injected
daemon_64_status=running
root_implementation=KernelSU
modules_count=${_mods_cnt}
modules_list=${_mods_json}
device_kernel=$(uname -r 2>/dev/null || echo unknown)
device_sdk=$(getprop ro.build.version.sdk 2>/dev/null || echo 37)
device_abi=$(getprop ro.product.cpu.abi 2>/dev/null || echo arm64-v8a)
EOF
    chmod 0644 "$ZYG_WORK/module.prop" 2>/dev/null || true
    chcon u:object_r:system_file:s0 "$ZYG_WORK/module.prop" 2>/dev/null || true
    echo "[inner] Guest NyaZygisk ready (salted-32hex, modules=$_mods_cnt)"
  else
    echo "[inner] WARN: Guest NyaZygisk socket not ready in 3s; launching zygote without Zygisk"
  fi
fi

# Configure Guest-only SUSFS Guard LKM rules in guest mount namespace (no prop spoofing, no Host changes)
if [ "${HL_ENABLE_SUSFS:-1}" = "1" ] && [ -w /proc/susfs_hide_mounts ]; then
  echo 0 > /proc/susfs_enable_log 2>/dev/null || true
  echo 1 > /proc/susfs_avc_spoof 2>/dev/null || true
  echo "set kernelsu susfs_guard_lkm" > /proc/susfs_hide_modules 2>/dev/null || true
  echo "add /data/adb" > /proc/susfs_path 2>/dev/null || true
  echo "set /data/adb/ /vendor/etc/media_codecs_crow_v0.xml /system/system_ext /system/product/apex /metadata /data_mirror /mnt/pass_through" > /proc/susfs_hide_mounts 2>/dev/null || true
  [ -x /data/local/hlbin/susfs_ctl ] && /data/local/hlbin/susfs_ctl 1 2>/dev/null || true
  echo "[inner] SUSFS Guard configured (avc_spoof=1, hide_modules, sus_path=/data/adb, hide_mounts=7)"
fi

# Dynamically ensure KSU Next root profile for HonorBypassTile (no hardcoded UID)
_tile_pkg="dev.honorlineage.bypasscharge"
_ksud_bin="/data/adb/ksu/bin/ksud"
[ -x "$_ksud_bin" ] || _ksud_bin="/data/adb/ksud"
if [ -r /data/system/packages.list ] && [ -x "$_ksud_bin" ]; then
  _tile_uid=$(awk -v p="$_tile_pkg" '$1==p{print $2; exit}' /data/system/packages.list 2>/dev/null)
  if [ -n "$_tile_uid" ]; then
    if ! "$_ksud_bin" profile get --uid "$_tile_uid" "$_tile_pkg" 2>/dev/null | grep -q '"allow_su":[[:space:]]*true'; then
      _tile_prof="/data/local/tmp/.hl_tile_ksu_${_tile_uid}.json"
      printf '{"key":"%s","uid":%s,"stored":true,"allow_su":true,"root":{"use_default":true,"uid":0,"gid":0,"groups":[],"capabilities":[],"selinux_domain":"u:r:ksu:s0","namespace":"inherited","flags":["NO_NEW_PRIVS"]}}\n' "$_tile_pkg" "$_tile_uid" > "$_tile_prof"
      if "$_ksud_bin" profile set "$_tile_prof" >/dev/null 2>&1; then
        echo "[inner] Granted KSU root profile for $_tile_pkg (uid=$_tile_uid)"
      else
        echo "[inner] WARN: failed to grant KSU root profile for $_tile_pkg (uid=$_tile_uid)"
      fi
      rm -f "$_tile_prof" 2>/dev/null || true
    fi
  fi
fi

# Start Guest-native zygote_next (Android 17 NativeZygoteProcess) inside Guest mount ns
if [ -x /system/bin/zygote_next ]; then
  echo "[inner] Starting guest zygote_next..."
  (
    echo $$ > /sys/fs/cgroup/cgroup.procs 2>/dev/null || true
    setsid /system/bin/sh -c '/data/local/hlbin/zygote_exec --zygote-next; echo "[zygote_next] exited rc=$?"' >/data/zygote_next.log 2>&1 </dev/null &
  )
  _zn=0
  while [ "$_zn" -lt 50 ]; do
    [ "$(getprop zygote.zygote_next.server_ready 2>/dev/null)" = "true" ] && break
    sleep 0.1
    _zn=$((_zn + 1))
  done
  echo "[inner] guest zygote_next server_ready=$(getprop zygote.zygote_next.server_ready 2>/dev/null) pid=$(pidof zygote_next 2>/dev/null)"
fi

# Use GSI's precompiled AOT boot image unless framework_patched.jar is bound (HL_ENABLE_HNCAMERA=1)
export HL_FORCE_JIT_ZYGOTE="${HL_FORCE_JIT_ZYGOTE:-0}"
if [ "${HL_SELINUX_ENFORCING:-1}" = "1" ]; then
  setenforce 1 2>/dev/null || true
  echo "[inner] SELinux switched to $(getenforce 2>/dev/null) before zygote_exec"
fi
echo "[inner] Launching /data/local/hlbin/zygote_exec as child (HL_FORCE_JIT_ZYGOTE=$HL_FORCE_JIT_ZYGOTE)..."
# CRITICAL: Do NOT `exec` while inner.sh is the setsid session leader (pid == sid),
# otherwise ZygoteInit.main() -> Os.setpgid(0, 0) fails with EPERM!
/data/local/hlbin/zygote_exec
echo "[inner] zygote_exec exited with rc=$?"
