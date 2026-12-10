#!/usr/bin/env bash
# Used by Terraform (data "external"): prints the run VMs that are running,
# as JSON, so a plan/apply can refuse to touch disks under them.
uri=${1:-qemu:///system}
running=$(virsh -q -c "$uri" list --name 2>/dev/null | grep '^run-' | paste -sd' ' -)
printf '{"running":"%s"}\n' "$running"
