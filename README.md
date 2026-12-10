# tf-libvirt-sandbox

Throwaway Linux VMs on your laptop, managed by Terraform and libvirt: run a command or script on a clean VM, keep its output, discard everything it changed.

```
terraform apply          once: download images, prepare one disk per VM (sandbox user + tools), define the run VMs
./scripts/vm/run.sh ...             any number of times: reset overlay -> start run VM -> run your command/job -> save -> stop -> reset
terraform destroy        removes all VMs, disks and downloaded images
```

## How it works

A VM is defined once and boots each time from a fresh overlay on its prepared disk.

For each entry in `vms.auto.tfvars`, e.g. `dbg-rhel9`:

| Piece | What it is |
|---|---|
| `rocky-9-base.qcow2` | the distro's cloud image, downloaded |
| `dbg-rhel9.qcow2` | **prepared disk**: base + `sandbox` user (your key, passwordless sudo) + upgrade + common tools (git, jq, wget, ...). Prepared once, then never written to |
| VM `dbg-rhel9` | **prepare VM**: boots once with the cloud-init ISO, prepares the disk, powers off. Stays off |
| `dbg-rhel9-run.qcow2` | **run overlay**: copy-on-write layer on the prepared disk. Empty before each run, thrown away after |
| VM `run-dbg-rhel9` | **run VM**: same settings and **same MAC** as the prepare VM, disk = run overlay, no cloud-init ISO. Defined once by Terraform, started and stopped by `run.sh` |

Both VMs share the same settings and MAC (derived from the VM name), so the guest boots on the same hardware it was prepared on.

**One run per VM at a time.** Different VMs can run in parallel.

---

## 1. Install

### KVM, libvirt
Pick your distro:

<details open>
<summary><b>Ubuntu</b></summary>

```bash
sudo apt update
sudo apt install -y qemu-kvm libvirt-daemon-system libvirt-clients virtinst genisoimage libguestfs-tools cpu-checker
kvm-ok                                    # should say "KVM acceleration can be used"
sudo usermod -aG libvirt,kvm "$USER"      # then log out and back in (or reboot)
```

**AppArmor rule (required).** The provider attaches disks as storage-pool volumes. libvirt's AppArmor helper can't resolve those to files and leaves them out of the VM's profile, so every VM fails to start with `Could not open '…qcow2': Permission denied` (and no AppArmor DENIED line is logged). Allow just these files (AppArmor stays on for everything else):
```bash
sudo mkdir -p /etc/apparmor.d/local/abstractions
sudo tee /etc/apparmor.d/local/abstractions/libvirt-qemu >/dev/null <<'EOF'
# tf-libvirt-sandbox: base images read-only; prepared disks and run overlays read-write
/var/lib/libvirt/images/*-base.qcow2 rk,
/var/lib/libvirt/images/dbg-*.qcow2 rwk,
EOF
sudo systemctl reload apparmor
```
This requires VM names to start with `dbg-`; otherwise, add a line. To undo it: delete the file and reload AppArmor.
</details>

<details>
<summary><b>Arch Linux</b></summary>

```bash
sudo pacman -S --needed qemu-base libvirt dnsmasq cdrtools guestfs-tools
sudo systemctl enable --now libvirtd
sudo usermod -aG libvirt,kvm "$USER"      # then log out and back in (or reboot)
```
</details>

<details>
<summary><b>Fedora</b></summary>

```bash
sudo dnf install -y qemu-kvm libvirt virt-install genisoimage guestfs-tools
sudo systemctl enable --now libvirtd
sudo usermod -aG libvirt,kvm "$USER"      # then log out and back in (or reboot)
```
</details>

<details>
<summary><b>Alpine Linux</b></summary>

```bash
doas apk add bash openssh-client libvirt-daemon libvirt-qemu qemu-system-x86_64 qemu-img \
             dnsmasq iptables cdrkit polkit dbus
for s in dbus polkit libvirtd; do doas rc-update add "$s" && doas rc-service "$s" start; done
doas addgroup "$USER" libvirt && doas addgroup "$USER" kvm   # then log out and back in
```
- `bash` and `openssh-client`: the scripts here are bash and connect with ssh; Alpine has neither by default.
- `polkit` and `dbus`: libvirt checks access to `qemu:///system` through polkit (its rule lets the `libvirt` group in), but Alpine doesn't pull polkit in. Without it, `virsh` as your user fails with "authentication unavailable".
- If `/dev/kvm` or `/dev/net/tun` is missing: `doas modprobe -a kvm_intel tun` (`kvm_amd` on AMD) and add them to `/etc/modules`.
- If your login shell is ash, put the `LIBVIRT_DEFAULT_URI` line below in `~/.profile` instead of `~/.bashrc`.
- libguestfs (`virt-cat` etc.) isn't packaged for Alpine.
</details>

