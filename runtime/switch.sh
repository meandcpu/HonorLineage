#!/system/bin/sh
# honorlineage switch.sh — Hardened Honor 400 (DNY-NX9) host -> LineageOS 23.2 handoff.
# Strictly fail-closed: enforces disabled screen lock, verifies SHA-256 manifest,
# stops update_engine + host Zygisk, snapshots host credentials & KSU allowlist after
# host zygote stops, escapes cgroups for watchdogs, and suppresses host zygote respawn.
set -u

STAGE="${HL_STAGE:-/data/local/tmp/honorlineage}"
OUT="$STAGE/out"
RT="$STAGE/runtime"
BACKUP="$STAGE/host_backup"
LOG="$STAGE/switch.log"
LOCK_DIR="$STAGE/.hl.lock"
BB="${BB:-/data/adb/ksu/bin/busybox}"
RP="${RP:-/data/adb/ksu/bin/resetprop}"
KSU_BIN="${KSU_BIN:-/data/adb/ksu/bin/ksud}"
HL_SELINUX_ENFORCING="${HL_SELINUX_ENFORCING:-1}"
[ -x "$BB" ] || BB=$(command -v busybox 2>/dev/null || echo busybox)
[ -x "$RP" ] || RP=$(command -v resetprop 2>/dev/null || echo "")

say() { echo "[$(date '+%H:%M:%S')] [switch] $*" | tee -a "$LOG"; }
die() { echo "[$(date '+%H:%M:%S')] [switch] FATAL: $*" | tee -a "$LOG" >&2; exit 1; }

escape_cgroup() {
  echo $$ > /sys/fs/cgroup/cgroup.procs 2>/dev/null || echo $$ > /dev/cpuset/cgroup.procs 2>/dev/null || true
}

trap '' HUP
escape_cgroup

[ "$(id -u)" = "0" ] || die "root required"
[ -x "$RP" ] || die "resetprop required (never use persistent setprop for rescue/props)"

mkdir -p "$BACKUP"

acquire_lock() {
  local tries=0 lpid="" lboot="" cboot=""
  cboot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo "")
  while ! mkdir "$LOCK_DIR" 2>/dev/null; do
    lpid=$(cat "$LOCK_DIR/pid" 2>/dev/null || echo "")
    lboot=$(cat "$LOCK_DIR/boot_id" 2>/dev/null || echo "")
    if [ -n "$cboot" ] && [ "$lboot" != "$cboot" ]; then
      rm -rf "$LOCK_DIR" 2>/dev/null || true
      continue
    fi
    if [ -n "$lpid" ] && ! kill -0 "$lpid" 2>/dev/null; then
      rm -rf "$LOCK_DIR" 2>/dev/null || true
      continue
    fi
    tries=$((tries + 1))
    [ "$tries" -ge 30 ] && die "timed out waiting for $LOCK_DIR (pid=${lpid:-unknown})"
    sleep 0.5
  done
  printf '%s\n' "$$" > "$LOCK_DIR/pid" 2>/dev/null || true
  printf '%s\n' "$cboot" > "$LOCK_DIR/boot_id" 2>/dev/null || true
  trap 'rm -rf "$LOCK_DIR" 2>/dev/null || true' EXIT
}
acquire_lock

CUR_BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo "")
OLD_BOOT_ID=$(cat "$BACKUP/boot_id" 2>/dev/null || echo "")
if [ -n "$CUR_BOOT_ID" ] && [ "$CUR_BOOT_ID" != "$OLD_BOOT_ID" ]; then
  if [ -f "$BACKUP/session_active" ]; then
    say "Clearing stale session_active from previous boot ($OLD_BOOT_ID -> $CUR_BOOT_ID)"
  fi
  rm -f "$BACKUP/session_active" "$BACKUP/susfs_loaded_by_hl" "$BACKUP/planned_exit"
fi

