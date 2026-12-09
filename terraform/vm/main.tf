resource "proxmox_virtual_environment_vm" "app" {
  name      = var.vm_name
  node_name = var.node_name
  tags      = ["paas", var.app_name]
  started   = true

  clone {
    vm_id = var.template_vm_id
    full  = true
  }

  # L'image cloud Ubuntu ne contient pas qemu-guest-agent : attendre l'agent
  # bloquerait le déploiement (timeout 15m). Le provisioning passe par SSH.
  agent {
    enabled = false
  }

  cpu {
    cores = var.cores
    type  = "x86-64-v2-AES"
  }

  memory {
    dedicated = var.memory
  }

  disk {
    datastore_id = var.storage
    interface    = "scsi0"
    size         = var.disk_size
  }

  network_device {
    bridge = var.bridge
    model  = "virtio"
  }

  initialization {
    # Pas de dist-upgrade au premier démarrage : sur une machine émulée (sans
    # KVM imbriqué) il dépasse à lui seul le délai du déploiement.
    upgrade = false

    ip_config {
      ipv4 {
        address = "${var.ip_address}/${var.cidr}"
        gateway = var.gateway
      }
    }

    dns {
      servers = [var.dns]
    }

    user_account {
      username = var.ssh_user
      keys     = [var.ssh_public_key]
    }
  }

  connection {
    type        = "ssh"
    host        = var.ip_address
    user        = var.ssh_user
    private_key = file(var.ssh_private_key)
    timeout     = "15m"
  }

  provisioner "file" {
    source      = "${var.scripts_dir}/install_framework.sh"
    destination = "/tmp/install_framework.sh"
  }

  provisioner "file" {
    source      = "${var.scripts_dir}/deploy_app.sh"
    destination = "/tmp/deploy_app.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "cloud-init status --wait || true",
      "sudo -n chmod +x /tmp/install_framework.sh /tmp/deploy_app.sh",
      "sudo -n env FRAMEWORK='${var.framework}' bash /tmp/install_framework.sh",
      "sudo -n env FRAMEWORK='${var.framework}' REPO='${var.repo_url}' BRANCH='${var.branch}' APP_NAME='${var.app_name}' bash /tmp/deploy_app.sh",
    ]
  }
}
