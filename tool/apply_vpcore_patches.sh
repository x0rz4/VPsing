#!/usr/bin/env bash
# Apply the local vp_core patch queue to third_party/vp_core.
#
# Patches are kept in tool/patches so the vendored source can be recreated
# from the pinned upstream commit. Patch 0004 is superseded by upstream v1.7.11.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${VPCORE_SRC:-$ROOT/third_party/vp_core}"
PATCH_DIR="$ROOT/tool/patches"

if [ ! -d "$SRC" ]; then
  echo "vp_core source not found: $SRC" >&2
  exit 1
fi

# Reconstruct the expected tree from the pinned commit. A stamp alone cannot
# detect restored files, deleted additions or a partially applied patch queue.
base=$(git -C "$SRC" rev-parse HEAD)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
git -C "$SRC" archive "$base" crates | tar -x -C "$work"
declare -A paths=() known=()
previous=-1
for patch_file in "$PATCH_DIR"/*.patch; do
  name=${patch_file##*/}
  if [[ ! "$name" =~ ^([0-9]{4})- ]] || (( 10#${BASH_REMATCH[1]} <= previous )); then
    echo "Duplicate or unordered patch: $name" >&2
    exit 1
  fi
  previous=$((10#${BASH_REMATCH[1]}))
  if [[ "$base" == 6546b753b39da4283ce4bde178cb8ada7fc4fbf6 &&
        "${patch_file##*/}" == 0004-android-managed-tun.patch ]]; then
    continue
  fi
  # Accept a clean checkout or any previously applied prefix, but never
  # overwrite an unrecognised user edit. Check every path before publishing.
  while read -r path; do
    [[ "$path" == crates/* && "$path" != *..* ]] || exit 1
    paths["$path"]=1
    if [[ ! -e "$SRC/$path" ]] || cmp -s "$SRC/$path" "$work/$path"; then
      known["$path"]=1
    fi
  done < <(awk '/^\+\+\+ b\// {print substr($2,3)}' "$patch_file")
  patch --forward --batch --no-backup-if-mismatch -p1 -d "$work" --silent < "$patch_file"
done
for path in "${!paths[@]}"; do
  if [[ -L "$SRC/$path" || ! -f "$work/$path" ]] ||
     { [[ -z "${known[$path]:-}" ]] && ! cmp -s "$SRC/$path" "$work/$path"; }; then
    echo "Unexpected vp_core changes in $path. Use a fresh checkout." >&2
    exit 1
  fi
done
for path in "${!paths[@]}"; do
  if ! cmp -s "$SRC/$path" "$work/$path"; then
    mkdir -p "$SRC/${path%/*}"
    cp "$work/$path" "$SRC/$path"
  fi
  cmp "$SRC/$path" "$work/$path"
done
echo "Verified ${#paths[@]} patched vp_core files against $base"
