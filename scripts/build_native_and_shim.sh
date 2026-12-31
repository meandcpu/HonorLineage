#!/usr/bin/env bash
set -euo pipefail

BASE="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=toolchain.env
. "$BASE/scripts/toolchain.env"
JDK="$JAVA_HOME/bin"
SDK="$ANDROID_SDK_ROOT"
NDK_BIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
ANDROID_JAR="$SDK/platforms/android-$ANDROID_API/android.jar"
D8="$SDK/build-tools/$ANDROID_BUILD_TOOLS_VER/d8"

mkdir -p "$BASE/out" "$BASE/work/shim_classes"

if [ -x "$NDK_BIN/aarch64-linux-android30-clang" ]; then
  CLANG="$NDK_BIN/aarch64-linux-android30-clang"
else
  CLANG="$(ls -1 "$NDK_BIN"/aarch64-linux-android*-clang 2>/dev/null | sort -V | tail -n 1 || true)"
fi
[ -x "$CLANG" ] || { echo "ERROR: no aarch64-linux-android*-clang found in $NDK_BIN" >&2; exit 1; }

echo "==> Building static aarch64 zygote_exec ($CLANG)"
"$CLANG" -O2 -static -Wall -Wextra \
  -o "$BASE/out/zygote_exec" "$BASE/native/zygote_exec.c"
"$NDK_BIN/llvm-strip" --strip-all "$BASE/out/zygote_exec"
chmod 755 "$BASE/out/zygote_exec"
file "$BASE/out/zygote_exec"

echo "==> Building static aarch64 susfs_ctl ($CLANG)"
"$CLANG" -O2 -static -Wall -Wextra \
  -o "$BASE/out/susfs_ctl" "$BASE/native/susfs_ctl.c"
"$NDK_BIN/llvm-strip" --strip-all "$BASE/out/susfs_ctl"
chmod 755 "$BASE/out/susfs_ctl"
file "$BASE/out/susfs_ctl"

if [ "${HL_ENABLE_IMS:-1}" = "1" ]; then
  echo "==> Building honor_ims_shim.jar"
  export PATH="$JDK:$PATH"
  rm -rf "$BASE/work/shim_classes"/*
  mapfile -t JSRCS < <(find "$BASE/shim_ims/src" -name '*.java')
  "$JDK/javac" --release 17 -cp "$ANDROID_JAR" -d "$BASE/work/shim_classes" "${JSRCS[@]}"
  mapfile -t JCLS < <(find "$BASE/work/shim_classes" -name '*.class')
  "$D8" --min-api "${ANDROID_SDK_INT:-37}" --lib "$ANDROID_JAR" --output "$BASE/out/honor_ims_shim.jar" "${JCLS[@]}"
  ls -lh "$BASE/out/zygote_exec" "$BASE/out/susfs_ctl" "$BASE/out/honor_ims_shim.jar"
else
  echo "==> Skipping honor_ims_shim.jar (HL_ENABLE_IMS=0)"
  ls -lh "$BASE/out/zygote_exec" "$BASE/out/susfs_ctl"
fi
