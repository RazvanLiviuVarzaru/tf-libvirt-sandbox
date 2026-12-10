# Prepared VMs. Each one is booted once, set up by cloud-init, then powered off
# and used only as a read-only base for ./scripts/vm/run.sh.
# image must be a key of var.images (variables.tf).

vms = {
  "dbg-deb12" = { image = "debian-12" }
  "dbg-rhel9" = { image = "rocky-9", memory = 4096, vcpu = 4 }
  # "dbg-deb13"  = { image = "debian-13" }
  # "dbg-noble"  = { image = "ubuntu-24.04" }
  # "dbg-alma9"  = { image = "almalinux-9" }
}
