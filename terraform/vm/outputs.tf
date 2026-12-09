output "vm_id" {
  description = "VMID créé dans Proxmox"
  value       = proxmox_virtual_environment_vm.app.vm_id
}

output "ip_address" {
  description = "Adresse IP de la machine"
  value       = var.ip_address
}

output "url" {
  description = "Adresse d'accès à l'application"
  value       = "http://${var.ip_address}"
}
