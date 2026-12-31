#!/usr/bin/env bash
# Deploy built HonorLineage artifacts to a temp-rooted Honor 400 (DNY-NX9).
set -euo pipefail

BASE="$(cd "$(dirname "$0")" && pwd)"
STAGE="/data/local/tmp/honorlineage"
SKIP_GSI=0
FORCE_GSI=0

usage() {
  cat <<'EOF'
Usage: ./deploy.sh [OPTIONS]

Options:
  --skip-gsi   Skip pushing gsi/system.raw (useful when updating only runtime/out)
  --force-gsi  Force re-pushing gsi/system.raw even if size and SHA-256 match
  -h, --help   Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --skip-gsi) SKIP_GSI=1 ;;
    --force-gsi) FORCE_GSI=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
  shift
done

[ -f "$BASE/config.env" ] && . "$BASE/config.env"

if [ ! -f "$BASE/out/manifest.sha256" ]; then
  echo "ERROR: out/manifest.sha256 not found. Run ./build.sh first." >&2
  exit 1
fi

echo "==> Verifying local out/manifest.sha256"
(cd "$BASE/out" && sha256sum -c manifest.sha256)

echo "==> Checking ADB connection and temp root"
adb get-state >/dev/null
ROOT_ID="$(adb shell "su -c id" 2>/dev/null || true)"
if ! echo "$ROOT_ID" | grep -q "uid=0"; then
  echo "ERROR: root check failed (got: $ROOT_ID)" >&2
  echo "       Ensure Sesame Root + KernelSU Next temp root is active and shell has su permission." >&2
  exit 1
fi
echo "    Root OK: $ROOT_ID"

echo "==> Preparing device staging directories under $STAGE"
adb shell "su -c 'mkdir -p $STAGE/runtime $STAGE/out $STAGE/data $STAGE/host_backup $STAGE/guest_ksu_profiles'"

echo "==> Pushing runtime/ scripts"
for f in "$BASE/runtime/"*; do
  [ -f "$f" ] || continue
  bn="$(basename "$f")"
  adb push "$f" "$STAGE/runtime/$bn" >/dev/null
done
adb shell "su -c 'chmod 755 $STAGE/runtime/hl $STAGE/runtime/hl_charge.sh $STAGE/runtime/hl_menu.sh $STAGE/runtime/inner.sh $STAGE/runtime/prepare.sh $STAGE/runtime/return.sh $STAGE/runtime/switch.sh && chmod 644 $STAGE/runtime/selinux_rules.txt'"

echo "==> Installing /data/adb/ksu/bin/hl wrapper"
adb shell "su -c 'mkdir -p /data/adb/ksu/bin && cp -f $STAGE/runtime/hl /data/adb/ksu/bin/hl && chmod 755 /data/adb/ksu/bin/hl'"

if [ -f "$BASE/config.env" ]; then
  echo "==> Pushing config.env"
  adb push "$BASE/config.env" "$STAGE/config.env" >/dev/null
fi

echo "==> Pushing out/ artifacts"
adb shell "su -c 'rm -f $STAGE/out/*'"
for f in "$BASE/out/"*; do
  [ -f "$f" ] || continue
  bn="$(basename "$f")"
  adb push "$f" "$STAGE/out/$bn" >/dev/null
done

echo "==> Verifying SHA-256 manifest on device"
adb shell "su -c 'cd $STAGE/out && sha256sum -c manifest.sha256'"

if [ "$SKIP_GSI" -eq 0 ]; then
  if [ ! -f "$BASE/gsi/system.raw" ]; then
    echo "ERROR: gsi/system.raw missing. Re-run ./build.sh or pass --skip-gsi." >&2
    exit 1
  fi
  LOCAL_SIZE="$(stat -Lc '%s' "$BASE/gsi/system.raw")"
  REMOTE_SIZE="$(adb shell "su -c 'stat -c %s $STAGE/system.raw 2>/dev/null || echo 0'" | tr -dc '0-9')"
  if [ "$FORCE_GSI" -eq 0 ] && [ "$LOCAL_SIZE" = "$REMOTE_SIZE" ] && [ "$REMOTE_SIZE" != "0" ]; then
    echo "==> Remote gsi/system.raw matches size ($LOCAL_SIZE bytes); verifying SHA-256..."
    LOCAL_SHA="$(sha256sum "$BASE/gsi/system.raw" | awk '{print $1}')"
    REMOTE_SHA="$(adb shell "su -c 'sha256sum $STAGE/system.raw 2>/dev/null'" | awk '{print $1}' | tr -d '\r')"
    if [ -n "$LOCAL_SHA" ] && [ "$LOCAL_SHA" = "$REMOTE_SHA" ]; then
      echo "==> gsi/system.raw SHA-256 matches ($LOCAL_SHA); skipping transfer"
    else
      echo "==> SHA-256 mismatch; pushing gsi/system.raw ($LOCAL_SIZE bytes) — this may take a minute..."
      adb push "$BASE/gsi/system.raw" "$STAGE/system.raw"
    fi
  else
    echo "==> Pushing gsi/system.raw ($LOCAL_SIZE bytes) — this may take a minute..."
    adb push "$BASE/gsi/system.raw" "$STAGE/system.raw"
  fi
else
  echo "==> Skipping gsi/system.raw (--skip-gsi)"
fi

if [ "${HL_GMS_MODE:-none}" = "gapps" ] && [ -d "$BASE/gapps/core" ]; then
  echo "==> Pushing gapps/core/ -> $STAGE/gapps/"
  adb shell "su -c 'rm -rf $STAGE/gapps && mkdir -p $STAGE/gapps'"
  adb push "$BASE/gapps/core/." "$STAGE/gapps/"
elif [ "${HL_GMS_MODE:-none}" = "microg" ] && [ -d "$BASE/microg" ]; then
  echo "==> Pushing microg/ -> $STAGE/microg/"
  adb shell "su -c 'rm -rf $STAGE/microg && mkdir -p $STAGE'"
  adb push "$BASE/microg" "$STAGE/"
fi

echo ""
echo "=========================================="
echo "  Deploy Complete!"
echo "=========================================="
echo "Next steps:"
echo "  1. Start LineageOS 24.0:   adb shell \"su -c 'hl up'\""
echo "  2. Wait ~30-45 seconds for first boot."
echo "  3. Optional Termux menu:   adb shell \"su -c 'hl install-termux'\""
if [ -f "$BASE/out/HonorBypassTile.apk" ]; then
  echo "  4. Optional Charge app:    adb install -r out/HonorBypassTile.apk && adb shell \"su -c 'hl grant-tile'\""
fi
echo ""
echo "To return to MagicOS 11 while keeping temp root: adb shell \"su -c 'hl back'\""
echo "To fully reset to stock MagicOS:                 adb reboot"
