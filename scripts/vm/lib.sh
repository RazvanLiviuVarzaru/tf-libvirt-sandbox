# Shared by run.sh and clean.sh (sourced, not run).
C="${LIBVIRT_URI:-qemu:///system}"
POOL="${POOL:-default}"

V() { virsh -q -c "$C" "$@"; }

# Newest DHCP lease of a VM's first NIC. Not domifaddr: a guest whose DHCP
# client ID changes every boot (Debian 12: systemd-networkd DUID from the
# machine-id) leaves older leases for the same MAC behind, and domifaddr
# lists them all in no useful order.
# Globals: C (via V)
# Arguments: domain name
# Outputs: "<expiry> <ip>"; expiry is "YYYY-MM-DD HH:MM:SS", so it sorts as
#   text. Nothing if the VM has no lease.
newest_lease() {
  local dom=$1 net mac
  read -r _ _ net _ mac < <(V domiflist "${dom}" | head -1)
  V net-dhcp-leases "${net}" --mac "${mac}" \
    | awk '$4 == "ipv4" {split($5, a, "/"); print $1 " " $2, a[1]}' \
    | sort \
    | tail -1
}

# Make <vm>-run.qcow2 an empty overlay on <vm>.qcow2 again (same name and size
# as Terraform created it), throwing away everything the last run wrote.
reset_overlay() {
  local vm=$1 size
  V pool-refresh "$POOL" >/dev/null
  size=$(V vol-info "$vm.qcow2" --pool "$POOL" --bytes | awk '/^Capacity:/ {print $2}')
  [[ -n $size ]] || { echo "reset_overlay: prepared disk $vm.qcow2 not found" >&2; return 1; }
  V vol-delete "$vm-run.qcow2" --pool "$POOL" >/dev/null 2>&1 || true
  V vol-create-as "$POOL" "$vm-run.qcow2" "$size" --format qcow2 \
    --backing-vol "$vm.qcow2" --backing-vol-format qcow2 >/dev/null
}
