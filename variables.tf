variable "libvirt_uri" {
  description = "libvirt connection; run.sh uses the same one (LIBVIRT_URI)"
  type        = string
  default     = "qemu:///system"
}

variable "pool" {
  description = "Storage pool for base images, prepared disks and run overlays"
  type        = string
  default     = "default"
}

variable "network" {
  description = "libvirt network the VMs attach to"
  type        = string
  default     = "default"
}

variable "ssh_pubkey_file" {
  description = "Public key installed for the sandbox user (see README: dedicated key)"
  type        = string
  default     = "~/.ssh/tf-libvirt-sandbox.pub"
}

variable "disk_gb" {
  description = "Virtual size of each prepared disk (and of every run overlay)"
  type        = number
  default     = 30
}

variable "images" {
  description = "Cloud images Terraform may download, by short name"
  type        = map(string)
  default = {
    "debian-12"    = "https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-genericcloud-amd64.qcow2"
    "debian-13"    = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
    "ubuntu-24.04" = "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
    "rocky-9"      = "https://dl.rockylinux.org/pub/rocky/9/images/x86_64/Rocky-9-GenericCloud-Base.latest.x86_64.qcow2"
    "almalinux-9"  = "https://repo.almalinux.org/almalinux/9/cloud/x86_64/images/AlmaLinux-9-GenericCloud-latest.x86_64.qcow2"
  }
}

variable "vms" {
  description = "Prepared VMs: name => settings. Edit vms.auto.tfvars, not this."
  type = map(object({
    image  = string
    memory = optional(number, 2048)       # MB, for preparation and for every run
    vcpu   = optional(number, 2)          # for preparation and for every run
    init   = optional(string, "base.yaml") # file in cloud-init/
    mac    = optional(string)                # default: derived from the VM name
  }))

  validation {
    condition     = alltrue([for k, v in var.vms : can(regex("^[A-Za-z0-9._-]+$", k))])
    error_message = "VM names may contain only letters, digits, '.', '_' and '-'."
  }
}
