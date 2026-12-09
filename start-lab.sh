#!/usr/bin/env bash
# Démarre tout le labo puis lance la plateforme :
#   bash start-lab.sh
#
# 1. VM VMware (Proxmox) : ressources vérifiées/ajustées, puis démarrage.
# 2. Attente du SSH du nœud Proxmox.
# 3. Template VM prêt pour l'émulation (kvm=0, pas de dist-upgrade).
# 4. Portail Flask (.env, venv, Terraform) puis ouverture de l'interface.
#
# Surcharges utiles (environnement) :
#   PAAS_LAB_VMX      chemin du .vmx      PAAS_LAB_NODE   IP du nœud Proxmox
#   PAAS_LAB_VCPUS    vCPU de la VM       PAAS_LAB_MEM_MB RAM de la VM (Mo)
#   PAAS_VMRUN        chemin de vmrun     PAAS_LAB_SSH_KEY clé root du nœud
#   PAAS_OPEN_BROWSER 0 pour ne pas ouvrir Chrome
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/app.py" ]; then
  PROJECT="$SCRIPT_DIR"
else
  PROJECT="${PAAS_HOME:-$HOME/Desktop/study/cloud/paas-proxmox}"
fi
[ -f "$PROJECT/app.py" ] || { echo "ERREUR : projet introuvable ($PROJECT)." >&2; exit 1; }
cd "$PROJECT" || exit 1

VMRUN="${PAAS_VMRUN:-/c/Program Files/VMware/VMware Workstation/vmrun.exe}"
VMX_WIN="${PAAS_LAB_VMX:-C:\\Users\\MSI\\Downloads\\GLSI\\lab\\vm\\pve9-lab.vmx}"
NODE="${PAAS_LAB_NODE:-192.168.177.157}"
KEY="${PAAS_LAB_SSH_KEY:-$HOME/.ssh/id_ed25519}"
VCPUS="${PAAS_LAB_VCPUS:-8}"
MEM_MB="${PAAS_LAB_MEM_MB:-9216}"
TEMPLATE_ID="${PAAS_LAB_TEMPLATE_ID:-9000}"
PORTAL="http://127.0.0.1:${PAAS_PORT:-5000}"

win_path() {
  case "$1" in
    *\\*) printf '%s' "$1" ;;
    *) if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi ;;
  esac
}
posix_path() {
  case "$1" in
    *\\*) if command -v cygpath >/dev/null 2>&1; then cygpath -u "$1"; else printf '%s' "$1"; fi ;;
    *) printf '%s' "$1" ;;
  esac
}
die() { echo "ERREUR : $*" >&2; exit 1; }

SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
          -o ConnectTimeout=5 -i "$KEY")
on_node() { ssh "${SSH_OPTS[@]}" "root@$NODE" "$@" 2>/dev/null; }

[ -f "$PROJECT/.env" ] || die "pas de .env — lancer : bash setup-proxmox.sh --token 'portail@pve!terraform=SECRET'"
[ -f "$KEY" ] || die "clé SSH absente : $KEY"

# --- 1. VM VMware -----------------------------------------------------------
echo "==> VM Proxmox ($VMX_WIN)"
if [ ! -x "$VMRUN" ]; then
  die "vmrun introuvable : $VMRUN (PAAS_VMRUN=... si VMware est ailleurs)."
fi
VMX_LOCAL="$(posix_path "$VMX_WIN")"
[ -f "$VMX_LOCAL" ] || die "fichier .vmx introuvable : $VMX_WIN"

running=0
if "$VMRUN" -T ws list 2>/dev/null | grep -qi "pve9-lab"; then
  running=1
fi

current_vcpus="$(sed -n 's/^numvcpus = "\([0-9]*\)"/\1/p' "$VMX_LOCAL" | head -n1)"
current_mem="$(sed -n 's/^memsize = "\([0-9]*\)"/\1/p' "$VMX_LOCAL" | head -n1)"
need_edit=0
[ "${current_vcpus:-0}" = "$VCPUS" ] || need_edit=1
[ "${current_mem:-0}" = "$MEM_MB" ] || need_edit=1

if [ "$need_edit" = "1" ]; then
  if [ "$running" = "1" ]; then
    echo "    ATTENTION : ${current_vcpus:-?} vCPU / ${current_mem:-?} Mo en cours ;"
    echo "    $VCPUS vCPU / $MEM_MB Mo demandés — arrêter la VM pour appliquer."
  else
    echo "    Ressources : ${current_vcpus:-?} vCPU / ${current_mem:-?} Mo -> $VCPUS vCPU / $MEM_MB Mo"
    sed -i "s/^numvcpus = \"[0-9]*\"/numvcpus = \"$VCPUS\"/;
            s/^cpuid.coresPerSocket = \"[0-9]*\"/cpuid.coresPerSocket = \"$((VCPUS / 2 > 0 ? VCPUS / 2 : 1))\"/;
            s/^memsize = \"[0-9]*\"/memsize = \"$MEM_MB\"/" "$VMX_LOCAL"
  fi
