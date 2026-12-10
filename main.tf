locals {
  ssh_key = trimspace(file(pathexpand(var.ssh_pubkey_file)))

  # only the images some VM actually uses get downloaded
  used_images = toset([for v in var.vms : v.image])

  user_data = {
    for name, v in var.vms : name => templatefile("${path.module}/cloud-init/${v.init}", {
      hostname = name
      ssh_key  = local.ssh_key
    })
  }

  # Fixed MAC per VM, derived from its name (or set in tfvars): the same after
  # every destroy/apply, and shared by the prepare VM and the run VM, which
  # never run at the same time.
  mac = {
    for name, v in var.vms : name => coalesce(v.mac, format("52:54:00:%s:%s:%s",
      substr(md5(name), 0, 2), substr(md5(name), 2, 2), substr(md5(name), 4, 2)))
  }

  # run VMs that are running right now (see scripts/terraform/tf-running-runs.sh)
  running_runs = trimspace(data.external.running_runs.result.running)
}

check "images_known" {
  assert {
    condition     = alltrue([for img in local.used_images : contains(keys(var.images), img)])
    error_message = "A VM uses an image that is not in var.images."
  }
}

# Asked at every plan: an apply must not replace disks under a running run VM.
data "external" "running_runs" {
  program = ["bash", "${path.module}/scripts/terraform/tf-running-runs.sh", var.libvirt_uri]
}

# 1. Base cloud images: downloaded by Terraform, deleted by terraform destroy.
resource "libvirt_volume" "base" {
  for_each = local.used_images

  name   = "${each.key}-base.qcow2"
  pool   = var.pool
  source = var.images[each.key]
  format = "qcow2"
}

# 2. cloud-init seed ISO per VM.
resource "libvirt_cloudinit_disk" "init" {
  for_each = var.vms

  name      = "${each.key}-init.iso"
  pool      = var.pool
  user_data = local.user_data[each.key]
  meta_data = yamlencode({
    # changes whenever the config changes, so cloud-init treats it as a new instance
    "instance-id"    = "${each.key}-${substr(sha1(local.user_data[each.key]), 0, 8)}"
    "local-hostname" = each.key
  })
}

# Holds each VM's settings (image, memory, vcpu, init, mac) so that a change to
# any of them triggers a fresh disk below.
resource "terraform_data" "spec" {
  for_each = var.vms
  input    = each.value
}

# 3. Prepared disk: overlay on the base image, prepared once by cloud-init.
resource "libvirt_volume" "disk" {
  for_each = var.vms

  name           = "${each.key}.qcow2"
  pool           = var.pool
  base_volume_id = libvirt_volume.base[each.value.image].id
  format         = "qcow2"
  size           = var.disk_gb * 1024 * 1024 * 1024

  lifecycle {
    # A disk can be prepared only once (cloud-init then disables itself), so
    # any change to the VM's config or settings needs a fresh disk. Everything
    # built on it (prepare VM, run overlay, run VM) is replaced with it.
    replace_triggered_by = [
      libvirt_cloudinit_disk.init[each.key],
      terraform_data.spec[each.key],
    ]
  }
}

# 4. Prepare VM: boots once, runs cloud-init, powers itself off.
resource "libvirt_domain" "vm" {
  for_each = var.vms

  name      = each.key
  memory    = each.value.memory
  vcpu      = each.value.vcpu
  cloudinit = libvirt_cloudinit_disk.init[each.key].id
  autostart = false

  cpu {
    mode = "host-passthrough"
  }

  network_interface {
    network_name   = var.network
    mac            = local.mac[each.key]
    wait_for_lease = false
  }

  disk {
    volume_id = libvirt_volume.disk[each.key].id
  }

  console {
    type        = "pty"
    target_type = "serial"
    target_port = "0"
  }

  lifecycle {
    # it is supposed to be off; don't let a later apply start it again
    ignore_changes = [running]
    precondition {
      condition     = local.running_runs == ""
      error_message = "Run VMs are running (${local.running_runs}). Let them finish or stop them with ./scripts/vm/clean.sh before terraform apply."
    }
  }
}

# 5. apply continues only once each prepare VM has finished cloud-init and powered off.
resource "terraform_data" "prepared" {
  for_each = var.vms

  triggers_replace = [
    libvirt_domain.vm[each.key].id,
    libvirt_volume.disk[each.key].id,
  ]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = {
      URI = var.libvirt_uri
      VM  = each.key
    }
    command = <<-EOT
      echo "waiting for $VM to finish cloud-init and power off..."
      for i in $(seq 1 180); do
        [ "$(virsh -c "$URI" domstate "$VM" 2>/dev/null)" = "shut off" ] && { echo "$VM ready"; exit 0; }
        sleep 5
      done
      echo "$VM did not power off within 15 minutes (look with: virsh console $VM)" >&2
      exit 1
    EOT
  }
}

# 6. Run overlay: empty copy-on-write layer on the prepared disk. run.sh resets
#    it (deletes and recreates it empty, same name) before and after each run.
resource "libvirt_volume" "run" {
  for_each = var.vms

  name           = "${each.key}-run.qcow2"
  pool           = var.pool
  base_volume_id = libvirt_volume.disk[each.key].id
  format         = "qcow2"
  size           = var.disk_gb * 1024 * 1024 * 1024

  depends_on = [terraform_data.prepared]
}

# 7. Run VM: same settings and MAC as the prepare VM, disk = the run overlay,
#    no cloud-init ISO. Defined once, never started by Terraform; run.sh starts it.
resource "libvirt_domain" "run" {
  for_each = var.vms

  name      = "run-${each.key}"
  memory    = each.value.memory
  vcpu      = each.value.vcpu
  autostart = false
  running   = false

  cpu {
    mode = "host-passthrough"
  }

  network_interface {
    network_name   = var.network
    mac            = local.mac[each.key]
    wait_for_lease = false
  }

  disk {
    volume_id = libvirt_volume.run[each.key].id
  }

  console {
    type        = "pty"
    target_type = "serial"
    target_port = "0"
  }

  lifecycle {
    # run.sh starts and stops it
    ignore_changes = [running]
    precondition {
      condition     = local.running_runs == ""
      error_message = "Run VMs are running (${local.running_runs}). Let them finish or stop them with ./scripts/vm/clean.sh before terraform apply."
    }
    precondition {
      condition     = length(distinct(values(local.mac))) == length(local.mac)
      error_message = "Two VMs got the same MAC address; set mac explicitly for one of them in vms.auto.tfvars."
    }
  }
}

output "prepared_vms" {
  description = "Names to pass to ./scripts/vm/run.sh -v"
  value       = sort(keys(var.vms))
}

output "macs" {
  description = "Fixed MAC address of each VM (prepare VM and run VM share it)"
  value       = local.mac
}
