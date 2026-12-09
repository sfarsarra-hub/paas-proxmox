#!/usr/bin/env bash
# Installe Nginx et l'environnement d'exécution du framework choisi.
# Appelé à distance par Terraform, en root.
set -euo pipefail

FRAMEWORK="${FRAMEWORK:-static}"
export DEBIAN_FRONTEND=noninteractive

echo "==> Mise à jour des paquets"
apt-get update -qq
apt-get install -y -qq nginx git curl ca-certificates >/dev/null

case "$FRAMEWORK" in
  django|flask)
    echo "==> Python, venv et pip"
    apt-get install -y -qq python3 python3-venv python3-pip >/dev/null
    ;;
  node)
    echo "==> Node.js 20 (dépôt NodeSource)"
    curl -fsSL https://deb.nodesource.com/setup_20.x | bash - >/dev/null
    apt-get install -y -qq nodejs >/dev/null
    ;;
  laravel)
    echo "==> PHP-FPM et Composer"
    apt-get install -y -qq php-fpm php-cli php-mbstring php-xml php-curl php-zip \
      php-bcmath php-sqlite3 unzip >/dev/null
    curl -fsSL https://getcomposer.org/installer -o /tmp/composer-setup.php
    php /tmp/composer-setup.php --install-dir=/usr/local/bin --filename=composer >/dev/null
    rm -f /tmp/composer-setup.php
    ;;
  static)
    echo "==> Site statique : Nginx seul"
    ;;
  *)
    echo "Framework inconnu : $FRAMEWORK" >&2
    exit 1
    ;;
esac

# Le site par défaut de Nginx occupe le port 80 et le nom par défaut :
# on le retire, chaque application a son propre vhost.
rm -f /etc/nginx/sites-enabled/default

systemctl enable nginx >/dev/null 2>&1 || true
systemctl restart nginx

echo "==> Environnement $FRAMEWORK prêt ($(nginx -v 2>&1))"
