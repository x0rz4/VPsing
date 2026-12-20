#!/usr/bin/env bash
# Linux tests and release build. Default to arm64, or pass "universal".
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
case "${1:-arm64-v8a}" in
  arm64-v8a)
    abi=arm64-v8a
    flags=(--target-platform android-arm64 --split-per-abi)
    apk=build/app/outputs/flutter-apk/app-arm64-v8a-release.apk ;;
  universal)
    abi=""
    flags=()
    apk=build/app/outputs/flutter-apk/app-release.apk ;;
  *) echo "Usage: bash tool/build_cloud_android.sh [arm64-v8a|universal]" >&2; exit 1 ;;
esac

# A persistent cloud workspace may have a different patch queue at the
# same upstream commit. Never reuse its working tree or delete local edits.
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
export VPCORE_SRC="$work/vp_core"
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-$sdk/ndk/28.2.13676358}}"
[[ -d "$ANDROID_NDK_HOME" ]] || { echo "Set ANDROID_NDK_HOME to NDK r28c" >&2; exit 1; }
tool/fetch_vpcore.sh
(cd "$VPCORE_SRC" && cargo test --workspace --locked)
tool/build_vpcore.sh android/app/src/main/jniLibs "$abi"
flutter pub get
flutter analyze
flutter test
flutter build apk --no-pub --release "${flags[@]}"
tool/verify_vpcore.sh "$apk" "$abi"
echo "Verified $apk"
