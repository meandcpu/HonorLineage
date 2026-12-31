#!/system/bin/sh
# honorlineage return.sh — Safe return from LineageOS GSI back to MagicOS host.
# Default mode: clean reboot after restoring host persistent_properties, KSU allowlist,
# and SELinux (100% deterministic). Experimental in-place return is opt-in (HL_RETURN_INPLACE=1).
set -u

STAGE="${HL_STAGE:-/data/local/tmp/honorlineage}"
GDATA="${HL_DATA_DIR:-$STAGE/data}"
RT="${HL_RT:-$STAGE/runtime}"
BACKUP="$STAGE/host_backup"
LOG="$STAGE/return.log"
LOCK_DIR="$STAGE/.hl.lock"
BB="${BB:-/data/adb/ksu/bin/busybox}"
RP="${RP:-/data/adb/ksu/bin/resetprop}"
[ -x "$BB" ] || BB=$(command -v busybox 2>/dev/null || echo busybox)
[ -x "$RP" ] || RP=$(command -v resetprop 2>/dev/null || echo "")

say() { echo "[$(date '+%H:%M:%S')] [return] $*" | tee -a "$LOG"; }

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
    if [ "$tries" -ge 30 ]; then
      say "ERROR: timed out waiting for $LOCK_DIR (pid=${lpid:-unknown})"
      exit 1
    fi
    sleep 0.5
  done
  printf '%s\n' "$$" > "$LOCK_DIR/pid" 2>/dev/null || true
  printf '%s\n' "$cboot" > "$LOCK_DIR/boot_id" 2>/dev/null || true
  trap 'rm -rf "$LOCK_DIR" 2>/dev/null || true' EXIT
}

trap '' HUP
echo $$ > /sys/fs/cgroup/cgroup.procs 2>/dev/null || echo $$ > /dev/cpuset/cgroup.procs 2>/dev/null || true
acquire_lock

