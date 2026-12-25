#!/system/bin/sh
# Single-source hardware charging & bypass control for Honor 400 (DNY-NX9).
# Shared by:
#   - Host/runtime CLI:  runtime/hl (bypass / charge), runtime/return.sh (reset-stock)
#   - Guest QS app:      /data/local/hlbin/hl_charge (staged by runtime/prepare.sh)
#
# Subcommands:
#   telemetry
#   status
#   bypass <on|off|toggle> [FAST|BALANCED|SLOW] [--raw]
#   speed  <fast|balanced|slow|FAST|BALANCED|SLOW> [--raw]
#   powersave <on|off> [--raw]
#   reset-stock

set -u

EN_N="/sys/class/hw_power/interface/enable_charger"
TB_N="/sys/class/hw_power/interface/charge_turbo_enable"
TH_N="/sys/class/hw_power/interface/iin_thermal"
USB_ON_N="/sys/class/power_supply/usb/online"
USB_UV_N="/sys/class/power_supply/usb/voltage_now"
USB_MA_N="/sys/class/power_supply/usb/current_now"
BATT_CAP_N="/sys/class/power_supply/battery/capacity"
BATT_TEMP_N="/sys/class/power_supply/battery/temp"
BATT_ST_N="/sys/class/power_supply/battery/status"
BATT_MA_N="/sys/class/power_supply/battery/current_now"
BATT_UV_N="/sys/class/power_supply/battery/voltage_now"
IBUS_N="/sys/class/hw_power/interface/ibus"
VBUS_N="/sys/class/hw_power/interface/vbus"

emit_telemetry() {
  # Single head invocation (1 process instead of ~14 cat/tr subshells)
  head -n 8 \
    "$EN_N" "$TB_N" \
    "$USB_ON_N" "$USB_UV_N" "$USB_MA_N" \
    "$BATT_CAP_N" "$BATT_TEMP_N" "$BATT_ST_N" "$BATT_MA_N" "$BATT_UV_N" \
    "$IBUS_N" "$VBUS_N" 2>/dev/null
}

read_en_flags() {
  _en_byp=0
  _en_hsc0=0
  _en_sc0=0
  _en_lvc0=0
  _en_any0=0
  _en_str=""
  if [ -r "$EN_N" ]; then
    while IFS= read -r _ln; do
      [ -n "$_ln" ] || continue
      if [ -n "$_en_str" ]; then
        _en_str="$_en_str $_ln"
      else
        _en_str="$_ln"
      fi
      case "$_ln" in
        *"dcp 0"*) _en_byp=1; _en_any0=1 ;;
        *"hsc 0"*) _en_hsc0=1; _en_any0=1 ;;
        *"sc 0"*)  _en_sc0=1; _en_any0=1 ;;
        *"lvc 0"*) _en_lvc0=1; _en_any0=1 ;;
      esac
    done < "$EN_N"
  fi
}

print_status() {
  read_en_flags
  _tb=""
  if [ -r "$TB_N" ]; then
    IFS= read -r _tb < "$TB_N" || _tb=""
  fi
  _usb=0; [ -r "$USB_ON_N" ] && { IFS= read -r _usb < "$USB_ON_N" || _usb=0; }
  _uma=0; [ -r "$USB_MA_N" ] && { IFS= read -r _uma < "$USB_MA_N" || _uma=0; }
  _uma=$((_uma / 1000))
  _st="Unknown"; [ -r "$BATT_ST_N" ] && { IFS= read -r _st < "$BATT_ST_N" || _st="Unknown"; }
  _ma=0; [ -r "$BATT_MA_N" ] && { IFS= read -r _ma < "$BATT_MA_N" || _ma=0; }
  _uv=0; [ -r "$BATT_UV_N" ] && { IFS= read -r _uv < "$BATT_UV_N" || _uv=0; }
  _soc="?"; [ -r "$BATT_CAP_N" ] && { IFS= read -r _soc < "$BATT_CAP_N" || _soc="?"; }
  _rt=""; [ -r "$BATT_TEMP_N" ] && { IFS= read -r _rt < "$BATT_TEMP_N" || _rt=""; }
  if [ -n "$_rt" ]; then
    _temp="$((_rt / 10)).$((_rt % 10))C"
  else
    _temp="?"
  fi
  _ib=$(tr '\n' ' ' < "$IBUS_N" 2>/dev/null || echo "")
  _vb=$(tr '\n' ' ' < "$VBUS_N" 2>/dev/null || echo "")
  _byp_lbl="OFF"
  [ "$_en_byp" = "1" ] && _byp_lbl="ON"
  if [ "$_en_hsc0" = "1" ] && [ "$_en_sc0" = "1" ] && [ "$_en_lvc0" = "1" ]; then
    _mode="slow"
  elif [ "$_en_hsc0" = "1" ] && [ "$_en_sc0" = "0" ]; then
    _mode="balanced"
  else
    _mode="fast"
  fi
  echo "mode=${_mode} bypass=${_byp_lbl} usb=${_usb} status=${_st} soc=${_soc}% temp=${_temp} batt_mA=${_ma} batt_uV=${_uv} usb_mA=${_uma} en=${_en_str} tb=${_tb} ibus=${_ib} vbus=${_vb}"
}

