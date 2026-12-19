#!/usr/bin/env bash
set -Eeuo pipefail
# Symlink hardening, Certbot argument allowlist, marker revalidation:
# hostile local state must never steer root writes or Certbot.
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
export APP_ROOT="$ROOT_DIR"
export WEB_ROOT_BASE="$TEST_ROOT/www"
export NGINX_SITES_AVAILABLE="$TEST_ROOT/available"
export NGINX_SITES_ENABLED="$TEST_ROOT/enabled"
export BACKUP_ROOT="$TEST_ROOT/backups"
mkdir -p "$WEB_ROOT_BASE" "$NGINX_SITES_AVAILABLE" "$NGINX_SITES_ENABLED" "$BACKUP_ROOT"
# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# Symlink components below the web root are detected.
mkdir -p "$WEB_ROOT_BASE/parent_example/subdomains" "$TEST_ROOT/foreign"
ln -s "$TEST_ROOT/foreign" "$WEB_ROOT_BASE/parent_example/subdomains/cms"
path_has_symlink_component "$WEB_ROOT_BASE" \
    "$WEB_ROOT_BASE/parent_example/subdomains/cms" \
    || fail "nested subdomains symlink not detected"
mkdir -p "$WEB_ROOT_BASE/real_example/logs"
path_has_symlink_component "$WEB_ROOT_BASE" "$WEB_ROOT_BASE/real_example" \
    && fail "real directory flagged as symlink"

# Adopt structure refuses a symlinked log file and does not chmod
# or chown its target.
mkdir -p "$WEB_ROOT_BASE/app_example/logs"
printf 'secret\n' > "$TEST_ROOT/foreign/target"
chmod 0600 "$TEST_ROOT/foreign/target"
ln -s "$TEST_ROOT/foreign/target" "$WEB_ROOT_BASE/app_example/logs/access.log"
if vhost_ensure_site_structure "$WEB_ROOT_BASE/app_example" proxy 2>/dev/null; then
    fail "ensure_site_structure accepted symlinked access.log"
fi
[[ "$(stat -c '%a' "$TEST_ROOT/foreign/target")" == 600 ]] \
    || fail "symlink target mode was changed"

# Backup refuses a site below a symlinked intermediate component.
if vhost_backup_site "$WEB_ROOT_BASE/parent_example/subdomains/cms" "$TEST_ROOT" 2>/dev/null; then
    fail "backup_site accepted symlinked intermediate component"
fi

# Certbot guard: only exact constructed shapes pass.
certbot_assert_allowed_args certonly --non-interactive --agree-tos \
    --email a@example.org --cert-name example.org \
    --authenticator webroot --webroot-path /var/www/letsencrypt \
    -d example.org || fail "valid certonly shape refused"
certbot_assert_allowed_args renew --dry-run --no-random-sleep-on-renew \
    || fail "valid renewal shape refused"
for bad in "--installer=nginx" "--installer nginx" "-a nginx" \
        "--authenticator=nginx" "--deploy-hook true" "--pre-hook=true" \
        "--manual" "--unknown-flag"; do
    # shellcheck disable=SC2086
    if certbot_assert_allowed_args certonly $bad 2>/dev/null; then
        fail "certbot guard accepted: $bad"
    fi
done

# Renewal configs: nginx authenticator / hooks refuse the check.
mkdir -p "$TEST_ROOT/renewal"
printf 'authenticator = nginx\n' > "$TEST_ROOT/renewal/example.org.conf"
if CERTBOT_RENEWAL_DIR="$TEST_ROOT/renewal" \
        certbot_assert_renewal_configs_safe 2>/dev/null; then
    fail "renewal config with nginx authenticator accepted"
fi
printf 'authenticator = webroot\ndeploy_hook = true\n' \
    > "$TEST_ROOT/renewal/example.org.conf"
if CERTBOT_RENEWAL_DIR="$TEST_ROOT/renewal" \
        certbot_assert_renewal_configs_safe 2>/dev/null; then
    fail "renewal config with deploy hook accepted"
fi
printf 'authenticator = webroot\ninstaller = None\n' \
    > "$TEST_ROOT/renewal/example.org.conf"
CERTBOT_RENEWAL_DIR="$TEST_ROOT/renewal" \
    certbot_assert_renewal_configs_safe \
    || fail "safe renewal config refused"

# Marker injection: hand-edited index marker must be refused on
# readback instead of being rendered into the config.
cat > "$NGINX_SITES_AVAILABLE/example.org.conf" <<EOF
# NVM type: static
# NVM index: index.html; } server { listen 9999; #
server {
    listen 80;
    server_name example.org;
    root $WEB_ROOT_BASE/example_org/htmldocs;
    index index.html;
    access_log $WEB_ROOT_BASE/example_org/logs/access.log;
    error_log $WEB_ROOT_BASE/example_org/logs/error.log;
}
EOF
declare -A values=()
if vhost_read_placeholders values \
        "$NGINX_SITES_AVAILABLE/example.org.conf" example.org 2>/dev/null; then
    fail "injected index marker accepted on readback"
fi

printf 'audit phase 1 tests passed\n'