# 1. Strict screen-lock check: refuse if ANY PIN/pattern/password is enrolled!
# (Accepts both None and Swipe where CredentialType is NONE and PasswordHandleCount is 0.)
# During direct Guest-to-Guest reload (HL_FROM_RELOAD=1) host system_server is already down.
if [ "${HL_ALLOW_LOCKED:-0}" != "1" ] && ! { [ "${HL_FROM_RELOAD:-0}" = "1" ] && [ -f "$BACKUP/snap/data/system/locksettings.db" ]; }; then
  LS_DUMP=$(dumpsys lock_settings 2>/dev/null || true)
  if printf '%s\n' "$LS_DUMP" | grep -E 'CredentialType:' | grep -vq 'CredentialType: NONE'; then
    die "Host screen lock credential is STILL SET! Set MagicOS screen lock to None/Swipe first. (Override: HL_ALLOW_LOCKED=1)"
  fi
  if printf '%s\n' "$LS_DUMP" | grep -q 'PasswordHandleCount:' && ! printf '%s\n' "$LS_DUMP" | grep -q 'PasswordHandleCount: 0'; then
    die "Host PasswordHandleCount is non-zero! Remove screen lock first. (Override: HL_ALLOW_LOCKED=1)"
  fi
  if ls /data/system_de/0/spblob/*.pwd >/dev/null 2>&1; then
    die "Found enrolled password blob in /data/system_de/0/spblob/*.pwd. Remove screen lock first! (Override: HL_ALLOW_LOCKED=1)"
  fi
fi

# 2. SELinux Permissive gate BEFORE prepare.sh (kernel loop thread needs Permissive to read system.raw)
ORIG_SE=$(getenforce 2>/dev/null || echo Enforcing)
echo "$ORIG_SE" > "$BACKUP/orig_selinux"
setenforce 0 2>/dev/null || true
[ "$(getenforce 2>/dev/null)" = "Permissive" ] || die "setenforce 0 failed; aborting before touching host!"

# 2b. Disarm Honor's kernel hangdetect_userpet & honor_hung_task watchdogs BEFORE prepare.sh
# (host MagicOS system_server normally kicks /dev/RT_Monitor every 15s; without this, the
# kernel triggers AP_S_PANIC reason [userpet] or [bootfail]).
if [ -w /proc/hangdetect/userpet_disable ]; then
  echo 1 > /proc/hangdetect/userpet_disable 2>/dev/null || true
  say "Honor hangdetect userpet_disable=$(cat /proc/hangdetect/userpet_disable 2>/dev/null)"
fi
[ -w /sys/kernel/hungtask/ctl_hung_task_panic ] && echo off > /sys/kernel/hungtask/ctl_hung_task_panic 2>/dev/null || true
[ -w /sys/kernel/hungtask/enable ] && echo off > /sys/kernel/hungtask/enable 2>/dev/null || true

# 3. Run prepare.sh (includes fail-closed SHA-256 manifest & host-mount checks; restores SELinux on failure)
say "Running prepare.sh..."
if ! /system/bin/sh "$RT/prepare.sh"; then
  [ "$ORIG_SE" = "Enforcing" ] && setenforce 1 2>/dev/null || true
  die "prepare.sh failed (SELinux restored to $(getenforce 2>/dev/null))"
fi

# 4. Backup host persistent_properties & KernelSU allowlist before touching anything
mkdir -p "$BACKUP/snap"
if [ ! -f "$BACKUP/session_active" ] && ! { [ "${HL_FROM_RELOAD:-0}" = "1" ] && [ -f "$BACKUP/snap/data/system/locksettings.db" ]; }; then
  for p in /data/property/persistent_properties /data/adb/ksu/.allowlist; do
    if [ -e "$p" ]; then
      mkdir -p "$BACKUP/snap$(dirname "$p")"
      cp -a "$p" "$BACKUP/snap$p" || {
        [ "$ORIG_SE" = "Enforcing" ] && setenforce 1 2>/dev/null || true
        die "backup failed for $p"
      }
    fi
  done
  cat /proc/sys/kernel/random/boot_id > "$BACKUP/boot_id"
  pidof vold > "$BACKUP/host_vold.pid" 2>/dev/null || true
fi

# 5. Memory-only RescueParty, telephony 5G default_network, SF frame pacing & privapp props (NEVER persistent!)
save_orig_prop() {
  local key="$1" fname="$2" val=""
  [ -f "$BACKUP/$fname" ] && return 0
  val=$(getprop "$key" 2>/dev/null || echo "")
  if [ -n "$val" ]; then
    printf '%s\n' "$val" > "$BACKUP/$fname"
  else
    printf 'UNSET\n' > "$BACKUP/$fname"
  fi
}
save_orig_prop ro.telephony.default_network orig_default_network
save_orig_prop ro.surface_flinger.set_touch_timer_ms orig_sf_touch_timer
save_orig_prop ro.surface_flinger.set_idle_timer_ms orig_sf_idle_timer
save_orig_prop debug.sf.disable_client_composition_cache orig_sf_disable_ccc
save_orig_prop ro.surface_flinger.uclamp.min orig_sf_uclamp_min
save_orig_prop dalvik.vm.dex2oat-flags orig_dex2oat_flags
save_orig_prop dalvik.vm.usap_pool_enabled orig_usap_pool
save_orig_prop dalvik.vm.madvise.odexfile.size orig_madvise_odex
save_orig_prop dalvik.vm.madvise.vdexfile.size orig_madvise_vdex
save_orig_prop log.tag.APM_AudioPolicyManager orig_log_apm
save_orig_prop log.tag.SDM orig_log_sdm
save_orig_prop log.tag.CLSTC orig_log_clstc
save_orig_prop log.tag.gsl orig_log_gsl
save_orig_prop log.tag.AGM orig_log_agm
save_orig_prop log.tag.PAL orig_log_pal
save_orig_prop log.tag.ALS_UD_ALGO orig_log_als_ud
save_orig_prop log.tag.sensors-hal orig_log_sensors_hal
save_orig_prop ro.product.brand_for_attestation orig_att_brand
save_orig_prop ro.product.device_for_attestation orig_att_device
save_orig_prop ro.product.name_for_attestation orig_att_name
save_orig_prop ro.product.manufacturer_for_attestation orig_att_manufacturer
save_orig_prop ro.product.model_for_attestation orig_att_model
[ -f "$BACKUP/orig_vm_swappiness" ] || cat /proc/sys/vm/swappiness > "$BACKUP/orig_vm_swappiness" 2>/dev/null || true
[ -f "$BACKUP/orig_vm_vfs_cache_pressure" ] || cat /proc/sys/vm/vfs_cache_pressure > "$BACKUP/orig_vm_vfs_cache_pressure" 2>/dev/null || true
if [ ! -f "$BACKUP/orig_udfp_enable" ] && [ -r /sys/touchscreen/udfp_enable ]; then
  _orig_udfp=$(awk '{print $NF}' /sys/touchscreen/udfp_enable 2>/dev/null | tr -dc '0-9')
  [ -n "$_orig_udfp" ] && printf '%s\n' "$_orig_udfp" > "$BACKUP/orig_udfp_enable"
fi

"$RP" -n persist.sys.disable_rescue true 2>/dev/null || true
"$RP" sys.rescue_boot_count 0 2>/dev/null || true
"$RP" ro.control_privapp_permissions log 2>/dev/null || true
"$RP" -n qemu.hw.mainkeys 0 2>/dev/null || true
"$RP" -n ro.telephony.default_network "33,33" 2>/dev/null || true
"$RP" -n ro.surface_flinger.set_touch_timer_ms 1500 2>/dev/null || true
"$RP" -n ro.surface_flinger.set_idle_timer_ms 2000 2>/dev/null || true
"$RP" -n debug.sf.disable_client_composition_cache 0 2>/dev/null || true
"$RP" -n ro.surface_flinger.uclamp.min 200 2>/dev/null || true
"$RP" -n dalvik.vm.dex2oat-flags "" 2>/dev/null || true
"$RP" -n dalvik.vm.usap_pool_enabled true 2>/dev/null || true
"$RP" -n dalvik.vm.madvise.odexfile.size 104857600 2>/dev/null || true
"$RP" -n dalvik.vm.madvise.vdexfile.size 104857600 2>/dev/null || true
"$RP" -n log.tag.APM_AudioPolicyManager W 2>/dev/null || true
"$RP" -n log.tag.SDM W 2>/dev/null || true
"$RP" -n log.tag.CLSTC E 2>/dev/null || true
"$RP" -n log.tag.gsl W 2>/dev/null || true
"$RP" -n log.tag.AGM W 2>/dev/null || true
"$RP" -n log.tag.PAL W 2>/dev/null || true
"$RP" -n log.tag.ALS_UD_ALGO W 2>/dev/null || true
"$RP" -n log.tag.sensors-hal W 2>/dev/null || true
_att_brand=$(getprop ro.product.brand 2>/dev/null); [ -n "$_att_brand" ] || _att_brand="HONOR"
_att_device=$(getprop ro.product.device 2>/dev/null); [ -n "$_att_device" ] || _att_device="HNDNYX"
_att_name=$(getprop ro.product.name 2>/dev/null); [ -n "$_att_name" ] || _att_name="DNY-NX9"
_att_mfr=$(getprop ro.product.manufacturer 2>/dev/null); [ -n "$_att_mfr" ] || _att_mfr="HONOR"
_att_model=$(getprop ro.product.model 2>/dev/null); [ -n "$_att_model" ] || _att_model="DNY-NX9"
"$RP" -n ro.product.brand_for_attestation "$_att_brand" 2>/dev/null || true
"$RP" -n ro.product.device_for_attestation "$_att_device" 2>/dev/null || true
"$RP" -n ro.product.name_for_attestation "$_att_name" 2>/dev/null || true
"$RP" -n ro.product.manufacturer_for_attestation "$_att_mfr" 2>/dev/null || true
"$RP" -n ro.product.model_for_attestation "$_att_model" 2>/dev/null || true
echo 60 > /proc/sys/vm/swappiness 2>/dev/null || true
echo 80 > /proc/sys/vm/vfs_cache_pressure 2>/dev/null || true
"$RP" audio.offload.disable 1 2>/dev/null || true
"$RP" audio.deep_buffer.media false 2>/dev/null || true
if [ "${HL_ENABLE_IMS:-0}" = "1" ]; then
  "$RP" -n persist.dbg.ims_volte_enable 1 2>/dev/null || true
  "$RP" -n persist.dbg.volte_avail_ovr 1 2>/dev/null || true
  "$RP" -n persist.dbg.vt_avail_ovr 1 2>/dev/null || true
  "$RP" -n persist.dbg.wfc_avail_ovr 1 2>/dev/null || true
fi
if [ "${HL_ENABLE_HNCAMERA:-0}" = "1" ]; then
  "$RP" -n persist.vendor.camera.privapp.list "com.hihonor.camera,com.hihonor.cameraextension" 2>/dev/null || true
fi
if [ "${HL_GMS_MODE:-}" = "gapps" ]; then
  "$RP" -n ro.com.google.gmsversion 16_202505 2>/dev/null || true
  "$RP" -n ro.opa.eligible_device true 2>/dev/null || true
fi

# 6. Clear host netd networks (>=100) while host system_server is still alive
for id in $(timeout 8 dumpsys netd 2>/dev/null | awk '$2=="PHYSICAL"||$2=="VIRTUAL"{if($1~/^[0-9]+$/)print $1}'); do
  [ "$id" -ge 100 ] 2>/dev/null && timeout 3 ndc network destroy "$id" >/dev/null 2>&1 || true
done
for id in $(seq 100 115); do
  timeout 2 service call dnsresolver 9 i32 "$id" >/dev/null 2>&1 || true
done

# 7. Stop update_engine, host Zygisk/Vector/CtS daemons & MagicOS-only bloat/telemetry daemons
setprop ctl.stop update_engine 2>/dev/null || true
MAGIC_BLOAT_SVCS="dubaid hiview distributedfiledaemon distributedfileservice hwpged powerlogd emcomd iGraphicsservice qsguard hisecd traced traced_probes incidentd artd inotifywait bms_behavior vendor.honor.hwhiview hwhiview-hal-1-0 virtualcamera-hal-service face_hal vendor.qcc-vendor qccsyshal@1.2-service vendor.qwesd vendor.qcrild3 vendor.ss_ramdump storage_info tui_comm-1-0 ot-daemon aoservice hw_diag_server mdlogserviceaidl distributed_net aiservice hwupdate-hal-1-0 kds-hal-1-0"
for svc in $MAGIC_BLOAT_SVCS; do
  setprop ctl.stop "$svc" 2>/dev/null || true
done
for p in $(ps -A -o PID,ARGS 2>/dev/null | grep -E 'zygisk-ptrace|zygiskd|zygisk-ns|nyazygiskd|vectord|cts_daemon' | grep -v grep | awk '{print $1}'); do
  kill -9 "$p" 2>/dev/null || true
done

# 8. Stop host zygote, surfaceflinger, Honor display helpers (AGPService/rendercomposer), wificond
HL_GUEST_AUDIO="${HL_GUEST_AUDIO:-1}"
HL_GUEST_CAMERA="${HL_GUEST_CAMERA:-1}"
HL_GUEST_MEDIA="${HL_GUEST_MEDIA:-1}"
say "Stopping host framework (guest_audio=$HL_GUEST_AUDIO guest_camera=$HL_GUEST_CAMERA guest_media=$HL_GUEST_MEDIA)..."
setprop ctl.stop zygote 2>/dev/null || true
setprop ctl.stop wificond 2>/dev/null || true
setprop ctl.stop surfaceflinger 2>/dev/null || true
setprop ctl.stop AGPService 2>/dev/null || true
setprop ctl.stop rendercomposer 2>/dev/null || true
if [ "$HL_GUEST_AUDIO" = "1" ]; then
  touch "$STAGE/data/guest_audio.flag"
  setprop ctl.stop audioserver 2>/dev/null || true
else
  rm -f "$STAGE/data/guest_audio.flag"
fi
if [ "$HL_GUEST_CAMERA" = "1" ]; then
  touch "$STAGE/data/guest_camera.flag"
  setprop ctl.stop cameraserver 2>/dev/null || true
  setprop ctl.stop HwServiceHost 2>/dev/null || true
else
  rm -f "$STAGE/data/guest_camera.flag"
fi
if [ "$HL_GUEST_MEDIA" = "1" ]; then
  touch "$STAGE/data/guest_media.flag"
  setprop ctl.stop media 2>/dev/null || true
else
  rm -f "$STAGE/data/guest_media.flag"
fi
sleep 2
kill -9 $(pidof surfaceflinger bootanimation zygote64 system_server wificond artd) 2>/dev/null || true
if [ "$HL_GUEST_AUDIO" = "1" ]; then
  kill -9 $(pidof audioserver) 2>/dev/null || true
  # Honor's audioserver.rc stops vendor.audio-hal when init.svc.audioserver=stopped; restart HAL for guest audioserver!
  setprop ctl.start vendor.audio-hal 2>/dev/null || true
fi
if [ "$HL_GUEST_CAMERA" = "1" ]; then
  kill -9 $(pidof cameraserver) 2>/dev/null || true
  [ -n "$(pidof HwServiceHost 2>/dev/null)" ] && kill -9 $(pidof HwServiceHost) 2>/dev/null || true
  [ "$(getprop init.svc.vendor.camera-provider 2>/dev/null)" != "running" ] && setprop ctl.start vendor.camera-provider 2>/dev/null || true
fi
if [ "$HL_GUEST_MEDIA" = "1" ]; then
  kill -9 $(pidof mediaserver) 2>/dev/null || true
fi

# Temporarily unmount oversized host bind-mounts on /system/etc/hosts (e.g. Re-Malwack 87MB hosts)
# so netd doesn't burn CPU parsing millions of lines per DNS lookup; return.sh restores it.
HOSTS_SZ=$(stat -c %s /system/etc/hosts 2>/dev/null || echo 0)
if [ "$HOSTS_SZ" -gt 1048576 ] 2>/dev/null; then
  HOSTS_ROOT=$(awk '$5 == "/system/etc/hosts" {print $4; exit}' /proc/1/mountinfo 2>/dev/null || true)
  HOSTS_SRC=""
  case "$HOSTS_ROOT" in
    /adb/*) [ -f "/data$HOSTS_ROOT" ] && HOSTS_SRC="/data$HOSTS_ROOT" ;;
    /*) [ -f "$HOSTS_ROOT" ] && HOSTS_SRC="$HOSTS_ROOT" ;;
  esac
  if [ -n "$HOSTS_SRC" ]; then
    echo "$HOSTS_SRC" > "$BACKUP/orig_hosts_bind_src"
    "$BB" mount --make-private /system/etc/hosts 2>/dev/null || true
    "$BB" umount /system/etc/hosts 2>/dev/null || true
    say "Temporarily unmounted oversized /system/etc/hosts ($HOSTS_SZ B <- $HOSTS_SRC)"
  fi
fi

# Refresh host netd cleanly (with host sdk_full=36.0) so guest ConnectivityService gets a
# fresh IDnsResolver. Use stop+start (not ctl.restart) because netd.rc has `onrestart restart zygote`,
# and stop/kill zygote again right after as belt-and-suspenders.
if [ -s "$BACKUP/orig_sdk_full" ]; then
  "$RP" -n ro.build.version.sdk_full "$(cat "$BACKUP/orig_sdk_full")" 2>/dev/null || true
fi
setprop ctl.stop netd 2>/dev/null || true
sleep 1
setprop ctl.start netd 2>/dev/null || true
sleep 2
setprop ctl.stop zygote 2>/dev/null || true
setprop ctl.stop zygote_secondary 2>/dev/null || true
kill -9 $(pidof zygote64 system_server) 2>/dev/null || true

# 9. Snapshot host credential state AFTER host system_server is down (SQLite quiescent)
if [ ! -f "$BACKUP/session_active" ]; then
  if [ "${HL_FROM_RELOAD:-0}" = "1" ] && [ -f "$BACKUP/snap/data/system/locksettings.db" ]; then
    say "Reusing existing host credential snapshot for direct Guest-to-Guest reload."
  else
    say "Snapshotting quiescent host credential state..."
    for p in /data/system/locksettings.db /data/system/locksettings.db-wal /data/system/locksettings.db-shm \
             /data/system_de/0/spblob /data/misc/gatekeeper /data/misc/keystore; do
      if [ -e "$p" ]; then
        mkdir -p "$BACKUP/snap$(dirname "$p")"
        cp -a "$p" "$BACKUP/snap$p" || {
          say "ERROR: credential backup failed for $p; restarting host zygote!"
          setprop ctl.start surfaceflinger 2>/dev/null || true
          setprop ctl.start zygote 2>/dev/null || true
          [ "$ORIG_SE" = "Enforcing" ] && setenforce 1 2>/dev/null || true
          exit 1
        }
      fi
    done
  fi
  touch "$BACKUP/session_active"
fi

# 10. Start root-cgroup watchdogs: host zygote suppressor, Honor USB ADB keepalive, RescueParty reset
(
  trap - EXIT
  escape_cgroup
  setsid /system/bin/sh -c '
    # hl_watchdogs
    last_usb_toggle=0
    wd_iter=0
    while [ -f "'"$BACKUP"'/session_active" ]; do
      "'"$RP"'" sys.rescue_boot_count 0 2>/dev/null || true
      if [ "$(getprop init.svc.zygote)" = "running" ]; then
        setprop ctl.stop zygote 2>/dev/null || true
      fi
      if [ "$(getprop init.svc.artd)" = "running" ]; then
        setprop ctl.stop artd 2>/dev/null || true
      fi
      if [ -f "'"$STAGE"'/data/guest_audio.flag" ]; then
        if [ "$(getprop init.svc.audioserver)" = "running" ]; then
          setprop ctl.stop audioserver 2>/dev/null || true
        fi
        if [ "$(getprop init.svc.vendor.audio-hal)" = "stopped" ]; then
          setprop ctl.start vendor.audio-hal 2>/dev/null || true
        fi
      fi
      if [ -f "'"$STAGE"'/data/guest_camera.flag" ]; then
        if [ "$(getprop init.svc.cameraserver)" = "running" ]; then
          setprop ctl.stop cameraserver 2>/dev/null || true
        fi
        if [ "$(getprop init.svc.HwServiceHost)" = "running" ]; then
          setprop ctl.stop HwServiceHost 2>/dev/null || true
        fi
      fi
      if [ -f "'"$STAGE"'/data/guest_media.flag" ] && [ "$(getprop init.svc.media)" = "running" ]; then
        setprop ctl.stop media 2>/dev/null || true
      fi
      for _bsvc in bms_behavior dubaid hiview distributedfiledaemon distributedfileservice hwpged powerlogd emcomd iGraphicsservice qsguard hisecd traced traced_probes incidentd vendor.honor.hwhiview hwhiview-hal-1-0 face_hal vendor.qcc-vendor qccsyshal@1.2-service vendor.qwesd aoservice hw_diag_server mdlogserviceaidl distributed_net aiservice hwupdate-hal-1-0 kds-hal-1-0; do
        if [ "$(getprop "init.svc.$_bsvc" 2>/dev/null)" = "running" ]; then
          setprop ctl.stop "$_bsvc" 2>/dev/null || true
        fi
      done
      if [ "$(getprop init.svc.adbd)" != "running" ]; then
        setprop ctl.start adbd 2>/dev/null || true
      fi
      cfg=$(getprop sys.usb.config 2>/dev/null)
      st=$(getprop sys.usb.state 2>/dev/null)
      case "$cfg" in
        *adb*) ;;
        *)
          setprop sys.usb.config adb 2>/dev/null || true
          echo "[$(date "+%H:%M:%S")] restored sys.usb.config=adb (was: $cfg)" >> "'"$STAGE"'/adb_watchdog.log"
          ;;
      esac
      case "$st" in
        *adb*|"") ;;
        *)
          now=$(date +%s 2>/dev/null || echo 0)
          if [ $((now - last_usb_toggle)) -gt 20 ]; then
            last_usb_toggle=$now
            echo "[$(date "+%H:%M:%S")] usb.state lost adb ($st), toggling gadget" >> "'"$STAGE"'/adb_watchdog.log"
            setprop sys.usb.config none 2>/dev/null || true
            sleep 1
            setprop sys.usb.config adb 2>/dev/null || true
            sleep 1
            setprop ctl.start adbd 2>/dev/null || true
          fi
          ;;
      esac
      wd_iter=$((wd_iter + 1))
      if [ "$wd_iter" -lt 15 ]; then
        sleep 3
      else
        sleep 30
      fi
    done
  ' </dev/null >/dev/null 2>&1 &
)

# 11. Refresh ST54L NFC HAL (prevents futex deadlock), camera provider (picks up privapp prop), & Qualcomm display composer
if [ -n "$(getprop init.svc.nfc_hal_service 2>/dev/null)" ]; then
  setprop ctl.stop nfc_hal_service 2>/dev/null || true
  kill -9 $(pidof android.hardware.nfc@1.2-service.st) 2>/dev/null || true
  setprop ctl.start nfc_hal_service 2>/dev/null || true
fi
if [ "$HL_GUEST_CAMERA" = "1" ] && [ -n "$(getprop init.svc.vendor.camera-provider 2>/dev/null)" ]; then
  setprop ctl.stop vendor.camera-provider 2>/dev/null || true
  i=0
  while [ $i -lt 10 ]; do
    [ "$(getprop init.svc.vendor.camera-provider 2>/dev/null)" = "stopped" ] && ! pidof vendor.camera-provider >/dev/null 2>&1 && break
    sleep 0.2
    i=$((i + 1))
  done
  setprop ctl.start vendor.camera-provider 2>/dev/null || true
fi

# Refresh Qualcomm GNSS & loc_launcher after netd restart so xtra-daemon/gnss_service bind fresh sockets & network handles.
if [ -n "$(getprop init.svc.gnss_service 2>/dev/null)" ]; then
  setprop ctl.stop loc_launcher 2>/dev/null || true
  setprop ctl.stop gnss_service 2>/dev/null || true
  sleep 0.5
  setprop ctl.start gnss_service 2>/dev/null || true
  sleep 0.5
  setprop ctl.start loc_launcher 2>/dev/null || true
fi

# Restart Qualcomm display composer so guest SurfaceFlinger gets a fresh client.
# Honor's surfaceflinger.rc is marked `critical` and has `onrestart restart AGPService`:
# ALWAYS call ctl.stop surfaceflinger FIRST (marks SVC_DISABLED so init won't count
# critical crashes or respawn it), and only kill -9 if a stale PID lingers.
setprop ctl.restart vendor.qti.hardware.display.composer 2>/dev/null || true
i=0
while [ $i -lt 15 ]; do
  setprop ctl.stop surfaceflinger 2>/dev/null || true
  setprop ctl.stop AGPService 2>/dev/null || true
  setprop ctl.stop rendercomposer 2>/dev/null || true
  sleep 0.25
  if [ "$(getprop init.svc.surfaceflinger 2>/dev/null)" = "stopped" ] && ! pidof surfaceflinger >/dev/null 2>&1; then
    break
  fi
  i=$((i + 1))
done
for p in $(pidof surfaceflinger 2>/dev/null); do
  kill -9 "$p" 2>/dev/null || true
done

# 12. Sync ro.build.version.sdk_full in memory (after netd is up) & launch LineageOS 23.2
_g_sdk_full=$(sed -n 's/^ro\.build\.version\.sdk_full=//p' "$STAGE/rootfs/system/build.prop" 2>/dev/null | tail -n 1)
if [ -n "$_g_sdk_full" ] && [ "${_g_sdk_full%%.*}" = "$(getprop ro.build.version.sdk 2>/dev/null)" ]; then
  [ -f "$BACKUP/orig_sdk_full" ] || getprop ro.build.version.sdk_full > "$BACKUP/orig_sdk_full" 2>/dev/null || true
  "$RP" -n ro.build.version.sdk_full "$_g_sdk_full" 2>/dev/null || true
  say "Synced memory-only ro.build.version.sdk_full=$_g_sdk_full"
fi

if [ "$HL_GUEST_CAMERA" = "0" ]; then
  export HL_FORCE_JIT_ZYGOTE=1
else
  export HL_FORCE_JIT_ZYGOTE=0
fi

# Restore Guest (uid >= 15000) KernelSU Next root profiles (pruned by Host packages.list on MagicOS boot)
restore_guest_ksu_profiles() {
  local ksud="${KSU_BIN:-/data/adb/ksu/bin/ksud}"
  [ -x "$ksud" ] || ksud="/data/adb/ksud"
  local plist="$STAGE/data/system/packages.list"
  local pdir="$STAGE/guest_ksu_profiles"
  local cnt=0 f="" pkg="" uid="" tmp=""
  [ -x "$ksud" ] && [ -r "$plist" ] || return 0
  if [ -d "$pdir" ]; then
    for f in "$pdir"/*.json; do
      [ -f "$f" ] || continue
      pkg=$(sed -n 's/.*"key":[[:space:]]*"\([^"]*\)".*/\1/p' "$f" | head -n 1)
      [ -n "$pkg" ] || continue
      uid=$(awk -v p="$pkg" '$1==p{print $2; exit}' "$plist" 2>/dev/null)
      case "$uid" in
        ''|*[!0-9]*) continue ;;
      esac
      [ "$uid" -ge 15000 ] || continue
      if "$ksud" profile get --uid "$uid" "$pkg" 2>/dev/null | grep -q '"allow_su":[[:space:]]*true'; then
        continue
      fi
      tmp="/data/local/tmp/.hl_restore_ksu_${uid}.json"
      awk -v u="$uid" '!done && /"uid":[[:space:]]*[0-9]+/ { sub(/"uid":[[:space:]]*[0-9]+/, "\"uid\": " u); done=1 } { print }' "$f" > "$tmp"
      if "$ksud" profile set "$tmp" >/dev/null 2>&1; then
        cnt=$((cnt + 1))
      else
        say "WARN: failed to restore guest KSU profile for $pkg (uid=$uid)"
      fi
      rm -f "$tmp"
    done
  fi
  # Always guarantee HonorBypassTile has allow_su=true if installed in Guest
  uid=$(awk '$1=="dev.honorlineage.bypasscharge"{print $2; exit}' "$plist" 2>/dev/null)
  if [ -n "$uid" ] && [ "$uid" -ge 15000 ] 2>/dev/null; then
    if ! "$ksud" profile get --uid "$uid" "dev.honorlineage.bypasscharge" 2>/dev/null | grep -q '"allow_su":[[:space:]]*true'; then
      tmp="/data/local/tmp/.hl_restore_ksu_${uid}.json"
      printf '{"key":"dev.honorlineage.bypasscharge","uid":%s,"stored":true,"allow_su":true,"root":{"use_default":true,"uid":0,"gid":0,"groups":[],"capabilities":[],"selinux_domain":"u:r:ksu:s0","namespace":"inherited","flags":["NO_NEW_PRIVS"]}}\n' "$uid" > "$tmp"
      if "$ksud" profile set "$tmp" >/dev/null 2>&1; then
        cnt=$((cnt + 1))
      fi
      rm -f "$tmp"
    fi
  fi
  [ "$cnt" -gt 0 ] && say "Restored $cnt guest KSU root profile(s)"
}
restore_guest_ksu_profiles

