#!/usr/bin/env bash
# Verify vp_core Android artifacts: presence, ABI, and 16 KB page alignment.
#
# Usage: tool/verify_vpcore.sh [jniLibsDir|file.apk] [single ABI]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIR="${1:-$ROOT/android/app/src/main/jniLibs}"
case "$DIR" in
  /*) ;;
  *) DIR="$ROOT/$DIR" ;;
esac

find_readelf() {
  if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -x "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf" ]; then
    echo "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf"
    return
  fi
  if [ -n "${ANDROID_NDK_ROOT:-}" ] && [ -x "$ANDROID_NDK_ROOT/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf" ]; then
    echo "$ANDROID_NDK_ROOT/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf"
    return
  fi
  command -v llvm-readelf 2>/dev/null || true
}

READELF="$(find_readelf)"
if [ -z "$READELF" ]; then
  echo "llvm-readelf not found; set ANDROID_NDK_HOME to the pinned NDK" >&2
  exit 1
fi

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

check_abi() {
  local so="$1" want="$2"
  local machine
  machine="$("$READELF" -h "$so" | awk '/Machine:/{print $NF}')"
  case "$want:$machine" in
    "arm64-v8a:AArch64"|"armeabi-v7a:ARM"|"x86_64:X86-64") ;;
    *)
      echo "ABI mismatch: $so (want $want, got $machine)" >&2
      return 1
      ;;
  esac
}

abis=(arm64-v8a armeabi-v7a x86_64)
case "${2:-}" in
  "") ;;
  arm64-v8a|armeabi-v7a|x86_64) abis=("$2") ;;
  *) echo "Unknown ABI: $2" >&2; exit 1 ;;
esac
if [[ "$DIR" == *.apk ]]; then
  tmp="$(mktemp)"
  trap 'rm -f -- "$tmp"' EXIT
fi
bridge="$ROOT/android/app/src/main/kotlin/com/vpcore/VPCore.kt"
methods="$(sed -nE 's/.*external[[:space:]]+fun[[:space:]]+([[:alnum:]_]+)\(.*/\1/p' "$bridge")"
[[ -n "$methods" ]] || { echo "No native methods found in $bridge" >&2; exit 1; }
for abi in "${abis[@]}"; do
  if [[ "$DIR" == *.apk ]]; then
    unzip -p "$DIR" "lib/$abi/libvpcore.so" > "$tmp"
    so="$tmp"
  else
    so="$DIR/$abi/libvpcore.so"
  fi
  if [ ! -f "$so" ]; then
    echo "missing $so" >&2
    exit 1
  fi
  check_abi "$so" "$abi"

  # Report all incompatible methods together, including in an existing APK.
  symbols="$("$READELF" --dyn-syms --wide "$so" | awk '$5=="GLOBAL" && $6=="DEFAULT" && $7!="UND" {print $8}')"
  missing=()
  while read -r method; do
    if ! grep -Fxq "Java_com_vpcore_VPCore_$method" <<< "$symbols"; then
      missing+=("$method")
    fi
  done <<< "$methods"
  if (( ${#missing[@]} )); then
    echo "$DIR ($abi) missing JNI methods: ${missing[*]}. Rebuild the patched vp_core." >&2
    exit 1
  fi

  # Every PT_LOAD segment must be aligned to at least 16 KB for Android 15+.
  while read -r align; do
    if [ -z "$align" ]; then
      continue
    fi
    value=$((align))
    if [ "$value" -lt 16384 ]; then
      echo "16 KB check failed: $so has PT_LOAD align $align" >&2
      exit 1
    fi
  done < <("$READELF" -lW "$so" | awk '$1=="LOAD"{print $NF}')
  echo "ok $abi $(sha256 "$so")"
done