# Preserve Guest (uid >= 15000) KernelSU Next root profiles before MagicOS restarts:
# KernelSU's kernel-side prune_allowlist deletes Guest UIDs when Host packages.list is active.
save_guest_ksu_profiles() {
  if [ "$GDATA" != "$STAGE/data" ]; then
    say "Non-default HL_DATA_DIR=$GDATA; skipping real guest_ksu_profiles save"
    return 0
  fi
  local ksud="${KSU_BIN:-/data/adb/ksu/bin/ksud}"
  [ -x "$ksud" ] || ksud="/data/adb/ksud"
  local plist="$GDATA/system/packages.list"
  local allowlist="/data/adb/ksu/.allowlist"
  local pdir="$STAGE/guest_ksu_profiles"
  local tmpdir="$pdir.tmp"
  local cands="" existing="" pkg="" uid="" cnt=0 checked=0 errors=0 pruned=0 f="" b=""
  [ -x "$ksud" ] && [ -r "$plist" ] && [ -r "$allowlist" ] || return 0
  existing=$(for f in "$pdir"/*.json; do [ -f "$f" ] && basename "$f" .json; done 2>/dev/null)
  cands=$( { tr -cs 'A-Za-z0-9._' '\n' < "$allowlist" 2>/dev/null; printf '%s\n' "$existing"; } | grep -v '^$' | sort -u )
  [ -n "$cands" ] || return 0
  rm -rf "$tmpdir"
  mkdir -p "$tmpdir"
  while read -r pkg uid _; do
    [ -n "$pkg" ] && [ -n "$uid" ] || continue
    case "$uid" in
      ''|*[!0-9]*) continue ;;
    esac
    [ "$uid" -ge 15000 ] || continue
    if printf '%s\n' "$cands" | grep -qxF "$pkg"; then
      checked=$((checked + 1))
      if "$ksud" profile get --uid "$uid" "$pkg" > "$tmpdir/${pkg}.json.part" 2>/dev/null && \
         grep -Eq '"allow_su":[[:space:]]*(true|false)' "$tmpdir/${pkg}.json.part"; then
        if grep -q '"allow_su":[[:space:]]*true' "$tmpdir/${pkg}.json.part"; then
          mv -f "$tmpdir/${pkg}.json.part" "$tmpdir/${pkg}.json"
          cnt=$((cnt + 1))
        else
          rm -f "$tmpdir/${pkg}.json.part"
        fi
      else
        errors=$((errors + 1))
        rm -f "$tmpdir/${pkg}.json.part"
      fi
    fi
  done < "$plist"
  if [ "$errors" -eq 0 ] && [ "$checked" -gt 0 ]; then
    mkdir -p "$pdir"
    if [ "$cnt" -gt 0 ]; then
      cp -f "$tmpdir"/*.json "$pdir/" 2>/dev/null || {
        say "WARN: failed to copy guest KSU profiles; preserved existing backups"
        rm -rf "$tmpdir"
        return 0
      }
    fi
    for f in "$pdir"/*.json; do
      [ -f "$f" ] || continue
      b=$(basename "$f")
      if [ ! -f "$tmpdir/$b" ]; then
        rm -f "$f" && pruned=$((pruned + 1))
      fi
    done
    if [ "$pruned" -gt 0 ]; then
      say "Saved $cnt guest KSU root profile(s) to $pdir (pruned $pruned stale)"
    else
      say "Saved $cnt guest KSU root profile(s) to $pdir"
    fi
  elif [ "$cnt" -gt 0 ]; then
    mkdir -p "$pdir"
    cp -f "$tmpdir"/*.json "$pdir/" 2>/dev/null || true
    say "WARN: guest KSU scan incomplete (checked=$checked errors=$errors); updated $cnt profile(s) and preserved existing backups"
  else
    say "WARN: guest KSU scan skipped/incomplete (checked=$checked errors=$errors); preserved existing backups"
  fi
  rm -rf "$tmpdir"
}
save_guest_ksu_profiles

restore_orig_prop() {
  local key="$1" fname="$2" fallback="${3:-}" val=""
  [ -x "$RP" ] || return 0
  if [ -f "$BACKUP/$fname" ]; then
    val=$(cat "$BACKUP/$fname" 2>/dev/null || echo "")
    if [ "$val" = "UNSET" ]; then
      "$RP" --delete "$key" 2>/dev/null || true
    elif [ -n "$val" ]; then
      "$RP" -n "$key" "$val" 2>/dev/null || true
    fi
  elif [ -n "$fallback" ]; then
    "$RP" -n "$key" "$fallback" 2>/dev/null || true
  fi
}

restore_host_files() {
  # Only restore persistent_properties; keep /data/adb/ksu/.allowlist intact so Guest (uid 15000+)
  # and Host (uid 10000+) root grants both survive hl back <-> hl up cleanly without colliding.
  for p in /data/property/persistent_properties; do
    if [ -f "$BACKUP/snap$p" ]; then
      cp -a "$BACKUP/snap$p" "$p" 2>/dev/null || true
    fi
  done
  if [ -f "$BACKUP/orig_hosts_bind_src" ]; then
    HOSTS_SRC=$(cat "$BACKUP/orig_hosts_bind_src" 2>/dev/null || true)
    if [ -n "$HOSTS_SRC" ] && [ -f "$HOSTS_SRC" ] && ! awk '$5 == "/system/etc/hosts" {f=1} END{exit !f}' /proc/1/mountinfo 2>/dev/null; then
      "$BB" mount --bind "$HOSTS_SRC" /system/etc/hosts 2>/dev/null || true
    fi
    rm -f "$BACKUP/orig_hosts_bind_src"
  fi
  if [ -s "$BACKUP/orig_sdk_full" ] && [ -x "$RP" ]; then
    "$RP" -n ro.build.version.sdk_full "$(cat "$BACKUP/orig_sdk_full")" 2>/dev/null || true
  fi
  restore_orig_prop ro.telephony.default_network orig_default_network "65"
  restore_orig_prop ro.surface_flinger.set_touch_timer_ms orig_sf_touch_timer "200"
  restore_orig_prop ro.surface_flinger.set_idle_timer_ms orig_sf_idle_timer ""
  restore_orig_prop debug.sf.disable_client_composition_cache orig_sf_disable_ccc "1"
  restore_orig_prop ro.surface_flinger.uclamp.min orig_sf_uclamp_min ""
  restore_orig_prop dalvik.vm.dex2oat-flags orig_dex2oat_flags "--inline-max-code-units=0"
  restore_orig_prop dalvik.vm.usap_pool_enabled orig_usap_pool "false"
  restore_orig_prop dalvik.vm.madvise.odexfile.size orig_madvise_odex ""
  restore_orig_prop dalvik.vm.madvise.vdexfile.size orig_madvise_vdex ""
  restore_orig_prop log.tag.APM_AudioPolicyManager orig_log_apm ""
  restore_orig_prop log.tag.SDM orig_log_sdm ""
  restore_orig_prop log.tag.CLSTC orig_log_clstc ""
  restore_orig_prop log.tag.gsl orig_log_gsl ""
  restore_orig_prop log.tag.AGM orig_log_agm ""
  restore_orig_prop log.tag.PAL orig_log_pal ""
  restore_orig_prop log.tag.ALS_UD_ALGO orig_log_als_ud ""
  restore_orig_prop log.tag.sensors-hal orig_log_sensors_hal ""
  restore_orig_prop log.tag.sensors orig_log_sensors ""
  restore_orig_prop log.tag.aptouch_daemon orig_log_aptouch ""
  restore_orig_prop log.tag.android.system.suspend-service orig_log_suspend ""
  restore_orig_prop log.tag.afehal orig_log_afehal ""
  [ -e /sys/class/kgsl/kgsl-3d0/min_pwrlevel ] && chmod 0644 /sys/class/kgsl/kgsl-3d0/min_pwrlevel 2>/dev/null || true
  restore_orig_prop ro.product.brand_for_attestation orig_att_brand ""
  restore_orig_prop ro.product.device_for_attestation orig_att_device ""
  restore_orig_prop ro.product.name_for_attestation orig_att_name ""
  restore_orig_prop ro.product.manufacturer_for_attestation orig_att_manufacturer ""
  restore_orig_prop ro.product.model_for_attestation orig_att_model ""
  if [ -s "$BACKUP/orig_vm_swappiness" ] && [ -w /proc/sys/vm/swappiness ]; then
    cat "$BACKUP/orig_vm_swappiness" > /proc/sys/vm/swappiness 2>/dev/null || true
  elif [ -w /proc/sys/vm/swappiness ]; then
    echo 100 > /proc/sys/vm/swappiness 2>/dev/null || true
  fi
  if [ -s "$BACKUP/orig_vm_vfs_cache_pressure" ] && [ -w /proc/sys/vm/vfs_cache_pressure ]; then
    cat "$BACKUP/orig_vm_vfs_cache_pressure" > /proc/sys/vm/vfs_cache_pressure 2>/dev/null || true
  elif [ -w /proc/sys/vm/vfs_cache_pressure ]; then
    echo 100 > /proc/sys/vm/vfs_cache_pressure 2>/dev/null || true
  fi
  if [ -s "$BACKUP/orig_udfp_enable" ] && [ -w /sys/touchscreen/udfp_enable ]; then
    cat "$BACKUP/orig_udfp_enable" > /sys/touchscreen/udfp_enable 2>/dev/null || true
  fi
  [ -x "$RP" ] && "$RP" --delete qemu.hw.mainkeys 2>/dev/null || true
  for p in persist.dbg.ims_volte_enable persist.dbg.volte_avail_ovr persist.dbg.vt_avail_ovr persist.dbg.wfc_avail_ovr persist.sys.phh.ims.caf persist.vendor.camera.privapp.list ro.com.google.gmsversion zygote.zygote_next.server_ready; do
    [ -x "$RP" ] && "$RP" --delete "$p" 2>/dev/null || true
  done
  if [ -e /proc/susfs_hide_mounts ] || [ -f "$BACKUP/susfs_loaded_by_hl" ]; then
    [ -w /proc/susfs_avc_spoof ] && echo 0 > /proc/susfs_avc_spoof 2>/dev/null || true
    [ -w /proc/susfs_hide_modules ] && echo clear > /proc/susfs_hide_modules 2>/dev/null || true
    [ -w /proc/susfs_path ] && echo clear > /proc/susfs_path 2>/dev/null || true
    [ -w /proc/susfs_hide_mounts ] && echo reset > /proc/susfs_hide_mounts 2>/dev/null || true
    rm -f "$BACKUP/susfs_loaded_by_hl"
    say "Disarmed guest SUSFS rules (kept LKM loaded in pass-through to prevent unload panic)"
  fi
  if [ -e "$RT/hl_charge.sh" ]; then
    sh "$RT/hl_charge.sh" reset-stock >/dev/null 2>&1 || true
    echo "0" > "$STAGE/state/bypass_charging" 2>/dev/null || true
    say "Restored normal charging & stock speed defaults (hl_charge.sh)"
  else
    if [ -w /sys/class/hw_power/interface/iin_thermal ]; then
      printf 'default dcp 1#1400\n' > /sys/class/hw_power/interface/iin_thermal 2>/dev/null || true
      printf 'default dcp 0#2000\n' > /sys/class/hw_power/interface/iin_thermal 2>/dev/null || true
      printf 'default sc 1#12400\n' > /sys/class/hw_power/interface/iin_thermal 2>/dev/null || true
      printf 'default sc 0#12400\n' > /sys/class/hw_power/interface/iin_thermal 2>/dev/null || true
      printf 'default hsc 1#20000\n' > /sys/class/hw_power/interface/iin_thermal 2>/dev/null || true
      printf 'default hsc 0#16000\n' > /sys/class/hw_power/interface/iin_thermal 2>/dev/null || true
    fi
    if [ -w /sys/class/hw_power/interface/charge_turbo_enable ]; then
      printf 'default dcp 0\n' > /sys/class/hw_power/interface/charge_turbo_enable 2>/dev/null || true
    fi
    _bypass_en=$(cat /sys/class/hw_power/interface/enable_charger 2>/dev/null | tr '\n' ' ')
    _bypass_flag=$(cat "$STAGE/state/bypass_charging" 2>/dev/null || echo 0)
    case "$_bypass_en" in
      *"dcp 0"*|*"hsc 0"*|*"sc 0"*|*"lvc 0"*) _bypass_active=1 ;;
      *) _bypass_active=0 ;;
    esac
    if [ "$_bypass_active" = "1" ] || [ "$_bypass_flag" = "1" ]; then
      if [ -w /sys/class/hw_power/interface/enable_charger ]; then
        printf 'default all 1\n' > /sys/class/hw_power/interface/enable_charger 2>/dev/null || true
      fi
      echo "0" > "$STAGE/state/bypass_charging" 2>/dev/null || true
      say "Restored normal charging & stock speed defaults"
    fi
  fi
  ORIG_SE=$(cat "$BACKUP/orig_selinux" 2>/dev/null || echo Enforcing)
  [ "$ORIG_SE" = "Enforcing" ] && setenforce 1 2>/dev/null || true
  case "$(getprop sys.usb.config 2>/dev/null)" in
    *adb*) ;;
    *) setprop sys.usb.config adb 2>/dev/null || true ;;
  esac
}

clean_reboot() {
  say "CLEAN REBOOT: $*"
  restore_host_files
  [ -w /proc/hangdetect/userpet_disable ] && echo 0 > /proc/hangdetect/userpet_disable 2>/dev/null || true
  [ -w /sys/kernel/hungtask/enable ] && echo on > /sys/kernel/hungtask/enable 2>/dev/null || true
  [ -w /sys/kernel/hungtask/ctl_hung_task_panic ] && echo on > /sys/kernel/hungtask/ctl_hung_task_panic 2>/dev/null || true
  rm -f "$BACKUP/session_active"
  sync
  setprop sys.powerctl reboot,honorlineage-return 2>/dev/null || "$BB" reboot -f
  exit 0
}

say "Starting return to MagicOS (inplace=${HL_RETURN_INPLACE:-0}, guest_only=${HL_GUEST_ONLY:-0}, data=$GDATA)..."
mkdir -p "$BACKUP"
touch "$BACKUP/planned_exit"
rm -f "$BACKUP/session_active" "$GDATA/guest_audio.flag" "$GDATA/guest_camera.flag" "$GDATA/guest_media.flag"

# 1. Fast single-pass kill of Guest processes & watchdogs (<1s, zero false positives on Host HALs/kthreads)
HOST_ROOT_INO=$(stat -L -c '%d:%i' /proc/1/root 2>/dev/null || echo "")
ORIG_VOLD=$(cat "$BACKUP/host_vold.pid" 2>/dev/null || echo "")
ADBD_PIDS=" $(pidof adbd 2>/dev/null || true) "

kill_guest_batch() {
  local label="${1:-pass}" pids="" cand="" cnt=0
  if [ -n "$HOST_ROOT_INO" ]; then
    for cand in $(stat -L -c '%d:%i %n' /proc/[0-9]*/root 2>/dev/null | awk -v hr="$HOST_ROOT_INO" '$1 != hr && $2 ~ /^\/proc\/[0-9]+\/root$/ { sub("^/proc/", "", $2); sub("/root$", "", $2); print $2 }'); do
      [ "$cand" = "1" ] || [ "$cand" = "2" ] || [ "$cand" = "$$" ] || [ "$cand" = "$PPID" ] || [ "$cand" = "$ORIG_VOLD" ] && continue
      case "$ADBD_PIDS" in *" $cand "*) continue ;; esac
      pids="$pids $cand"
      cnt=$((cnt + 1))
    done
  fi
  [ -n "$pids" ] && kill -9 $pids 2>/dev/null || true
  say "Killed $cnt guest process(es) in $label"
}

