#!/usr/bin/env bash
# Prépare Proxmox et écrit .env (aucune question, aucun mot de passe).
#   bash setup-proxmox.sh [--token 'portail@pve!terraform=...'] [--dry-run] [--no-launch]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/app.py" ]; then
  PROJECT="$SCRIPT_DIR"
else
  PROJECT="${PAAS_HOME:-$HOME/Desktop/study/cloud/paas-proxmox}"
fi

DRY_RUN=0
TOKEN=""
TOKEN_FILE=""
LAUNCH=1
PVE_HOST="${PVE_HOST:-192.168.111.157}"
PVE_SSH_PORT="${PVE_SSH_PORT:-22}"
PVE_ROOT_USER="${PVE_ROOT_USER:-root}"
TOKEN_USER="${TOKEN_USER:-portail@pve}"
TOKEN_ID="${TOKEN_ID:-terraform}"
ROLE="${ROLE:-PVEVMAdmin}"
# Valeurs écrites dans .env, surchargeables par l'environnement.
PVE_STORAGE="${PVE_STORAGE:-local-lvm}"
PVE_LXC_STORAGE="${PVE_LXC_STORAGE:-local-lvm}"
PVE_LXC_TEMPLATE="${PVE_LXC_TEMPLATE:-local:vztmpl/ubuntu-24.04-paas_amd64.tar.zst}"
PROXMOX_NODE="${PROXMOX_NODE:-pve}"
PVE_BRIDGE="${PVE_BRIDGE:-vmbr0}"
PVE_CIDR="${PVE_CIDR:-24}"
PVE_VM_TEMPLATE_ID="${PVE_VM_TEMPLATE_ID:-9000}"
# Repli si le nœud n'est pas joignable en SSH.
DEFAULT_GATEWAY="${DEFAULT_GATEWAY:-192.168.111.1}"
DEFAULT_IP_POOL="${DEFAULT_IP_POOL:-192.168.111.100-192.168.111.127}"

usage() {
  sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)    DRY_RUN=1 ;;
    --token)      TOKEN="${2:-}"; shift ;;
    --token-file) TOKEN_FILE="${2:-}"; shift ;;
    --host)       PVE_HOST="${2:-}"; shift ;;
    --no-launch)  LAUNCH=0 ;;
    -h|--help)    usage; exit 0 ;;
    *)            echo "Option inconnue : $1 (voir --help)" >&2; exit 2 ;;
  esac
  shift
done

fail() { echo "ERREUR : $*" >&2; exit 1; }
[ -f "$PROJECT/app.py" ] || fail "projet introuvable : $PROJECT (définissez PAAS_HOME)."

ENV_FILE="$PROJECT/.env"
KEY="${PVE_SSH_PRIVATE_KEY:-$HOME/.ssh/id_ed25519}"
case "$KEY" in "~/"*) KEY="$HOME/${KEY#\~/}" ;; esac

write_env() {
  local token="$1"
  cp -f "$ENV_FILE" "$ENV_FILE.bak" 2>/dev/null || true
  {
    echo "# Généré par setup-proxmox.sh — contient un secret, ne pas partager."
    echo "PROXMOX_ENDPOINT=https://${PVE_HOST}:8006/"
    echo "PROXMOX_API_TOKEN=${token}"
    echo "PVE_SSH_PRIVATE_KEY=${KEY}"
    echo "PVE_SSH_PUBLIC_KEY=${KEY}.pub"
    echo "PROXMOX_NODE=${PROXMOX_NODE}"
    echo "PVE_STORAGE=${PVE_STORAGE}"
    echo "PVE_VM_TEMPLATE_ID=${PVE_VM_TEMPLATE_ID}"
    echo "PVE_LXC_STORAGE=${PVE_LXC_STORAGE}"
    echo "PVE_LXC_TEMPLATE=${PVE_LXC_TEMPLATE}"
    echo "PVE_BRIDGE=${PVE_BRIDGE}"
    echo "PVE_GATEWAY=${PVE_GATEWAY}"
    echo "PVE_DNS=${PVE_DNS}"
    echo "PVE_CIDR=${PVE_CIDR}"
    echo "PAAS_IP_POOL=${PAAS_IP_POOL}"
    echo "PVE_SSH_USER=ubuntu"
  } > "$ENV_FILE"
  chmod 600 "$ENV_FILE" 2>/dev/null || true
  echo "==> Jeton enregistré dans $ENV_FILE"
  echo "==> Le lanceur ne demandera plus jamais rien."
}

ensure_key() {
  if [ ! -f "$KEY" ]; then
    echo "==> Génération d'une paire de clés SSH pour les machines créées"
    mkdir -p "$(dirname "$KEY")"
    ssh-keygen -q -t ed25519 -N "" -f "$KEY"
  fi
}

finish() {
  ensure_key
  if [ "$LAUNCH" = "1" ]; then
    echo "==> Lancement de la plateforme"
    exec bash "$PROJECT/run.sh"
  fi
  echo "Lancement manuel : bash $PROJECT/run.sh"
}

