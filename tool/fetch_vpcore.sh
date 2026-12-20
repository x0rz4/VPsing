#!/usr/bin/env bash
# Fetch/refresh the vendored vp_core source tree at third_party/vp_core.
#
# Local development defaults to upstream; production/CI should set both
# VPCORE_REPO and VPCORE_REF to the pinned fork commit.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="${VPCORE_SRC:-$ROOT/third_party/vp_core}"
REPO="${VPCORE_REPO:-https://github.com/mateo-ki/vp_core.git}"
REF="${VPCORE_REF:-6546b753b39da4283ce4bde178cb8ada7fc4fbf6}"

if [ ! -d "$DEST/.git" ]; then
  if [[ -e "$DEST" ]]; then
    echo "Refusing to overwrite existing non-checkout: $DEST" >&2
    exit 1
  fi
  git init -q "$DEST"
  git -C "$DEST" remote add origin "$REPO"
fi
git -C "$DEST" fetch --depth 1 origin "$REF"
git -C "$DEST" checkout --detach FETCH_HEAD

git -C "$DEST" rev-parse HEAD > "$DEST/.vpcore-commit"
"$ROOT/tool/apply_vpcore_patches.sh"
echo "vp_core source ready: $DEST @ $(cat "$DEST/.vpcore-commit")"
