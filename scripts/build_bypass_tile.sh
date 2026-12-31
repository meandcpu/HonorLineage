#!/usr/bin/env bash
set -euo pipefail

BASE="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=toolchain.env
. "$BASE/scripts/toolchain.env"
export PATH="$JAVA_HOME/bin:$PATH"

SRC="$BASE/apps/bypass_tile"
WORK="$BASE/work/bypass_tile"
BT="$ANDROID_SDK_ROOT/build-tools/$ANDROID_BUILD_TOOLS_VER"
ANDROID_JAR="$ANDROID_SDK_ROOT/platforms/android-$ANDROID_API/android.jar"
KEYSTORE="${HL_DEBUG_KEYSTORE:-${HOME}/.android/debug.keystore}"
hl_ensure_debug_keystore "$KEYSTORE"
OUT_APK="$BASE/out/HonorBypassTile.apk"

rm -rf "$WORK"
mkdir -p "$WORK/classes" "$WORK/gen" "$WORK/dex" "$BASE/out"

"$BT/aapt2" compile --dir "$SRC/res" -o "$WORK/res.zip"
"$BT/aapt2" link \
  -I "$ANDROID_JAR" \
  --manifest "$SRC/AndroidManifest.xml" \
  --java "$WORK/gen" \
  --min-sdk-version 34 \
  --target-sdk-version "${ANDROID_SDK_INT:-37}" \
  -o "$WORK/unaligned.apk" \
  "$WORK/res.zip"

javac -encoding UTF-8 -source 11 -target 11 \
  -classpath "$ANDROID_JAR" \
  -d "$WORK/classes" \
  "$SRC"/src/dev/honorlineage/bypasscharge/*.java \
  "$WORK/gen/dev/honorlineage/bypasscharge/R.java"

"$BT/d8" --lib "$ANDROID_JAR" --min-api 34 --output "$WORK/dex" \
  "$WORK"/classes/dev/honorlineage/bypasscharge/*.class

python3 -c '
import zipfile, sys
with zipfile.ZipFile(sys.argv[1], "a") as z:
    z.write(sys.argv[2], "classes.dex", compress_type=zipfile.ZIP_DEFLATED)
' "$WORK/unaligned.apk" "$WORK/dex/classes.dex"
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

"$BT/apksigner" verify "$OUT_APK"
echo "==> Built $OUT_APK ($(wc -c < "$OUT_APK") bytes)"
"$BT/aapt2" dump badging "$OUT_APK" | head -n 10