normalize_mode() {
  case "${1:-FAST}" in
    slow|SLOW) echo "SLOW" ;;
    balanced|BALANCED) echo "BALANCED" ;;
    *) echo "FAST" ;;
  esac
}

apply_profile() {
  _mode=$(normalize_mode "${1:-FAST}")
  _force="${2:-0}"
  _was_byp="${3:-0}"
  _was_hsc0="${4:-0}"

  case "$_mode" in
    SLOW)
      printf 'default dcp 0\n' > "$TB_N" 2>/dev/null || true
      printf 'default dcp 1#1200\n' > "$TH_N" 2>/dev/null || true
      printf 'default dcp 0#1500\n' > "$TH_N" 2>/dev/null || true
      if [ "$_force" = "1" ] || [ "$_was_byp" = "0" ]; then
        printf 'default dcp 1\n' > "$EN_N" || return 1
        printf 'default hvc 1\n' > "$EN_N" || return 1
        printf 'default lvc 0\n' > "$EN_N" || return 1
        printf 'default sc 0\n' > "$EN_N" || return 1
        printf 'default hsc 0\n' > "$EN_N" || return 1
      fi
      ;;
    BALANCED)
      printf 'default dcp 0\n' > "$TB_N" 2>/dev/null || true
      printf 'default dcp 1#1400\n' > "$TH_N" 2>/dev/null || true
      printf 'default dcp 0#2000\n' > "$TH_N" 2>/dev/null || true
      printf 'default sc 1#6000\n' > "$TH_N" 2>/dev/null || true
      printf 'default sc 0#6000\n' > "$TH_N" 2>/dev/null || true
      printf 'default hsc 1#20000\n' > "$TH_N" 2>/dev/null || true
      printf 'default hsc 0#16000\n' > "$TH_N" 2>/dev/null || true
      if [ "$_force" = "1" ] || [ "$_was_byp" = "0" ]; then
        printf 'default dcp 1\n' > "$EN_N" || return 1
        printf 'default hvc 1\n' > "$EN_N" || return 1
        printf 'default lvc 1\n' > "$EN_N" || return 1
        printf 'default sc 1\n' > "$EN_N" || return 1
        printf 'default hsc 0\n' > "$EN_N" || return 1
      fi
      ;;
    FAST)
      printf 'default dcp 1\n' > "$TB_N" 2>/dev/null || true
      printf 'default dcp 1#1400\n' > "$TH_N" 2>/dev/null || true
      printf 'default dcp 0#2000\n' > "$TH_N" 2>/dev/null || true
      printf 'default sc 1#12400\n' > "$TH_N" 2>/dev/null || true
      printf 'default sc 0#12400\n' > "$TH_N" 2>/dev/null || true
      printf 'default hsc 1#20000\n' > "$TH_N" 2>/dev/null || true
      printf 'default hsc 0#16000\n' > "$TH_N" 2>/dev/null || true
      if [ "$_force" = "1" ] || [ "$_was_byp" = "0" ]; then
        # Force 4:1 HSC renegotiation when upgrading from 2:1 SC (hsc 0)
        if [ "$_force" = "0" ] && [ "$_was_hsc0" = "1" ]; then
          printf 'default sc 0\n' > "$EN_N" 2>/dev/null || true
          printf 'default lvc 0\n' > "$EN_N" 2>/dev/null || true
          sleep 0.6
        fi
        printf 'default all 1\n' > "$EN_N" || return 1
      fi
      ;;
  esac
  return 0
}