_helper_pids=""
for _hp in $(ps -A -o PID,ARGS 2>/dev/null | grep -E 'hl_watchdogs|hl_logcat|hl_session|honorlineage/data[^/]*/inner\.sh|guest_logcat\.log|zygote_exec|zygote_next|zygisk-ns64|zygiskd64|hlinstld|gvld' | grep -v grep | awk '{print $1}'); do
  [ "$_hp" = "1" ] || [ "$_hp" = "2" ] || [ "$_hp" = "$$" ] || [ "$_hp" = "$PPID" ] || [ "$_hp" = "$ORIG_VOLD" ] && continue
  case "$ADBD_PIDS" in *" $_hp "*) continue ;; esac
  _helper_pids="$_helper_pids $_hp"
done
[ -n "$_helper_pids" ] && kill -9 $_helper_pids 2>/dev/null || true
kill -9 $(pidof zygote_next 2>/dev/null) 2>/dev/null || true
rm -f /dev/socket/zygote_next 2>/dev/null || true
kill_guest_batch "pass 1"
sleep 1

# 2. Isolate (rprivate) and unmount Guest KSU module binds (in Host ns) & all stage mounts (AGENTS.md Rule 3)
for _ksub in modules modules_update ksu/module_configs; do
  if awk -v p="/data/adb/$_ksub" '$5==p && $0 ~ /honorlineage/ {f=1} END{exit !f}' /proc/self/mountinfo 2>/dev/null; then
    "$BB" mount --make-private "/data/adb/$_ksub" 2>/dev/null || true
    "$BB" umount -l "/data/adb/$_ksub" 2>/dev/null || true
  fi
