resource "proxmox_virtual_environment_container" "app" {
  node_name = var.node_name
  # Un jeton d'API ne peut pas créer de conteneur privilégié.
  unprivileged = true
  started      = true
  tags         = ["paas", var.app_name]

  # Ubuntu 24.04 (systemd-networkd) ne monte pas eth0 sur PVE 9 sans nesting :
  # /proc et /sys restent bridés, l'adresse IP n'est jamais appliquée et SSH
  # ne répond pas. PAAS_LXC_NESTING=0 retire ce bloc si le jeton refuse les
  # drapeaux de fonctionnalités.
  dynamic "features" {
    for_each = var.lxc_nesting ? [1] : []
    content {
      nesting = true
    }
  }


  cpu {
    cores = var.cores
  }

  memory {
    dedicated = var.memory
  }

  disk {
    datastore_id = var.lxc_storage
    size         = var.disk_size
  }

  operating_system {
    template_file_id = var.template_file_id
    type             = "ubuntu"
  }

  network_interface {
    name   = "eth0"
    bridge = var.bridge
  }

  initialization {
    hostname = var.vm_name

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
      keys = [var.ssh_public_key]
    }
  }

  connection {
    type        = "ssh"
    host        = var.ip_address
    user        = "root"
    private_key = file(var.ssh_private_key)
    timeout     = "10m"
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
      "chmod +x /tmp/install_framework.sh /tmp/deploy_app.sh",
      "FRAMEWORK='${var.framework}' bash /tmp/install_framework.sh",
      "FRAMEWORK='${var.framework}' REPO='${var.repo_url}' BRANCH='${var.branch}' APP_NAME='${var.app_name}' bash /tmp/deploy_app.sh",
    ]
  }
}