say "Launching guest LineageOS 23.2 container (inner.sh, HL_FORCE_JIT_ZYGOTE=$HL_FORCE_JIT_ZYGOTE)..."
# Normalize memory-only boot reason props so apps never see honorlineage-return
for br_prop in sys.boot.reason sys.boot.reason.last vendor.boot.reason persist.sys.boot.reason.history; do
  case "$(getprop "$br_prop" 2>/dev/null)" in
    *honorlineage*) "$RP" -n "$br_prop" "reboot,userrequested" 2>/dev/null || true ;;
  esac
done

# Apply minimal verified SELinux policy rules before switching to Enforcing post-boot
if [ "$HL_SELINUX_ENFORCING" = "1" ] && [ -x "$KSU_BIN" ] && [ -f "$RT/selinux_rules.txt" ]; then
  if "$KSU_BIN" sepolicy apply "$RT/selinux_rules.txt" >>"$LOG" 2>&1; then
    say "Applied SELinux policy rules from $RT/selinux_rules.txt"
  else
    say "WARN: ksud sepolicy apply failed; keeping Permissive safety"
    HL_SELINUX_ENFORCING=0
  fi
fi
export HL_SELINUX_ENFORCING
HL_ENABLE_SUSFS="${HL_ENABLE_SUSFS:-1}"
export HL_ENABLE_SUSFS