finish_out() {
  if [ "${1:-0}" = "1" ]; then
    emit_telemetry
  else
    sleep 1
    print_status
  fi
}

cmd="${1:-status}"
[ "$#" -gt 0 ] && shift

case "$cmd" in
  telemetry)
    [ -e "$EN_N" ] || exit 3
    emit_telemetry
    ;;
  status)
    [ -e "$EN_N" ] || { echo "hl_charge: missing $EN_N" >&2; exit 3; }
    print_status
    ;;
  bypass)
    [ -e "$EN_N" ] || exit 3
    sub="${1:-status}"
    mode="FAST"
    raw=0
    shift 2>/dev/null || true
    for _arg in "$@"; do
      case "$_arg" in
        --raw) raw=1 ;;
        *) mode="$_arg" ;;
      esac
    done
    read_en_flags
    _usb=0; [ -r "$USB_ON_N" ] && { IFS= read -r _usb < "$USB_ON_N" || _usb=0; }
    case "$sub" in
      status)
        print_status
        ;;
      on)
        if [ "$_usb" != "1" ]; then
          echo "USB not connected" >&2
          exit 2
        fi
        printf 'default all 0\n' > "$EN_N" || exit 1
        finish_out "$raw"
        ;;
      off)
        apply_profile "$mode" 1 "$_en_byp" "$_en_hsc0" || exit 1
        finish_out "$raw"
        ;;
      toggle)
        if [ "$_en_byp" = "1" ]; then
          apply_profile "$mode" 1 "$_en_byp" "$_en_hsc0" || exit 1
        else
          if [ "$_usb" != "1" ]; then
            echo "USB not connected" >&2
            exit 2
          fi
          printf 'default all 0\n' > "$EN_N" || exit 1
        fi
        finish_out "$raw"
        ;;
      *)
        echo "Usage: hl_charge bypass <on|off|toggle|status> [FAST|BALANCED|SLOW] [--raw]" >&2
        exit 1
        ;;
    esac
    ;;
  speed)
    [ -e "$EN_N" ] || exit 3
    mode="${1:-FAST}"
    raw=0
    [ "${2:-}" = "--raw" ] && raw=1
    read_en_flags
    apply_profile "$mode" 0 "$_en_byp" "$_en_hsc0" || exit 1
    finish_out "$raw"
    ;;
  powersave)
    sub="${1:-off}"
    raw=0
    [ "${2:-}" = "--raw" ] && raw=1
    case "$sub" in
      on|1)  cmd power set-mode 1 >/dev/null 2>&1 || exit 1 ;;
      off|0) cmd power set-mode 0 >/dev/null 2>&1 || exit 1 ;;
      *) echo "Usage: hl_charge powersave <on|off> [--raw]" >&2; exit 1 ;;
    esac
    if [ "$raw" = "1" ]; then
      emit_telemetry
    else
      print_status
    fi
    ;;
  reset-stock)
    if [ -w "$TH_N" ]; then
      printf 'default dcp 1#1400\n' > "$TH_N" 2>/dev/null || true
      printf 'default dcp 0#2000\n' > "$TH_N" 2>/dev/null || true
      printf 'default sc 1#12400\n' > "$TH_N" 2>/dev/null || true
      printf 'default sc 0#12400\n' > "$TH_N" 2>/dev/null || true
      printf 'default hsc 1#20000\n' > "$TH_N" 2>/dev/null || true
      printf 'default hsc 0#16000\n' > "$TH_N" 2>/dev/null || true
    fi
    if [ -w "$TB_N" ]; then
      printf 'default dcp 0\n' > "$TB_N" 2>/dev/null || true
    fi
    read_en_flags
    if [ "$_en_any0" = "1" ] && [ -w "$EN_N" ]; then
      printf 'default all 1\n' > "$EN_N" 2>/dev/null || true
    fi
    ;;
  *)
    echo "Usage: hl_charge <telemetry|status|bypass|speed|powersave|reset-stock> ..." >&2
    exit 1
    ;;
esac
