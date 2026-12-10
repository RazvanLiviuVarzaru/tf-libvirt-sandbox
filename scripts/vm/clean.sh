#!/usr/bin/env bash
# Stop run VMs and reset their overlays to empty, e.g. after KEEP=1 or a crash.
#   ./scripts/vm/clean.sh run-<vm>   one run VM
#   ./scripts/vm/clean.sh            every run VM
# Only stops VMs and resets <vm>-run.qcow2; never deletes what Terraform made.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

if [[ $# -gt 0 ]]; then
  runs=("$@")
else
  mapfile -t runs < <(V list --all --name | grep '^run-' || true)
fi
[[ ${#runs[@]} -gt 0 ]] || { echo "no run VMs"; exit 0; }

for r in "${runs[@]}"; do
  [[ $r == run-* ]] || { echo "skipping $r (not a run-* name)" >&2; continue; }
  vm=${r#run-}
  if [[ "$(V domstate "$r" 2>/dev/null)" == "running" ]]; then
    V destroy "$r" >/dev/null && echo "stopped $r"
  fi
  if reset_overlay "$vm"; then echo "reset $vm-run.qcow2"; fi
done