done
for pass in 1 2; do
  for m in $(awk -v p="$STAGE/" 'index($5, p)==1 {print $5}' /proc/self/mountinfo | sort -r); do
    "$BB" mount --make-rprivate "$m" 2>/dev/null || true
    "$BB" umount -l "$m" 2>/dev/null || true
  done
  [ "$pass" = "1" ] && sleep 1
done

# 2b. Second fast sweep for any lingering non-host-ns process holding $STAGE/ mounts (e.g. .qtidataservices)
kill_guest_batch "pass 2"
sleep 1
for l in $("$BB" losetup -a 2>/dev/null | grep -E "honorlineage/(system\.raw|system_ext\.raw|apex\.raw|guest_mods\.raw|apex_payloads/|apex_unpacked/)" | cut -d: -f1); do
  "$BB" losetup -d "$l" 2>/dev/null || true
done

# 2c. Direct Guest-to-Guest reload path: keep host_backup/snap, host_vold.pid & SUSFS LKM intact; skip MagicOS restart
if [ "${HL_GUEST_ONLY:-0}" = "1" ]; then
  CUR_VOLD=$(pidof vold 2>/dev/null || echo "")
  if [ -z "$ORIG_VOLD" ] || [ "$CUR_VOLD" != "$ORIG_VOLD" ]; then
    clean_reboot "host vold pid mismatch during guest-only reload ($ORIG_VOLD -> $CUR_VOLD)"
  fi
  if grep -q "$STAGE/" /proc/self/mountinfo 2>/dev/null; then
    awk -v p="$STAGE/" 'index($5, p)==1 {print "  leftover: " $5}' /proc/self/mountinfo | tee -a "$LOG"
    clean_reboot "stage mounts still present during guest-only reload"
  fi
  say "Guest-only teardown complete."
  exit 0
