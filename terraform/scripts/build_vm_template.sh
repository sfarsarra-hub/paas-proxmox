#!/usr/bin/env bash
# À exécuter SUR LE NŒUD PROXMOX (en root) une seule fois.
# Crée le template cloud-init Ubuntu dont chaque VM est clonée.
#
#   VMID=9000 STORAGE=local-lvm bash build_vm_template.sh
set -euo pipefail

VMID="${VMID:-9000}"
STORAGE="${STORAGE:-local-lvm}"
IMAGE_URL="${IMAGE_URL:-https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img}"
IMAGE="$(basename "$IMAGE_URL")"

if qm status "$VMID" >/dev/null 2>&1; then
  echo "VMID $VMID existe déjà — rien à faire." >&2
  exit 1
fi

cd /tmp
[ -f "$IMAGE" ] || curl -fLO "$IMAGE_URL"

echo "==> Création de la VM $VMID"
qm create "$VMID" \
  --name paas-ubuntu-cloudinit \
  --memory 1024 --cores 1 \
  --net0 virtio,bridge=${BRIDGE:-vmbr0} \
  --scsihw virtio-scsi-single \
  --ostype l26

echo "==> Import du disque dans $STORAGE"
qm importdisk "$VMID" "$IMAGE" "$STORAGE"
qm set "$VMID" --scsi0 "$STORAGE:vm-$VMID-disk-0"
qm set "$VMID" --ide2 "$STORAGE:cloudinit"
qm set "$VMID" --boot order=scsi0
qm set "$VMID" --serial0 socket --vga serial0
qm set "$VMID" --citype nocloud
qm set "$VMID" --agent enabled=1

qm template "$VMID"
echo "==> Template prêt : VMID $VMID (PVE_VM_TEMPLATE_ID=$VMID)"
