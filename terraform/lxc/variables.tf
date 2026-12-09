variable "proxmox_endpoint" {
  type        = string
  description = "URL de l'API Proxmox VE"
}

variable "proxmox_api_token" {
  type        = string
  sensitive   = true
  description = "Jeton API (TF_VAR_proxmox_api_token)"
}

variable "proxmox_insecure" {
  type        = bool
  default     = true
  description = "Accepter le certificat auto-signé"
}

variable "node_name" {
  type        = string
  description = "Nœud Proxmox cible"
}

variable "template_file_id" {
  type        = string
  description = "Template LXC, par ex. local:vztmpl/ubuntu-22.04-paas_amd64.tar.zst"
}

variable "lxc_storage" {
  type        = string
  description = "Stockage du disque du conteneur"
}

variable "lxc_nesting" {
  type        = bool
  default     = true
  description = "Expose procfs/sysfs : requis par systemd-networkd d'Ubuntu 24.04 sur PVE 9"
}

variable "bridge" {
  type        = string
  default     = "vmbr0"
  description = "Bridge réseau"
}

variable "ip_address" {
  type        = string
  description = "Adresse IP réservée"
}

variable "cidr" {
  type        = number
  default     = 24
  description = "Masque de sous-réseau"
}

variable "gateway" {
  type        = string
  description = "Passerelle"
}

variable "dns" {
  type        = string
  description = "DNS"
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
  description = "Nom de l'application"
}

variable "vm_name" {
  type        = string
  description = "Nom d'hôte du conteneur"
}

variable "ssh_public_key" {
  type        = string
  description = "Clé publique autorisée pour root"
}

variable "ssh_private_key" {
  type        = string
  sensitive   = true
  description = "Clé privée utilisée par les provisioners"
}

variable "scripts_dir" {
  type        = string
  description = "Répertoire des scripts"
}

variable "framework" {
  type        = string
  description = "django | flask | node | laravel | static"
}

variable "repo_url" {
  type        = string
  description = "Dépôt GitHub"
}

variable "branch" {
  type        = string
  default     = "main"
  description = "Branche"
}