After logging back in (any distro):
```bash
groups | grep -w libvirt                  # must list libvirt
ls -l /dev/kvm                            # must exist (KVM enabled in BIOS/UEFI)
echo 'export LIBVIRT_DEFAULT_URI=qemu:///system' >> ~/.bashrc && source ~/.bashrc
virsh list --all                          # works without sudo
```
- `mkisofs` is required: the provider runs it to build the cloud-init ISO (packaged as `genisoimage`, `cdrtools` or `cdrkit` above). Check with `command -v mkisofs`. If it's missing, install `xorriso` and link it: `sudo ln -s "$(command -v xorrisofs)" /usr/local/bin/mkisofs`.
- libguestfs tools are optional: `virt-cat`/`virt-ls`/`virt-log` read files and logs from VM disks.

### Default storage pool and network
A fresh libvirt install sometimes has no `default` pool, and its network may not be started.
```bash
virsh pool-list --all
# if "default" is missing:
virsh pool-define-as default dir --target /var/lib/libvirt/images
virsh pool-build default && virsh pool-start default && virsh pool-autostart default

virsh net-list --all
# if "default" is inactive:
virsh net-start default && virsh net-autostart default
```

### Terraform
Install it as described at https://developer.hashicorp.com/terraform/install, then check with `terraform version`.

### A dedicated SSH key for these VMs
```bash
ssh-keygen -t ed25519 -f ~/.ssh/tf-libvirt-sandbox -N "" -C tf-libvirt-sandbox
```
The VMs live only on libvirt's NAT network on your machine, so this key opens nothing else. Use one without a passphrase or touch requirement, since every run uses it. The scripts connect with `ssh -F /dev/null`, which ignores your `~/.ssh/config` (no ControlMaster sockets reused for another VM).

Use another key with `ssh_pubkey_file` in `vms.auto.tfvars` (Terraform) and `SSH_KEY=` (scripts).

---

## 2. Prepare the VMs

Edit `vms.auto.tfvars`:
```hcl
vms = {
  "dbg-deb12" = { image = "debian-12" }
  "dbg-rhel9" = { image = "rocky-9", memory = 4096, vcpu = 4 }
}
```
- Available images are listed in `variables.tf` (`images`): debian-12, debian-13, ubuntu-24.04, rocky-9, almalinux-9. Add your own there.
- `memory` (MB) and `vcpu` are used for preparation and for every run.
- `mac` is optional; by default it's derived from the name.

```bash
terraform init
terraform plan -out tf.plan     # read it
terraform apply tf.plan         # downloads, prepares each disk, waits until each prepare VM has powered off
terraform output                # VM names and MACs
```
The first apply takes several minutes (downloads, full upgrade, package installs). Watch a VM with `virsh console dbg-rhel9` (exit with `Ctrl+]`). To check that preparation went fine:
```bash
sudo virt-cat -a /var/lib/libvirt/images/dbg-rhel9.qcow2 /var/log/cloud-init-output.log | grep MISSING   # expect nothing
```

## 3. Run things

`run.sh` only handles the VM: reset the overlay, start, SSH, results, stop, reset. What runs on the VM is up to you:

```
./scripts/vm/run.sh [-e NAME=value]... -v <vm> -- command [args...]
./scripts/vm/run.sh [-e NAME=value]... -v <vm> -x local-script [-- args...]
```
- **`-- command`** runs exactly that command as `sandbox` in its home folder. It runs as a program with arguments, not a shell line. For pipes, `&&`, `cd`, etc., use `bash -c '...'`.
- **`-x local-script`** copies a script from your laptop to the VM (`~/job`) and runs it with the arguments after `--`. Its `#!` line decides the interpreter.
- **`-e NAME=value`** (repeatable) sets an environment variable for the command or script. Nothing else is interpreted.
- Everything runs as `sandbox`, who can use `sudo` without a password.
- The exit code of `run.sh` is the exit code of the command or script.

Examples:
```bash
./scripts/vm/run.sh -v dbg-deb12 -- uname -a
./scripts/vm/run.sh -v dbg-rhel9 -- bash -c 'cat /etc/os-release; df -h /'
./scripts/vm/run.sh -v dbg-deb12 -e FOO=1 -x ~/my-test.sh -- arg1 arg2
```

