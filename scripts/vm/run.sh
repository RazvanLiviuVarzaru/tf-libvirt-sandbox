#!/usr/bin/env bash
# Run a command or a local script on a clean run VM.
#
#   ./scripts/vm/run.sh [-e NAME=value]... -v vm -- command [args...]
#   ./scripts/vm/run.sh [-e NAME=value]... -v vm -x local-script [-- args...]
#
# -- command   runs exactly that command (argv, not a shell line; use
#              bash -c '...' for pipes, &&, etc.) as the sandbox user in its home folder.
# -x script    copies the local script to the VM and runs it (its #! line decides
#              the interpreter) with the args after --.
# -e           sets an environment variable for the command/script (repeatable).
#
# Terraform defines run-<vm> once (same settings and MAC as the prepare VM <vm>),
# with its disk on <vm>-run.qcow2, an overlay on the prepared disk. Each run
# resets that overlay to empty, starts run-<vm>, runs the job, stops it and
# resets the overlay again. One run per VM at a time.
#
# Settings (environment): KEEP=1 (leave the VM running for inspection),
# SSH_KEY (~/.ssh/tf-libvirt-sandbox), LIBVIRT_URI, POOL.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
ROOT="$(cd "${HERE}/../.." && pwd)"
USER_ON_VM=sandbox
SSH_KEY="${SSH_KEY:-${HOME}/.ssh/tf-libvirt-sandbox}"
KEEP="${KEEP:-0}"

usage() {
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}
die() { echo "run.sh: $*" >&2; exit 1; }
log() { echo "[$(date +%H:%M:%S)] $*" >&2; }

# quote words for the remote shell; prints " 'a' 'b'" (leading space) or nothing
q() { local s="" x; for x in "$@"; do s+=" $(printf '%q' "$x")"; done; printf '%s' "$s"; }

# ---- options -------------------------------------------------------------------
vm="" job=""
envs=()
while getopts "v:x:e:h" o; do
  case $o in
    v) vm=$OPTARG ;;
    x) job=$OPTARG ;;
    e) [[ $OPTARG =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || die "-e needs NAME=value, got: $OPTARG"
       envs+=("$OPTARG") ;;
    *) usage ;;
  esac
done
shift $((OPTIND - 1))          # getopts already consumed "--"
[[ -n $vm ]] || usage
if [[ -n $job ]]; then
  [[ -f $job && -r $job ]] || die "local script $job not found"
else
  [[ $# -gt 0 ]] || die "nothing to run: give -x script or -- command"
fi
[[ -r $SSH_KEY ]] || die "SSH key $SSH_KEY not found (see README: dedicated key)"

# ---- checks ------------------------------------------------------------------------
run="run-$vm"
V dominfo "$vm" >/dev/null 2>&1 || die "no VM '$vm' (terraform apply; terraform output prepared_vms)"
V dominfo "$run" >/dev/null 2>&1 || die "no run VM '$run' (terraform apply)"
[[ "$(V domstate "$vm")" == "shut off" ]] || die "$vm (prepare VM) is running; keep it off"
[[ "$(V domstate "$run")" == "shut off" ]] ||
  die "$run is running: a run is in progress, or one was kept with KEEP=1 (./scripts/vm/clean.sh $run)"

out="${ROOT}/results/$vm/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$out"

# ---- cleanup, whatever happens from here on ----------------------------------------
cleanup() {
  local rc=$?
  if [[ $KEEP == 1 ]]; then
    log "KEEP=1: $run left running. ssh: ./scripts/vm/ssh.sh $run   stop and reset: ./scripts/vm/clean.sh $run"
  else
    V destroy "$run" >/dev/null 2>&1 || true
    reset_overlay "$vm" || log "could not reset $vm-run.qcow2 (./scripts/vm/clean.sh $run)"
  fi
  exit $rc
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ---- start -------------------------------------------------------------------------
log "resetting $vm-run.qcow2"
reset_overlay "$vm"
old_lease="$(newest_lease "${run}" 2>/dev/null || true)"
log "starting $run"
V start "$run" >/dev/null
V dumpxml "$run" >"$out/domain.xml"

# ---- wait for IP and SSH -------------------------------------------------------------
# wait for a lease granted (or renewed) by this boot: its expiry is later than
# that of any lease from earlier boots
ip=""
for _ in $(seq 1 90); do
  lease="$(newest_lease "${run}" 2>/dev/null || true)"
  if [[ -n "${lease}" && "${lease% *}" > "${old_lease% *}" ]]; then
    ip="${lease##* }"
    break
  fi
  sleep 2
done
[[ -n $ip ]] || die "$run got no IP address (virsh console $run)"
echo "$ip" >"$out/ip.txt"

# -F /dev/null: ignore ~/.ssh/config (ControlMaster sockets, agents, YubiKey)
SSH=(ssh -F /dev/null -i "$SSH_KEY" -o IdentitiesOnly=yes -o BatchMode=yes
     -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
     -o ConnectTimeout=5 -o ServerAliveInterval=30 "$USER_ON_VM@$ip")

log "waiting for ssh $USER_ON_VM@$ip"
for i in $(seq 1 60); do
  "${SSH[@]}" true 2>/dev/null && break
  ((i == 60)) && die "ssh to $USER_ON_VM@$ip failed"
  sleep 3
done
"${SSH[@]}" 'sudo -n true' || die "$USER_ON_VM has no passwordless sudo on $run"

# ---- what to run ----------------------------------------------------------------------
if [[ -n $job ]]; then
  log "copying $job to $run:~/job"
  "${SSH[@]}" 'cat > ~/job && chmod 0755 ~/job' <"$job"
  cp "$job" "$out/job-script"
  what="local script $job$(q "$@")"
  remote="env$(q "${envs[@]}") ~/job$(q "$@")"
else
  what="command$(q "$@")"
  remote="env$(q "${envs[@]}")$(q "$@")"
fi

{
  echo "vm:       $vm (run VM $run)"
  echo "ip:       $ip"
  echo "runs:     $what"
  echo "env:     $(q "${envs[@]}")"
  echo "started:  $(date -Is)"
} >"$out/job.txt"

log "running $what on $run; output -> ${out#"${ROOT}"/}/output.log"
set +e
"${SSH[@]}" "cd ~ && $remote" 2>&1 | tee "$out/output.log"
rc=${PIPESTATUS[0]}
set -e

{ echo "finished: $(date -Is)"; echo "exit:     $rc"; } >>"$out/job.txt"
log "$run finished with exit code $rc"
exit "$rc"
