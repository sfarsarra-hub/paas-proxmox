variable "proxmox_endpoint" {
  type        = string
  description = "URL de l'API Proxmox VE, par ex. https://192.168.1.15:8006/"
}

variable "proxmox_api_token" {
  type        = string
  sensitive   = true
  description = "Jeton API (TF_VAR_proxmox_api_token), jamais écrit dans un fichier"
}

variable "proxmox_insecure" {
  type        = bool
  default     = true
  description = "Accepter le certificat auto-signé du labo"
}

variable "node_name" {
  type        = string
  description = "Nœud Proxmox cible"
}

variable "template_vm_id" {
  type        = number
  description = "VMID du template cloud-init Ubuntu à cloner"
}

variable "storage" {
  type        = string
  description = "Stockage des disques (ST1 dans le labo)"
}

variable "bridge" {
  type        = string
  default     = "vmbr0"
  description = "Bridge réseau"
}

variable "ip_address" {
  type        = string
  description = "Adresse IP réservée pour la machine"
}

variable "cidr" {
  type        = number
  default     = 24
  description = "Masque de sous-réseau"
}

variable "gateway" {
  type        = string
  description = "Passerelle par défaut"
}

variable "dns" {
  type        = string
  description = "Serveur DNS"
}

variable "cores" {
  type        = number
  description = "Nombre de vCPU"
}

variable "memory" {
  type        = number
  description = "Mémoire en Mo"
}

variable "disk_size" {
  type        = number
  description = "Taille du disque en Go"
}

variable "app_name" {
  type        = string
  description = "Nom de l'application déployée"
}

variable "vm_name" {
  type        = string
  description = "Nom de la VM dans Proxmox"
}

variable "ssh_user" {
  type        = string
  default     = "ubuntu"
  description = "Utilisateur créé par cloud-init"
}

variable "ssh_public_key" {
  type        = string
  description = "Clé publique injectée dans la VM"
}

variable "ssh_private_key" {
  type        = string
  sensitive   = true
  description = "Chemin de la clé privée utilisée par les provisioners"
}

variable "scripts_dir" {
  type        = string
  description = "Répertoire des scripts install_framework.sh / deploy_app.sh"
}

variable "framework" {
  type        = string
  description = "django | flask | node | laravel | static"
}

variable "repo_url" {
  type        = string
  description = "Dépôt GitHub de l'application"
}

variable "branch" {
  type        = string
  default     = "main"
  description = "Branche à déployer"
}