# Passerelle et sous-réseau réels du nœud (sinon .env garde 192.168.1.x).
detect_network() {
  local out addr gw
  command -v ssh >/dev/null 2>&1 || return 1
  out="$(ssh -p "$PVE_SSH_PORT" -o BatchMode=yes -o PasswordAuthentication=no \
        -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 \
        "${PVE_ROOT_USER}@${PVE_HOST}" \
        "ip -4 -o addr show ${PVE_BRIDGE} 2>/dev/null | awk '{print \$4; exit}'; ip route show default 2>/dev/null | awk '{print \$3; exit}'" \
        2>/dev/null)" || return 1
  addr="$(printf '%s\n' "$out" | sed -n 1p)"
  gw="$(printf '%s\n' "$out" | sed -n 2p)"
  case "$addr" in
    *.*.*.*/*) PVE_CIDR="${addr#*/}" ;;
    *) addr="" ;;
  esac
  if [ -n "$addr" ]; then
    local net="${addr%/*}"
    net="${net%.*}"
    [ -n "${PVE_GATEWAY:-}" ] || PVE_GATEWAY="$gw"
    [ -n "${PAAS_IP_POOL:-}" ] || PAAS_IP_POOL="${net}.100-${net}.127"
  fi
  [ -n "${PVE_GATEWAY:-}" ] || PVE_GATEWAY="$gw"
  return 0
}

if [ "$DRY_RUN" = "1" ]; then
  :
else
  detect_network || true
fi
PVE_GATEWAY="${PVE_GATEWAY:-$DEFAULT_GATEWAY}"
PAAS_IP_POOL="${PAAS_IP_POOL:-$DEFAULT_IP_POOL}"
PVE_DNS="${PVE_DNS:-$PVE_GATEWAY}"

if [ -n "$TOKEN_FILE" ]; then
  [ -f "$TOKEN_FILE" ] || fail "fichier de jeton introuvable : $TOKEN_FILE"
  TOKEN="$(tr -d '\r\n' < "$TOKEN_FILE")"
fi
if [ -n "$TOKEN" ]; then
  case "$TOKEN" in
    *"@"*"!"*"="*) ;;
    *) fail "jeton invalide : forme attendue user@realm!tokenid=secret" ;;
  esac
  [ "$DRY_RUN" = "1" ] && { echo "Écrirait $ENV_FILE avec PROXMOX_API_TOKEN=$TOKEN_USER!$TOKEN_ID=***"; exit 0; }
  write_env "$TOKEN"
  finish
  exit 0
fi

REMOTE=$(cat <<'REMOTE_SCRIPT'
set -e
pveum user add __USER__ --comment "PaaS Terraform" 2>/dev/null || true
pveum acl modify / --users __USER__ --roles __ROLE__
pveum user token remove __USER__ __TOKEN__ 2>/dev/null || true
if pveum user token add --help 2>&1 | grep -q -- '--output-format'; then
  pveum user token add __USER__ __TOKEN__ --privsep 0 --output-format json
else
  pveum user token add __USER__ __TOKEN__ --privsep 0
fi
REMOTE_SCRIPT
)
REMOTE_SCRIPT="${REMOTE//__USER__/$TOKEN_USER}"
REMOTE_SCRIPT="${REMOTE_SCRIPT//__TOKEN__/$TOKEN_ID}"
REMOTE_SCRIPT="${REMOTE_SCRIPT//__ROLE__/$ROLE}"

if [ "$DRY_RUN" = "1" ]; then
  echo "--- commandes exécutées sur ${PVE_ROOT_USER}@${PVE_HOST}:${PVE_SSH_PORT} (SSH par clé) ---"
  printf '%s\n' "$REMOTE_SCRIPT"
  exit 0
fi

command -v ssh >/dev/null 2>&1 || fail "ssh introuvable (Git pour Windows l'installe)."

reachable() {
  (exec 3<>"/dev/tcp/$1/$2") 2>/dev/null && { exec 3<&- 3>&-; return 0; }
  return 1
}

manual_hint() {
  echo >&2
  echo "Aucun mot de passe ne sera demandé. Deux façons de créer le jeton :" >&2
  echo >&2
  echo "  A. Dans l'interface web Proxmox (déjà connectée) : noeud > Shell, coller :" >&2
  printf '%s\n' "$REMOTE_SCRIPT" | sed 's/^/       /' >&2
  echo "     puis relancer : bash $(basename "$0") --token '${TOKEN_USER}!${TOKEN_ID}=LE_SECRET'" >&2
  echo >&2
  echo "  B. Autoriser la clé une seule fois : ssh-copy-id -p ${PVE_SSH_PORT} ${PVE_ROOT_USER}@${PVE_HOST}" >&2
  echo "     (cette commande demande le mot de passe root une seule fois, puis plus jamais)" >&2
}

if ! reachable "$PVE_HOST" "$PVE_SSH_PORT"; then
  echo "Le noeud ${PVE_HOST} ne répond pas sur le port ${PVE_SSH_PORT} : vous n'êtes pas sur le réseau du labo." >&2
  manual_hint
  fail "SSH injoignable — rien n'a été modifié."
fi

echo "==> SSH par clé vers ${PVE_ROOT_USER}@${PVE_HOST}:${PVE_SSH_PORT} (aucune invite de mot de passe)"
if ! OUTPUT="$(ssh -p "$PVE_SSH_PORT" -o BatchMode=yes -o PasswordAuthentication=no \
      -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 \
      "${PVE_ROOT_USER}@${PVE_HOST}" "bash -s" <<<"$REMOTE_SCRIPT" 2>&1)"; then
  echo "Connexion par clé refusée par le noeud :" >&2
  printf '%s\n' "$OUTPUT" | sed 's/^/    /' >&2
  manual_hint
  fail "jeton non créé."
fi

SECRET="$(printf '%s\n' "$OUTPUT" | python -c '
import re, sys
text = sys.stdin.read()
match = (re.search(r"\"value\"\s*:\s*\"([^\"]+)\"", text)
         or re.search(r"value\s*\|\s*([0-9a-f-]{20,})", text))
print(match.group(1) if match else "")
')"
[ -n "$SECRET" ] || fail "jeton non récupéré. Sortie du noeud :
$OUTPUT"

write_env "${TOKEN_USER}!${TOKEN_ID}=${SECRET}"
finish