else
  echo "    $VCPUS vCPU / $MEM_MB Mo"
fi

if [ "$running" = "1" ]; then
  echo "    déjà démarrée"
else
  "$VMRUN" -T ws start "$VMX_WIN" nogui || die "démarrage VMware impossible."
  echo "    démarrée"
fi

# --- 2. SSH du nœud Proxmox -------------------------------------------------
echo "==> Attente du nœud $NODE"
node_up=0
for _ in $(seq 1 90); do
  if on_node true; then node_up=1; break; fi
  sleep 2
done
if [ "$node_up" != "1" ]; then
  echo "    Le nœud ne répond pas encore. Console VMware : tail -f /var/log/pveproxy/access.log" >&2
  die "SSH injoignable sur root@$NODE."
fi
echo "    nœud joignable"

# --- 3. Template prêt pour l'émulation --------------------------------------
# Sans KVM imbriqué fonctionnel, un clone accéléré reste bloqué au boot : le
# template porte kvm=0, et le dist-upgrade du premier démarrage est coupé.
config="$(on_node "qm config $TEMPLATE_ID")" || die "template VMID $TEMPLATE_ID introuvable sur le nœud."
if ! printf '%s\n' "$config" | grep -q '^kvm: 0'; then
  on_node "qm set $TEMPLATE_ID --kvm 0" && echo "    template $TEMPLATE_ID : kvm=0 (émulation)"
fi
if printf '%s\n' "$config" | grep -q '^ciupgrade: 1'; then
  on_node "qm set $TEMPLATE_ID --ciupgrade 0" && echo "    template $TEMPLATE_ID : ciupgrade=0"
fi
on_node 'printf "    nœud : %s vCPU, %s Mo RAM, %s\n" "$(nproc)" "$(free -m | awk "/^Mem:/{print \$2}")" "$(ls /dev/kvm >/dev/null 2>&1 && echo "/dev/kvm présent" || echo "sans KVM (émulation)")"'

# --- 4. Portail -------------------------------------------------------------
echo "==> Portail"
portal_up=0
for _ in $(seq 1 60); do
  if curl -sf --max-time 2 "$PORTAL/api/health" >/dev/null 2>&1; then portal_up=1; break; fi
  sleep 1
done
if [ "$portal_up" != "1" ]; then
  if command -v cmd.exe >/dev/null 2>&1 && command -v cygpath >/dev/null 2>&1; then
    # Windows : le portail part dans sa propre console minimisée.
    # Fermer la fenêtre du lanceur ne l'arrête donc plus (nohup reste attaché à la console).
    PORTAL_WRAP="$PROJECT/data/portal-bg.cmd"
    BASH_BIN="$(command -v bash)"
    for _cand in "/c/Program Files/Git/usr/bin/bash.exe" "/c/Program Files/Git/bin/bash.exe"; do
      [ -x "$_cand" ] && { BASH_BIN="$_cand"; break; }
    done
    BASH_WIN="$(cygpath -w "$BASH_BIN")"
    {
      printf '@echo off\r\n'
      printf 'set PAAS_OPEN_BROWSER=0\r\n'
      printf 'cd /d "%%~dp0.."\r\n'
      printf '"%s" run.sh >> "data\\run.out" 2>&1\r\n' "$BASH_WIN"
    } > "$PORTAL_WRAP"
    if command -v powershell.exe >/dev/null 2>&1; then
      powershell.exe -NoProfile -Command "Start-Process -WindowStyle Minimized -FilePath '$(cygpath -w "$PORTAL_WRAP")'" >/dev/null 2>&1 || true
    else
      cmd.exe //c start "paas-portal" //min "$(cygpath -w "$PORTAL_WRAP")" >/dev/null 2>&1 || true
    fi
  else
    PAAS_OPEN_BROWSER=0 nohup bash "$PROJECT/run.sh" > "$PROJECT/data/run.out" 2>&1 &
  fi
  echo "    lancement (bash run.sh), log : $PROJECT/data/run.out"
  for _ in $(seq 1 90); do
    if curl -sf --max-time 2 "$PORTAL/api/health" >/dev/null 2>&1; then portal_up=1; break; fi
    sleep 2
  done
fi
if [ "$portal_up" != "1" ]; then
  tail -n 20 "$PROJECT/data/run.out" 2>/dev/null
  die "le portail ne répond pas sur $PORTAL."
fi

echo "==> État"
curl -s --max-time 5 "$PORTAL/api/health"; echo
curl -s --max-time 5 "$PORTAL/api/deployments" |
  sed -n 's/.*"name":"\([^"]*\)".*"ip":"\([^"]*\)".*"status":"\([^"]*\)".*/    \1  \2  \3/p'

# run.sh voit l'instance déjà en écoute : il ouvre l'interface et rend la main.
echo "==> Interface : $PORTAL"
exec bash "$PROJECT/run.sh"
