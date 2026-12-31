#!/system/bin/sh
# hl_menu.sh — Lightweight Termux control menu for HonorLineage (Guest <-> Host).
set -u
export PATH="/system/bin:/system/xbin"
unset LD_PRELOAD LD_LIBRARY_PATH

STAGE="${HL_STAGE:-/data/local/tmp/honorlineage}"
RT="$STAGE/runtime"
BACKUP="$STAGE/host_backup"

# Ensure root
if [ "$(id -u)" != "0" ]; then
  exec /system/bin/su -c "nsenter -t 1 -m -- /system/bin/sh $RT/hl_menu.sh"
fi

# Ensure Host mount namespace so $STAGE/runtime is visible
if [ ! -d "$RT" ]; then
  exec nsenter -t 1 -m -- /system/bin/sh "$RT/hl_menu.sh"
fi

is_guest_active() {
  [ -f "$BACKUP/session_active" ] || return 1
  if [ -n "$(/system/bin/timeout 3 /system/bin/dumpsys --pid hlinstld 2>/dev/null | tr -dc '0-9')" ]; then
    return 0
  fi
  local _ss _r1 _rs
  _ss=$(pidof system_server 2>/dev/null | awk '{print $1}')
  if [ -n "$_ss" ]; then
    _r1=$(stat -Lc '%d:%i' /proc/1/root 2>/dev/null || true)
    _rs=$(stat -Lc '%d:%i' "/proc/$_ss/root" 2>/dev/null || true)
    if [ -n "$_r1" ] && [ -n "$_rs" ] && [ "$_r1" != "$_rs" ]; then
      return 0
    fi
  fi
  return 1
}

read_summary() {
  local bat_cap="?" bat_raw="" bat_temp="?" susfs="off" susfs_hid=""
  if [ -r /sys/class/power_supply/battery/capacity ]; then
    bat_cap=$(cat /sys/class/power_supply/battery/capacity 2>/dev/null || echo "?")
  fi
  if [ -r /sys/class/power_supply/battery/temp ]; then
    bat_raw=$(cat /sys/class/power_supply/battery/temp 2>/dev/null || echo "")
    if [ -n "$bat_raw" ]; then
      bat_temp="$((bat_raw / 10)).$((bat_raw % 10))°C"
    fi
  fi
  if [ -e /proc/susfs_hide_mounts ]; then
    susfs_hid=$(sed -n 's/.*hidden_by_identity=\([0-9]*\).*/\1/p' /proc/susfs_hide_mounts 2>/dev/null | head -n 1)
    susfs="on(${susfs_hid:-0})"
  fi
  printf 'Battery: %s%% (%s) | SUSFS: %s\n' "$bat_cap" "$bat_temp" "$susfs"
}

confirm_action() {
  local prompt="$1" ans=""
  printf '%s [y/N]: ' "$prompt"
  read -r ans || return 1
  case "$ans" in
    y|Y|yes|YES) return 0 ;;
    *) echo "Cancelled."; return 1 ;;
  esac
}

show_status_and_mods() {
  echo ""
  /system/bin/sh "$RT/hl" status
  echo ""
  /system/bin/sh "$RT/hl" mods
  echo ""
  printf 'Press Enter to continue...'
  read -r _ || true
}

get_host_os_name() {
  local mv=""
  mv=$(getprop ro.build.version.magic 2>/dev/null | sed -n 's/MagicOS_\([0-9]*\).*/\1/p')
  if [ -n "$mv" ]; then
    echo "MagicOS $mv"
  else
    echo "MagicOS"
  fi
}

get_guest_os_name() {
  local sdk=""
  sdk=$(sed -n 's/^ro\.build\.version\.sdk=//p' "$STAGE/build_prop_clean" 2>/dev/null | tail -n 1)
  if [ -z "$sdk" ] && [ -r "$STAGE/rootfs/system/build.prop" ]; then
    sdk=$(sed -n 's/^ro\.build\.version\.sdk=//p' "$STAGE/rootfs/system/build.prop" 2>/dev/null | tail -n 1)
  fi
  case "$sdk" in
    37) echo "LineageOS 24.0" ;;
    36) echo "LineageOS 23.2" ;;
    *)  echo "LineageOS" ;;
  esac
}

while true; do
  clear 2>/dev/null || true
  HOST_OS="$(get_host_os_name)"
  GUEST_OS="$(get_guest_os_name)"
  if is_guest_active; then
    echo "========================================"
    echo "  HonorLineage Control Menu"
    echo "  Active OS: $GUEST_OS (Guest)"
    echo "  $(read_summary)"
    echo "========================================"
    echo "  1) Reload Guest (~60-75s, keeps temp root & modules)"
    echo "  2) Return to MagicOS (~15-20s, keeps temp root)"
    echo "  3) Full Reboot (stock MagicOS, resets temp root)"
    echo "  4) Status & Modules"
    echo "  0) Exit"
    echo "----------------------------------------"
    printf 'Choice: '
    read -r choice || exit 0
    case "$choice" in
      1)
        if confirm_action "Reload Guest ($GUEST_OS)?"; then
          /system/bin/sh "$RT/hl" reload
          echo "Screen will turn off and restart in a few seconds. Termux may close."
          exit 0
        fi
        sleep 1
        ;;
      2)
        if confirm_action "Return to $HOST_OS while keeping temp root?"; then
          /system/bin/sh "$RT/hl" back
          echo "Screen will turn off and return to $HOST_OS (~15-20s)."
          exit 0
        fi
        sleep 1
        ;;
      3)
        if confirm_action "Perform a FULL reboot? (Temp root will be reset!)"; then
          /system/bin/sh "$RT/hl" reboot
          echo "Rebooting into stock $HOST_OS."
          exit 0
        fi
        sleep 1
        ;;
      4)
        show_status_and_mods
        ;;
      0|q|Q)
        exit 0
        ;;
      *)
        echo "Invalid choice: $choice"
        sleep 1
        ;;
    esac
  else
    echo "========================================"
    echo "  HonorLineage Control Menu"
    echo "  Active OS: $HOST_OS (Host)"
    echo "  $(read_summary)"
    echo "========================================"
    echo "  1) Switch to $GUEST_OS (~30-45s)"
    echo "  2) Status & Modules"
    echo "  3) Full Reboot (stock $HOST_OS, resets temp root)"
    echo "  0) Exit"
    echo "----------------------------------------"
    printf 'Choice: '
    read -r choice || exit 0
    case "$choice" in
      1)
        if confirm_action "Switch to $GUEST_OS?"; then
          /system/bin/sh "$RT/hl" up
          echo "Screen will turn off and boot into $GUEST_OS (~30-45s)."
          exit 0
        fi
        sleep 1
        ;;
      2)
        show_status_and_mods
        ;;
      3)
        if confirm_action "Perform a FULL reboot? (Temp root will be reset!)"; then
          /system/bin/sh "$RT/hl" reboot
          echo "Rebooting into stock MagicOS."
          exit 0
        fi
        sleep 1
        ;;
      0|q|Q)
        exit 0
        ;;
      *)
        echo "Invalid choice: $choice"
        sleep 1
        ;;
    esac
  fi
done
