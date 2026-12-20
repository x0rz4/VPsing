#!/usr/bin/env bash
# Exercise only a disposable checkout, never restore files in the build tree.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="${VPCORE_SRC:-$root/third_party/vp_core}"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
git clone -q --local "$source_dir" "$work/core"
export VPCORE_SRC="$work/core"
cd "$VPCORE_SRC"
apply="$root/tool/apply_vpcore_patches.sh"
"$apply"
tcp=crates/vp-core/src/tunnel.rs
udp=crates/vp-protocol/src/udp_target.rs
dns=crates/vp-tun/src/dns_gate.rs
budget=crates/vp-common/src/budget.rs
sha256sum "$tcp" "$udp" "$dns" "$budget" > "$work/expected"
git restore -- "$tcp"
rm "$udp" "$dns" "$budget"
"$apply"
sha256sum -c "$work/expected"
echo "// local change" >> "$tcp"
if "$apply"; then
  echo "Unrecognized edit was not rejected" >&2
  exit 1
fi
grep -Fxq '// local change' "$tcp"