# Optionally load embedded SUSFS Guard LKM into memory for the guest session only
# (never touches ksud feature save or susfs autoload; rules disarmed in return.sh without unloading LKM).
if [ "$HL_ENABLE_SUSFS" = "1" ]; then
  _susfs_ksud="$KSU_BIN"
  [ -x "$_susfs_ksud" ] || _susfs_ksud="/data/adb/ksud"
  if [ ! -e /proc/susfs_hide_mounts ] && [ -x "$_susfs_ksud" ]; then
    _kver=$(uname -r 2>/dev/null || echo "")
    _kmaj_min=$(printf '%s' "$_kver" | sed -n 's/^\([0-9]*\.[0-9]*\)\..*/\1/p')
    _kand=$(printf '%s' "$_kver" | sed -n 's/.*-\(android[0-9]*\)-.*/\1/p')
    if [ -n "$_kand" ] && [ -n "$_kmaj_min" ]; then
      _susfs_kmi="${_kand}-${_kmaj_min}"
    else
      _susfs_kmi="android13-5.15"
    fi
    if "$_susfs_ksud" susfs load --kmi "$_susfs_kmi" >>"$LOG" 2>&1 && [ -e /proc/susfs_hide_mounts ]; then
      printf '1\n' > "$BACKUP/susfs_loaded_by_hl"
      say "Loaded SUSFS Guard LKM ($_susfs_kmi) for guest session"
    else
      say "WARN: SUSFS Guard LKM ($_susfs_kmi) failed to load; continuing without SUSFS"
    fi
  elif [ -e /proc/susfs_hide_mounts ]; then
    say "SUSFS Guard LKM already loaded in kernel"
  fi
