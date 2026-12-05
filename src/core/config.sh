#!/usr/bin/env bash
# Shared configuration constants are intentionally consumed by files that source this module.
# shellcheck disable=SC2034

readonly APP_NAME="Nginx VHost Manager"
readonly APP_VERSION="0.2.0"
readonly APP_DESCRIPTION="A modular, safe Nginx virtual host management CLI."
readonly DEFAULT_WEB_ROOT="${WEB_ROOT_BASE:-/var/www}"
readonly DEFAULT_NGINX_AVAILABLE="${NGINX_SITES_AVAILABLE:-/etc/nginx/sites-available}"
readonly DEFAULT_NGINX_ENABLED="${NGINX_SITES_ENABLED:-/etc/nginx/sites-enabled}"
readonly DEFAULT_WEB_OWNER="${WEB_OWNER:-www-data}"
readonly DEFAULT_WEB_GROUP="${WEB_GROUP:-www-data}"
readonly DEFAULT_PHP_FPM_SOCKET="${PHP_FPM_SOCKET:-}"
