terraform {
  required_version = ">= 1.5"

  required_providers {
    libvirt = {
      source = "dmacvicar/libvirt"
      # 0.8.x: newer major versions were rewritten with a different schema
      version = "~> 0.8.0"
    }
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
  }
}

provider "libvirt" {
  uri = var.libvirt_uri
}