fi

# Reset stale Host sys.boot_completed=1 so Guest bootanimation & watchers wait for Guest boot
"$RP" -n sys.boot_completed 0 2>/dev/null || true

cp -f "$RT/inner.sh" "$STAGE/data/inner.sh"
chmod 700 "$STAGE/data/inner.sh"
rm -f "$BACKUP/planned_exit" "$STAGE/guest_logcat.log"* "$STAGE/adb_watchdog.log" "$STAGE/crash_dmesg.log" "$STAGE/crash_logcat_tail.log" 2>/dev/null || true
if [ "${HL_DEBUG_LOGCAT:-0}" = "1" ]; then
  (
    trap - EXIT
    escape_cgroup
    setsid /system/bin/sh -c '
      # hl_logcat
      exec /system/bin/logcat -v threadtime -f "'"$STAGE"'/guest_logcat.log" -r 4096 -n 2
    ' </dev/null >/dev/null 2>&1 &
  )
fi
_auto_ret="${HL_AUTO_RETURN:-1}"
(
  trap - EXIT
  escape_cgroup
  setsid /system/bin/sh -c '
    # hl_session
    /system/bin/unshare -m /system/bin/sh "'"$STAGE"'/data/inner.sh" </dev/null >"'"$STAGE"'/guest_boot.log" 2>&1
    rc=$?
    if [ -f "'"$BACKUP"'/planned_exit" ]; then
      echo "[$(date "+%H:%M:%S")] [failsafe] planned exit (rc=$rc); skipping failsafe" >> "'"$LOG"'"
      exit 0
    fi
    setenforce 0 2>/dev/null || true
    echo "[$(date "+%H:%M:%S")] [failsafe] inner.sh exited (rc=$rc)" >> "'"$LOG"'"
    if [ -f "'"$BACKUP"'/session_active" ]; then
      dmesg | tail -n 120 > "'"$STAGE"'/crash_dmesg.log" 2>&1 || true
      logcat -d -t 250 > "'"$STAGE"'/crash_logcat_tail.log" 2>&1 || true
      setprop sys.usb.config adb 2>/dev/null || true
      setprop ctl.start adbd 2>/dev/null || true
      sleep 3
      if [ -f "'"$BACKUP"'/session_active" ] && [ "'"$_auto_ret"'" = "1" ]; then
        echo "[$(date "+%H:%M:%S")] [failsafe] Auto-returning to MagicOS 10 in-place..." >> "'"$LOG"'"
        HL_RETURN_INPLACE=1 /system/bin/sh "'"$RT"'/return.sh" >> "'"$LOG"'" 2>&1
      fi
    fi
  ' </dev/null >/dev/null 2>&1 &
)
say "Guest container launched. Logs: $STAGE/guest_boot.log"
