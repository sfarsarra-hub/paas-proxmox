#!/usr/bin/env bash
# À exécuter SUR LE NŒUD PROXMOX (en root) une seule fois.
# Construit un template LXC Ubuntu avec sshd actif, indispensable pour que
# Terraform puisse copier et exécuter les scripts de déploiement.
#
#   bash build_lxc_template.sh
set -euo pipefail

CTID="${CTID:-8000}"
CT_STORAGE="${CT_STORAGE:-local-lvm}"
BASE_TEMPLATE="${BASE_TEMPLATE:-}"
OUT_NAME="${OUT_NAME:-ubuntu-24.04-paas_amd64.tar.zst}"
CACHE="/var/lib/vz/template/cache"

pveam update >/dev/null
# Le suffixe de version du template change d'un dépôt à l'autre : on prend
# celui que le nœud propose réellement, sinon la référence serait introuvable.
if [ -z "${BASE_TEMPLATE:-}" ]; then
  BASE_TEMPLATE="$(pveam available --section system | awk '/ubuntu-24\.04-standard/{print $2; exit}')"
fi
[ -n "${BASE_TEMPLATE:-}" ] || { echo "Aucun template ubuntu-24.04-standard proposé par pveam." >&2; exit 1; }
echo "==> Template de base : $BASE_TEMPLATE"
pveam download local "$BASE_TEMPLATE" >/dev/null || true

# Non privilégié : un jeton d'API Proxmox ne peut créer que des conteneurs
# non privilégiés (le privilégié est réservé à root@pam).
echo "==> Conteneur temporaire $CTID"
pct create "$CTID" "local:vztmpl/$BASE_TEMPLATE" \
  --hostname paas-lxc-template \
  --storage "$CT_STORAGE" --rootfs "$CT_STORAGE:8" \
  --unprivileged 1 --features nesting=1 \
  --net0 name=eth0,bridge=vmbr0,ip=dhcp
pct start "$CTID"
sleep 5

echo "==> Installation de sshd dans le modèle"
pct exec "$CTID" -- bash -c 'apt-get update -qq && apt-get install -y -qq openssh-server >/dev/null && systemctl enable ssh'
# Postfix installe des noeuds de périphérique (dev/random, dev/urandom) que
# l'extraction d'un conteneur non privilégié ne peut pas recréer : on les
# supprime du modèle, sinon « pct create » échoue avec « Cannot mknod ».
pct exec "$CTID" -- bash -c 'rm -f /var/spool/postfix/dev/random /var/spool/postfix/dev/urandom' || true
pct stop "$CTID"

echo "==> Export vers $CACHE/$OUT_NAME"
vzdump "$CTID" --mode stop --compress zstd --dumpdir /tmp >/dev/null
mv "$(ls -t /tmp/vzdump-lxc-$CTID-*.tar.zst | head -n1)" "$CACHE/$OUT_NAME"
chmod 644 "$CACHE/$OUT_NAME"
pct destroy "$CTID"

echo "==> Template prêt : local:vztmpl/$OUT_NAME (PVE_LXC_TEMPLATE)"