fi

# 3. Default safe path: clean reboot back to 100% stock MagicOS host
if [ "${HL_RETURN_INPLACE:-0}" != "1" ]; then
  clean_reboot "default safe reboot return"
fi

# 4. Experimental in-place return (only when HL_RETURN_INPLACE=1)
restore_host_files
ORIG_VOLD=$(cat "$BACKUP/host_vold.pid" 2>/dev/null || echo "")
CUR_VOLD=$(pidof vold 2>/dev/null || echo "")
if [ -z "$ORIG_VOLD" ] || [ "$CUR_VOLD" != "$ORIG_VOLD" ]; then
  clean_reboot "host vold pid changed ($ORIG_VOLD -> $CUR_VOLD)"
fi
if grep -q "$STAGE/" /proc/self/mountinfo 2>/dev/null; then
  awk -v p="$STAGE/" 'index($5, p)==1 {print "  leftover: " $5}' /proc/self/mountinfo | tee -a "$LOG"
  clean_reboot "stage mounts still present"
fi

say "In-place Gate A passed. Restarting MagicOS framework..."
setprop ctl.restart vendor.qti.hardware.display.composer 2>/dev/null || true
sleep 1
setprop ctl.start surfaceflinger 2>/dev/null || true
setprop ctl.start AGPService 2>/dev/null || true
setprop ctl.start rendercomposer 2>/dev/null || true
setprop ctl.start audioserver 2>/dev/null || true
setprop ctl.start cameraserver 2>/dev/null || true
[ "$(getprop msc.servicehost.needstartprocess 2>/dev/null)" = "true" ] && setprop ctl.start HwServiceHost 2>/dev/null || true
setprop ctl.start media 2>/dev/null || true
setprop ctl.start wificond 2>/dev/null || true
for svc in dubaid hiview distributedfiledaemon hwpged powerlogd emcomd iGraphicsservice qsguard hisecd traced traced_probes incidentd inotifywait vendor.honor.hwhiview hwhiview-hal-1-0 virtualcamera-hal-service face_hal vendor.qcc-vendor qccsyshal@1.2-service vendor.qwesd aoservice hw_diag_server mdlogserviceaidl distributed_net aiservice hwupdate-hal-1-0 kds-hal-1-0; do
  setprop ctl.start "$svc" 2>/dev/null || true
