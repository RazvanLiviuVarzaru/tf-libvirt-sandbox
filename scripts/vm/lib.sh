# Shared by run.sh and clean.sh (sourced, not run).
C="${LIBVIRT_URI:-qemu:///system}"
POOL="${POOL:-default}"

V() { virsh -q -c "$C" "$@"; }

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
