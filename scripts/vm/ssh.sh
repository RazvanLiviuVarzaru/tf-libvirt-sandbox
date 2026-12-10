#!/usr/bin/env bash
# Open a shell (or run a command) on a running run VM:  ./scripts/vm/ssh.sh run-<vm> [command...]
# With no name, lists the running run VMs.
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
SSH_KEY="${SSH_KEY:-${HOME}/.ssh/tf-libvirt-sandbox}"

if [[ $# -eq 0 ]]; then
  V list --name | grep '^run-' || echo "no run VMs running" >&2
  exit 0
fi
run=$1; shift
lease="$(newest_lease "${run}")"
ip="${lease##* }"
[[ -n $ip ]] || { echo "no IP for $run" >&2; exit 1; }
exec ssh -F /dev/null -i "$SSH_KEY" -o IdentitiesOnly=yes \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
  "sandbox@${ip}" "$@"