### Jobs: reusable scripts in `jobs/`
Example: **`jobs/example/git-script.sh`** clones a repo at a commit and runs a script from it, from the script's own folder (so a script can source its neighbours, e.g. `. ./lib.sh`):
```bash
./scripts/vm/run.sh -v dbg-deb12 -x jobs/example/git-script.sh -- \
         https://github.com/you/project.git main tests/smoke.sh arg1

./scripts/vm/run.sh -v dbg-rhel9 -e SOME_VAR=value -x jobs/example/git-script.sh -- \
         https://github.com/you/project.git <sha|branch|tag> tests/install.sh
```
- Arguments: `REPO COMMIT PATH/IN/REPO [ARGS...]`. ARGS go to the script, and variables set with `-e` are inherited by it.
- `-e GIT_JOB_WORKDIR=dir` runs from another folder (relative to the repo root, `.` = root). `-e GIT_JOB_DIR=path` changes where it clones (default `~/work`).
- The first output line shows the exact SHA that ran.
- Quote arguments that contain `#`, `&` or spaces.

Add your own jobs to `jobs/` the same way: any script that takes arguments and runs on a fresh VM.

### Results
Each run gets `results/<vm>/<date-time>/`:

| File | Content |
|---|---|
| `job.txt` | vm, IP, what ran (command or script + args), env, start/end, exit code |
| `job-script` | copy of the local script that ran (with `-x`) |
| `output.log` | everything it printed |
| `ip.txt` | the VM's IP during the run |
| `domain.xml` | the run VM's definition as it ran |

### Settings
| Variable | Default | Meaning |
|---|---|---|
| `KEEP` | 0 | `1` leaves the run VM running afterwards, to inspect it |
| `SSH_KEY` | `~/.ssh/tf-libvirt-sandbox` | private key |
| `LIBVIRT_URI` / `POOL` | `qemu:///system` / `default` | must match the Terraform variables |

VM size comes from `memory`/`vcpu` in `vms.auto.tfvars`.

### Runs on several VMs at once
```bash
J="-x jobs/example/git-script.sh -- https://github.com/you/project.git main"
./scripts/vm/run.sh -v dbg-deb12 $J tests/smoke.sh > /dev/null &
./scripts/vm/run.sh -v dbg-rhel9 $J tests/smoke.sh > /dev/null &
wait
```
Keep the total RAM a few GB below what `free -h` shows as available.

### Inspect a run
```bash
./scripts/vm/ssh.sh                          # list running run VMs
./scripts/vm/ssh.sh run-dbg-deb12            # shell on it while it runs
KEEP=1 ./scripts/vm/run.sh -v dbg-deb12 ...  # leave it running after the command/job ends
./scripts/vm/ssh.sh run-dbg-deb12            # poke around
./scripts/vm/clean.sh run-dbg-deb12          # then stop it and reset its overlay
```

### After a crash
`run.sh` stops the run VM and resets its overlay on success, failure and Ctrl-C. After a `kill -9` or a laptop crash:
```bash
./scripts/vm/clean.sh                        # stops every run VM and resets every run overlay
```
`clean.sh` never deletes what Terraform made.

---

## 4. Changing things

Always run `terraform plan` first. `~ update in-place` keeps a resource, `-/+ must be replaced` rebuilds it.

| You change | Effect |
|---|---|
| add a VM to `vms` | only that VM is built |
| remove a VM | only that VM's disks and VMs are deleted (and its base image, if no other VM uses it) |
| rename a VM key | remove + add (and a new MAC) |
| `image`, `memory`, `vcpu`, `mac`, `init` | that VM is rebuilt: fresh prepared disk, run overlay and both VMs |
| `cloud-init/*.yaml` or the SSH key | every VM using it is rebuilt |

`plan`/`apply` **refuses while a run VM is running** (it would replace disks under it): let the run finish or `./scripts/vm/clean.sh` first.

Force a clean rebuild of one VM:
```bash
terraform apply -replace='libvirt_volume.disk["dbg-deb12"]'
```
Cloud image URLs point at "latest". To refresh a base image: `terraform apply -replace='libvirt_volume.base["debian-12"]'`. Its VMs are rebuilt with it.

## 5. Remove everything
```bash
./scripts/vm/clean.sh && terraform destroy
```
Left behind (small, harmless): `results/`, `.terraform/` and state files in this folder, the SSH key, the Terraform binary, the installed packages.
