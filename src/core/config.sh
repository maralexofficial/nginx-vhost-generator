#!/usr/bin/env bash
# Shared configuration constants are intentionally consumed by files that source this module.
# shellcheck disable=SC2034

readonly APP_NAME="Nginx VHost Manager"
# The version lives in the VERSION file at the repository root; fall back to
# the last released version when the file is unavailable (e.g. config.sh is
# sourced outside the repository layout).
if [[ -n "${APP_ROOT:-}" && -s "${APP_ROOT}/VERSION" ]]; then
    APP_VERSION="$(<"${APP_ROOT}/VERSION")"
else
    APP_VERSION="0.4.0"
fi
readonly APP_VERSION
readonly APP_DESCRIPTION="A modular, safe Nginx virtual host management CLI."
readonly DEFAULT_WEB_ROOT="${WEB_ROOT_BASE:-/var/www}"
readonly DEFAULT_NGINX_AVAILABLE="${NGINX_SITES_AVAILABLE:-/etc/nginx/sites-available}"
readonly DEFAULT_NGINX_ENABLED="${NGINX_SITES_ENABLED:-/etc/nginx/sites-enabled}"
readonly DEFAULT_WEB_OWNER="${WEB_OWNER:-www-data}"
readonly DEFAULT_WEB_GROUP="${WEB_GROUP:-www-data}"
readonly DEFAULT_PHP_FPM_SOCKET="${PHP_FPM_SOCKET:-/run/php/php8.4-fpm.sock}"
# Shared HTTP-01 webroot (node1 standard): the challenge location of
# every VHost serves from here, so one directory answers for all
# domains. Derived from the web root base so test environments stay
# inside their own tree. CERTBOT_WEBROOT overrides it per invocation.
readonly DEFAULT_CERTBOT_WEBROOT="${DEFAULT_WEB_ROOT}/letsencrypt"
readonly DEFAULT_LOGROTATE_CONFIG="${LOGROTATE_CONFIG:-/etc/logrotate.d/nginx-vhosts}"
readonly DEFAULT_BACKUP_ROOT="${BACKUP_ROOT:-/var/backups/nginx-vhost-generator}"
# Custom stubs live in the configuration directory (not the program
# tree), so updates never overwrite them. NVM_STUBS_DIR overrides the
# directory, NVM_CONFIG_DIR relocates the whole configuration tree.
readonly DEFAULT_CONFIG_DIR="${NVM_CONFIG_DIR:-/etc/nginx-vhost-generator}"
readonly DEFAULT_CUSTOM_STUBS_DIR="${NVM_STUBS_DIR:-${DEFAULT_CONFIG_DIR}/stubs}"
# Persisted global logrotate settings (parsed as data, never sourced).
# NVM_LOGROTATE_SETTINGS overrides the file for tests/automation.
readonly DEFAULT_LOGROTATE_SETTINGS="${NVM_LOGROTATE_SETTINGS:-${DEFAULT_CONFIG_DIR}/logrotate.conf}"

# Environment overrides are operator input, but they are rendered
# into Nginx configs and root filesystem operations, so validate
# them like CLI input instead of trusting them blindly.
_nvm_config_valid=true
for _nvm_path in "$DEFAULT_WEB_ROOT" "$DEFAULT_NGINX_AVAILABLE" \
    "$DEFAULT_NGINX_ENABLED" "$DEFAULT_PHP_FPM_SOCKET" \
    "$DEFAULT_LOGROTATE_CONFIG" "$DEFAULT_BACKUP_ROOT" \
    "$DEFAULT_CONFIG_DIR" "$DEFAULT_CUSTOM_STUBS_DIR" \
    "$DEFAULT_LOGROTATE_SETTINGS"; do
    if [[ ! "$_nvm_path" =~ ^/[A-Za-z0-9._/-]*$ || "$_nvm_path" == *'..'* \
        || "$_nvm_path" == *'//'* || "$_nvm_path" == */. ]]; then
        printf '[FAIL] Invalid path in environment configuration: %s\n' "$_nvm_path" >&2
        _nvm_config_valid=false
    fi
done
for _nvm_name in "$DEFAULT_WEB_OWNER" "$DEFAULT_WEB_GROUP"; do
    if [[ ! "$_nvm_name" =~ ^[A-Za-z_][A-Za-z0-9_-]*$ ]]; then
        printf '[FAIL] Invalid owner/group in environment configuration: %s\n' "$_nvm_name" >&2
        _nvm_config_valid=false
    fi
done
unset _nvm_path _nvm_name
if [[ "$_nvm_config_valid" != true ]]; then
    unset _nvm_config_valid
    return 1 2>/dev/null || exit 1
fi
unset _nvm_config_valid
