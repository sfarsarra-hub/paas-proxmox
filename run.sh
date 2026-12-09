#!/usr/bin/env bash
# Lance la plateforme (Git Bash / Linux / macOS) : bash run.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/app.py" ]; then
  PROJECT="$SCRIPT_DIR"
else
  PROJECT="${PAAS_HOME:-$HOME/Desktop/study/cloud/paas-proxmox}"
fi

fail() { echo "ERREUR : $*" >&2; exit 1; }

# Python et Terraform sont natifs : chemins Windows.
to_win_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi
}

# Accepte C:\Users\... et /c/Users/...
to_posix_path() {
  case "$1" in
    *\\*) if command -v cygpath >/dev/null 2>&1; then cygpath -u "$1"; else printf '%s' "$1"; fi ;;
    *) printf '%s' "$1" ;;
  esac
}

[ -f "$PROJECT/app.py" ] || fail "projet introuvable : $PROJECT (définissez PAAS_HOME)."
echo "==> Projet : $PROJECT"
cd "$PROJECT" || fail "impossible d'entrer dans $PROJECT."
export PYTHONIOENCODING=utf-8

PYTHON="${PYTHON:-python}"
command -v "$PYTHON" >/dev/null 2>&1 || fail "python introuvable dans le PATH."

VENV=".venv"
if [ -x "$VENV/Scripts/python.exe" ]; then
  PY="$VENV/Scripts/python.exe"
elif [ -x "$VENV/bin/python" ]; then
  PY="$VENV/bin/python"
else
  echo "==> Création de l'environnement virtuel"
  "$PYTHON" -m venv "$VENV"
  if [ -x "$VENV/Scripts/python.exe" ]; then PY="$VENV/Scripts/python.exe"; else PY="$VENV/bin/python"; fi
fi

echo "==> Dépendances Python"
"$PY" -m pip install -q --upgrade pip >/dev/null 2>&1 || true
"$PY" -m pip install -q -r requirements.txt

find_terraform() {
  local candidate
  candidate="$(command -v "${TERRAFORM_BIN:-terraform}" 2>/dev/null || true)"
  [ -n "$candidate" ] && { printf '%s' "$candidate"; return 0; }
  for candidate in \
    "$PROJECT/tools/terraform.exe" \
    "$PROJECT/tools/terraform" \
    "/c/terraform/terraform.exe" \
    "/c/ProgramData/chocolatey/bin/terraform.exe" \
    "${LOCALAPPDATA:-/nonexistent}/Programs/Terraform/terraform.exe" \
    "/usr/local/bin/terraform" \
    "/usr/bin/terraform"; do
    [ -x "$candidate" ] && { printf '%s' "$candidate"; return 0; }
  done
  return 1
}

download_terraform() {
  local version="${TF_VERSION:-1.9.8}" url archive
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) url="https://releases.hashicorp.com/terraform/${version}/terraform_${version}_windows_amd64.zip" ;;
    Darwin*) url="https://releases.hashicorp.com/terraform/${version}/terraform_${version}_darwin_arm64.zip" ;;
    *) url="https://releases.hashicorp.com/terraform/${version}/terraform_${version}_linux_amd64.zip" ;;
  esac
  mkdir -p "$PROJECT/tools"
  archive="$PROJECT/tools/terraform.zip"
  echo "==> Téléchargement de Terraform ${version}"
  echo "    $url"
  curl -fL --progress-bar "$url" -o "$archive" || return 1
  python -c "import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$archive" "$PROJECT/tools" || return 1
  rm -f "$archive"
  chmod +x "$PROJECT/tools/terraform"* 2>/dev/null || true
  [ -x "$PROJECT/tools/terraform.exe" ] || [ -x "$PROJECT/tools/terraform" ]
}

if TERRAFORM_BIN="$(find_terraform)"; then
  echo "==> Terraform : $("$TERRAFORM_BIN" version | head -n1)"
else
  [ "${PAAS_NO_DOWNLOAD:-0}" = "1" ] && fail "Terraform absent (téléchargement désactivé par PAAS_NO_DOWNLOAD=1)."
  echo "Terraform n'est pas installé : téléchargement automatique dans tools/ (~30 Mo)"
  download_terraform || fail "téléchargement de Terraform impossible (réseau ?)."
  TERRAFORM_BIN="$PROJECT/tools/terraform.exe"
  [ -x "$TERRAFORM_BIN" ] || TERRAFORM_BIN="$PROJECT/tools/terraform"
  echo "==> Terraform : $("$TERRAFORM_BIN" version | head -n1)"
