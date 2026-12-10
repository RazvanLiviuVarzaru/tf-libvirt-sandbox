#!/usr/bin/env bash
# Open a shell (or run a command) on a running run VM:  ./scripts/vm/ssh.sh run-<vm> [command...]
# With no name, lists the running run VMs.
set -euo pipefail
C="${LIBVIRT_URI:-qemu:///system}"
SSH_KEY="${SSH_KEY:-${HOME}/.ssh/tf-libvirt-sandbox}"

if [[ $# -eq 0 ]]; then
  virsh -q -c "$C" list --name | grep '^run-' || echo "no run VMs running" >&2
  exit 0
fi
run=$1; shift
ip=$(virsh -q -c "$C" domifaddr "$run" --source lease | awk '$3 == "ipv4" {split($4, a, "/"); print a[1]; exit}')
[[ -n $ip ]] || { echo "no IP for $run" >&2; exit 1; }
exec ssh -F /dev/null -i "$SSH_KEY" -o IdentitiesOnly=yes \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
  "sandbox@${ip}" "$@"
