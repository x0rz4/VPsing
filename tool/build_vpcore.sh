#!/usr/bin/env bash
# Build all shipped ABIs, or just the ABI passed as the second argument.
#
# Requirements:
#   - Rust toolchain (edition 2024 / MSRV 1.85)
#   - Android NDK r28+ (r28 defaults to 16 KB page alignment)
#   - cargo-ndk
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${VPCORE_SRC:-$ROOT/third_party/vp_core}"
OUT="${1:-$ROOT/android/app/src/main/jniLibs}"
case "$OUT" in
  /*) ;;
  *) OUT="$ROOT/$OUT" ;;
esac

if [ ! -f "$SRC/Cargo.toml" ]; then
  echo "vp_core source not found at $SRC; run tool/fetch_vpcore.sh first" >&2
  exit 1
fi
if ! command -v cargo-ndk >/dev/null 2>&1; then
  echo "cargo-ndk not found; install with: cargo install cargo-ndk" >&2
  exit 1
fi

targets=(-t arm64-v8a -t armeabi-v7a -t x86_64)
case "${2:-}" in
  "") ;;
  arm64-v8a|armeabi-v7a|x86_64) targets=(-t "$2") ;;
  *) echo "Unknown ABI: $2" >&2; exit 1 ;;
esac
"$ROOT/tool/apply_vpcore_patches.sh"

# Record the ordered patch queue and Android source revision in the actual library.
export LC_ALL=C
patches=("$ROOT"/tool/patches/*.patch)
last=$(basename "${patches[-1]}")
VPCORE_PATCH_LEVEL=${last:0:4}
VPCORE_PATCH_FINGERPRINT=$(cd "$ROOT/tool/patches" && sha256sum -- *.patch | sha256sum | cut -d' ' -f1)
VPCORE_APP_COMMIT=$(git -C "$ROOT" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)
if ! git -C "$ROOT" diff --quiet HEAD --; then VPCORE_APP_COMMIT+="-dirty"; fi
export VPCORE_PATCH_LEVEL VPCORE_PATCH_FINGERPRINT VPCORE_APP_COMMIT

mkdir -p "$OUT"
export RUSTFLAGS="${RUSTFLAGS:-} -C link-arg=-Wl,-z,max-page-size=16384 -C link-arg=-Wl,-z,common-page-size=16384"
(
  cd "$SRC"
  cargo ndk \
    "${targets[@]}" \
    -o "$OUT" \
    build --release -p vp-ffi
)

"$ROOT/tool/verify_vpcore.sh" "$OUT" "${2:-}"