fi
export TERRAFORM_BIN="$(to_win_path "$TERRAFORM_BIN")"

# Lecture ligne à ligne : ". .env" mangerait les antislash des chemins Windows.
load_env() {
  local line key value
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in *=*) ;; *) continue ;; esac
    key="${line%%=*}"
    value="${line#*=}"
    case "$key" in *[!A-Za-z0-9_]*) continue ;; esac
    value="${value%\"}"; value="${value#\"}"
    export "$key=$value"
  done < "$1"
}

if [ -f "$PROJECT/.env" ]; then
  echo "==> Chargement de $PROJECT/.env"
  load_env "$PROJECT/.env"
fi

if [ -z "${PROXMOX_API_TOKEN:-}" ]; then
  echo "Aucun jeton Proxmox configuré — ce lanceur ne demande jamais de mot de passe." >&2
  echo "Configuration en une commande, sans mot de passe :" >&2
  echo "  bash $(dirname "$0")/setup-proxmox.sh --token 'portail@pve!terraform=LE_SECRET'" >&2
  echo "Jeton à créer dans Proxmox : noeud > Shell > pveum user token add portail@pve terraform --privsep 0" >&2
  echo "Puis le coller dans .env :  echo 'PROXMOX_API_TOKEN=...' >> .env" >&2
  fail "jeton Proxmox absent (aucune saisie interactive)."
fi
case "$PROXMOX_API_TOKEN" in
  *"@"*"!"*"="*) ;;
  *) echo "ATTENTION : le jeton ne ressemble pas à user@realm!tokenid=secret." >&2 ;;
esac
export PROXMOX_API_TOKEN

KEY="$(to_posix_path "${PVE_SSH_PRIVATE_KEY:-$HOME/.ssh/id_ed25519}")"
case "$KEY" in "~/"*) KEY="$HOME/${KEY#\~/}" ;; esac
PUB="$(to_posix_path "${PVE_SSH_PUBLIC_KEY:-$KEY.pub}")"
if [ ! -f "$KEY" ]; then
  echo "==> Aucune clé SSH à $KEY — génération d'une paire dédiée"
  mkdir -p "$(dirname "$KEY")"
  ssh-keygen -q -t ed25519 -N "" -f "$KEY"
fi
[ -f "$PUB" ] || fail "clé publique introuvable : $PUB"
export PVE_SSH_PRIVATE_KEY="$(to_win_path "$KEY")"
export PVE_SSH_PUBLIC_KEY="$(to_win_path "$PUB")"
echo "==> Clé SSH : $KEY"

export PAAS_HOST="${PAAS_HOST:-127.0.0.1}"
export PAAS_PORT="${PAAS_PORT:-5000}"
URL="http://${PAAS_HOST}:${PAAS_PORT}"

find_chrome() {
  local candidate
  for candidate in \
    "${CHROME_BIN:-}" \
    "/c/Program Files/Google/Chrome/Application/chrome.exe" \
    "/c/Program Files (x86)/Google/Chrome/Application/chrome.exe" \
    "${LOCALAPPDATA:-/nonexistent}/Google/Chrome/Application/chrome.exe" \
    "/usr/bin/google-chrome" \
    "/usr/bin/google-chrome-stable" \
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"; do
    [ -n "$candidate" ] && [ -x "$candidate" ] && { printf '%s' "$candidate"; return 0; }
  done
  return 1
}

open_browser() {
  local url="$1" chrome
  if chrome="$(find_chrome)"; then
    echo "==> Ouverture dans Chrome : $chrome"
    "$chrome" "$url" >/dev/null 2>&1 &
    return 0
  fi
  echo "==> Chrome introuvable, ouverture dans le navigateur par défaut"
  if command -v cmd >/dev/null 2>&1; then
    cmd //c start "" "$url" >/dev/null 2>&1 || true
  elif command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$url" >/dev/null 2>&1 || true
  elif command -v open >/dev/null 2>&1; then
    open "$url" >/dev/null 2>&1 || true
  fi
}

# Instance déjà lancée sur ce port : on ouvre juste l'interface.
if command -v curl >/dev/null 2>&1 && curl -sf --max-time 2 "$URL/api/health" >/dev/null 2>&1; then
  echo "==> Une instance de la plateforme répond déjà sur $URL"
  [ "${PAAS_OPEN_BROWSER:-1}" = "1" ] && open_browser "$URL"
  exit 0
fi

if [ "${PAAS_OPEN_BROWSER:-1}" = "1" ]; then (
  sleep 3
  open_browser "$URL"
) & fi

echo "==> Interface : $URL   (Ctrl+C pour arrêter)"
exec "$PY" app.py
