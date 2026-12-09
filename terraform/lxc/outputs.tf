output "container_id" {
  description = "Identifiant du conteneur"
  value       = proxmox_virtual_environment_container.app.vm_id
}

output "ip_address" {
  description = "Adresse IP du conteneur"
  value       = var.ip_address
}

output "url" {
  description = "Adresse d'accès à l'application"
  value       = "http://${var.ip_address}"
}
