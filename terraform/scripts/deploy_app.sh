#!/usr/bin/env bash
# Clone le dépôt, installe les dépendances, crée le service systemd et le vhost Nginx.
# Appelé à distance par Terraform, en root.
set -euo pipefail

APP_NAME="${APP_NAME:?APP_NAME requis}"
FRAMEWORK="${FRAMEWORK:-static}"
REPO="${REPO:?REPO requis}"
BRANCH="${BRANCH:-main}"

APP_DIR="/opt/apps/${APP_NAME}"
VENV_DIR="${APP_DIR}/.venv"
APP_USER="app-${APP_NAME}"
SERVICE_FILE="/etc/systemd/system/${APP_NAME}.service"
NGINX_SITE="/etc/nginx/sites-available/${APP_NAME}"
LISTEN_PORT="${LISTEN_PORT:-8000}"

echo "==> Utilisateur système ${APP_USER}"
id -u "$APP_USER" >/dev/null 2>&1 || useradd --system --create-home --shell /usr/sbin/nologin "$APP_USER"

echo "==> Récupération de ${REPO} (branche ${BRANCH})"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR"
git clone --depth 1 --branch "$BRANCH" "$REPO" "$APP_DIR"
chown -R "$APP_USER":"$APP_USER" "$APP_DIR"

# ------------------------------------------------------------------ systemd
write_service() {
  local exec_line="$1"
  local extra_env="${2:-}"
  cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=PaaS — application ${APP_NAME} (${FRAMEWORK})
After=network.target

[Service]
User=${APP_USER}
WorkingDirectory=${APP_DIR}
${extra_env}
ExecStart=${exec_line}
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
}

# -------------------------------------------------------------------- nginx
write_proxy_site() {
  cat > "$NGINX_SITE" <<EOF
server {
    listen 80;
    server_name _;

    location / {
        proxy_pass http://127.0.0.1:${LISTEN_PORT};
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
}
EOF
}

write_static_site() {
  local web_root="${1:-$APP_DIR}"
  cat > "$NGINX_SITE" <<EOF
server {
    listen 80;
    server_name _;
    root ${web_root};
    index index.html;

    location / {
        try_files \$uri \$uri/ =404;
    }
}
EOF
}

case "$FRAMEWORK" in
  flask|django)
    echo "==> Environnement Python"
    python3 -m venv "$VENV_DIR"
    "$VENV_DIR/bin/pip" install --quiet --upgrade pip
    if [ -f "$APP_DIR/requirements.txt" ]; then
      "$VENV_DIR/bin/pip" install --quiet -r "$APP_DIR/requirements.txt"
    fi
    "$VENV_DIR/bin/pip" install --quiet gunicorn

    if [ "$FRAMEWORK" = "django" ]; then
      WSGI_FILE="$(cd "$APP_DIR" && find . -maxdepth 2 -name wsgi.py -not -path './.venv/*' | head -n1)"
      if [ -z "$WSGI_FILE" ]; then
        echo "wsgi.py introuvable : projet Django invalide" >&2
        exit 1
      fi
      WSGI_MODULE="$(echo "${WSGI_FILE#./}" | sed 's|/|.|g; s|\.py$||')"
      TARGET="${WSGI_MODULE}:application"
    else
      if [ -f "$APP_DIR/app.py" ]; then
        TARGET="app:app"
      elif [ -f "$APP_DIR/wsgi.py" ]; then
        TARGET="wsgi:app"
      else
        TARGET="app:app"
      fi
    fi

    chown -R "$APP_USER":"$APP_USER" "$APP_DIR"
    write_service "${VENV_DIR}/bin/gunicorn --workers 2 --bind 127.0.0.1:${LISTEN_PORT} ${TARGET}"
    write_proxy_site
    ;;

  node)
    echo "==> Dépendances Node.js"
    cd "$APP_DIR"
    if [ -f package-lock.json ]; then
      npm ci --omit=dev
    else
      npm install --omit=dev
    fi
    chown -R "$APP_USER":"$APP_USER" "$APP_DIR"
    # Le proxy Nginx pointe sur ${LISTEN_PORT} : on l'impose à l'application.
    write_service "/usr/bin/npm start" "Environment=PORT=${LISTEN_PORT}
Environment=NODE_ENV=production"
    write_proxy_site
    ;;

  laravel)
    echo "==> Dépendances Composer"
    cd "$APP_DIR"
    composer install --no-dev --no-interaction --quiet
    if [ -f .env.example ] && [ ! -f .env ]; then
      cp .env.example .env
      php artisan key:generate --force >/dev/null
    fi
    chown -R "$APP_USER":"$APP_USER" "$APP_DIR"
    PHP_SOCK="$(ls /run/php/php*-fpm.sock 2>/dev/null | head -n1)"
    cat > "$NGINX_SITE" <<EOF
server {
    listen 80;
    server_name _;
    root ${APP_DIR}/public;
    index index.php;

    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:${PHP_SOCK};
    }
}
EOF
    systemctl enable php*-fpm >/dev/null 2>&1 || true
    systemctl restart php*-fpm || true
    ;;

  static)
    echo "==> Site statique servi par Nginx"
    WEB_ROOT=""
    if [ -f "$APP_DIR/package.json" ] && grep -q '"build"' "$APP_DIR/package.json"; then
      echo "==> Front-end à builder (package.json avec script build)"
      if ! command -v npm >/dev/null 2>&1; then
        echo "==> Installation de Node.js pour le build"
        curl -fsSL https://deb.nodesource.com/setup_20.x | bash - >/dev/null
        apt-get install -y -qq nodejs >/dev/null
      fi
      cd "$APP_DIR"
      if [ -f package-lock.json ]; then
        npm ci
      else
        npm install
      fi
      npm run build
      for candidate in dist build; do
        if [ -f "$APP_DIR/$candidate/index.html" ]; then
          WEB_ROOT="$APP_DIR/$candidate"
          break
        fi
      done
      if [ -z "$WEB_ROOT" ]; then
        echo "Build terminé mais aucun index.html dans dist/ ou build/" >&2
        exit 1
      fi
    else
      WEB_ROOT="$APP_DIR"
    fi
    if [ ! -f "$WEB_ROOT/index.html" ]; then
      echo "index.html introuvable à la racine du dépôt" >&2
      exit 1
    fi
    chown -R www-data:www-data "$APP_DIR"
    write_static_site "$WEB_ROOT"
    ;;

  *)
    echo "Framework inconnu : $FRAMEWORK" >&2
    exit 1
    ;;
esac

# ------------------------------------------------------------ mise en ligne
ln -sf "$NGINX_SITE" "/etc/nginx/sites-enabled/${APP_NAME}"
nginx -t
systemctl reload nginx

if [ "$FRAMEWORK" != "static" ]; then
  systemctl daemon-reload
  systemctl enable "$APP_NAME" >/dev/null 2>&1
  systemctl restart "$APP_NAME"
  # Un démarrage à froid (gunicorn, npm start) peut dépasser 2 s : on patiente.
  for _ in $(seq 1 30); do
    if systemctl is-active --quiet "$APP_NAME"; then
      break
    fi
    sleep 1
  done
  if ! systemctl is-active --quiet "$APP_NAME"; then
    echo "Le service ${APP_NAME} n'a pas démarré :" >&2
    systemctl status "$APP_NAME" --no-pager --lines=20 >&2 || true
    exit 1
  fi
fi

echo "==> ${APP_NAME} déployée (${FRAMEWORK}) sur http://$(hostname -I | awk '{print $1}')"