done
# Refresh host netd cleanly so MagicOS 11 ConnectivityService gets a fresh IDnsResolver
# (avoids UnsupportedOperationException: Already called by AID_SYSTEM on in-place return).
setprop ctl.stop netd 2>/dev/null || true
sleep 1
setprop ctl.start netd 2>/dev/null || true
sleep 1
setprop ctl.start zygote 2>/dev/null || true

i=0
while [ $i -lt 45 ]; do
  if pidof system_server >/dev/null 2>&1; then
    say "MagicOS system_server restored in-place (pid=$(pidof system_server))."
    j=0
    while [ $j -lt 20 ]; do
      [ "$(getprop service.bootanim.exit 2>/dev/null)" = "1" ] && break
      sleep 1
      j=$((j + 1))
    done
    [ -w /proc/hangdetect/userpet_disable ] && echo 0 > /proc/hangdetect/userpet_disable 2>/dev/null || true
    [ -w /sys/kernel/hungtask/enable ] && echo on > /sys/kernel/hungtask/enable 2>/dev/null || true
    [ -w /sys/kernel/hungtask/ctl_hung_task_panic ] && echo on > /sys/kernel/hungtask/ctl_hung_task_panic 2>/dev/null || true
    exit 0
  fi
  sleep 1
  i=$((i + 1))
done

clean_reboot "MagicOS system_server did not start within 45s"
