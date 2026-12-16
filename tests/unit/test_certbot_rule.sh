#!/usr/bin/env bash
set -Eeuo pipefail

# Guards the certificate rule: Certbot only fetches certificates
# (`certbot certonly`). It must never edit Nginx configuration — only this
# tool renders and edits VHost configurations. The only other Certbot
# invocations in the shipped code are read-only queries (`--version`,
# `plugins`) and exactly `renew --dry-run --no-random-sleep-on-renew`
# for the renewal diagnosis
# (`--check-renewal`, see tests/unit/test_certbot_renewal.sh); `certbot
# renew` does not edit Nginx configuration either (it reuses the stored
# webroot/DNS-01 authenticator), but no other renew code may exist —
# this test asserts the exact argument list.

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/www" "$TEST_ROOT/nginx/available" "$TEST_ROOT/nginx/enabled" "$TEST_ROOT/config" "$TEST_ROOT/certs"

export PATH="$TEST_ROOT/bin:$PATH"
export WEB_ROOT_BASE="$TEST_ROOT/www"
export NGINX_SITES_AVAILABLE="$TEST_ROOT/nginx/available"
export NGINX_SITES_ENABLED="$TEST_ROOT/nginx/enabled"
export CERTBOT_CONFIG_DIR="$TEST_ROOT/config"
export CERTBOT_ENV_FILE="$TEST_ROOT/config/.env"
export CERTBOT_CREDENTIALS_FILE="$TEST_ROOT/config/cloudflare.ini"
export CERTBOT_LIVE_DIR="$TEST_ROOT/certs"
export CERTBOT_ARGV_LOG="$TEST_ROOT/certbot-argv.log"
export APP_ROOT="$ROOT_DIR"
# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# --- Static guard: no config-editing Certbot invocation anywhere in the
# shipped code (bin/ and src/). Full-line comments are ignored so the
# rule itself can be explained in comments without tripping the guard.
found_forbidden=''
while IFS= read -r -d '' file; do
    if grep -v '^[[:space:]]*#' -- "$file" | grep -qE -- 'certbot[[:space:]]+--nginx|certbot[[:space:]]+(run|enhance)([[:space:]]|$)|--installer[[:space:]]+nginx|--authenticator[[:space:]]+nginx'; then
        printf 'forbidden Certbot invocation in %s\n' "$file" >&2
        found_forbidden=1
    fi
done < <(find "$ROOT_DIR/bin" "$ROOT_DIR/src" -type f \( -name '*.sh' -o -name 'nginx-vhost-generator' \) -print0)
[[ -z "$found_forbidden" ]] || fail "forbidden config-editing Certbot invocation found in shipped code"
grep -Fq 'certbot_args=(certonly' "$ROOT_DIR/src/modules/certbot-issue.sh" || fail "certbot_request_certificate must build a certonly command"

# --- Mocks: certbot logs its argv; dpkg claims the DNS plugin installed.
cat > "$TEST_ROOT/bin/certbot" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${CERTBOT_ARGV_LOG:-/dev/null}"
if [[ "${1:-}" == plugins ]]; then printf '%s\n' 'dns-cloudflare'; fi
if [[ "${1:-}" == --version ]]; then printf '%s\n' 'certbot 5.0.0'; fi
exit 0
SH
cat > "$TEST_ROOT/bin/dpkg-query" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'install ok installed'
SH
chmod +x "$TEST_ROOT/bin/certbot" "$TEST_ROOT/bin/dpkg-query"

stat() {
    case "$*" in
        *%u*) printf '0\n' ;;
        *%a*) printf '600\n' ;;
        *) command stat "$@" ;;
    esac
}
install() {
    local last="${*: -1}"
    mkdir -p -- "$last"
}
chown() { return 0; }
require_root() { return 0; }
require_command() { return 0; }

printf '%s\n' 'CLOUDFLARE_API_TOKEN=test-token-value' > "$CERTBOT_ENV_FILE"
chmod 0600 "$CERTBOT_ENV_FILE"

# --- DNS-01: the real invocation must be certonly, never --nginx.
certbot_request_certificate example.com cloudflare admin@example.com false || fail "cloudflare certificate request should succeed with mocked certbot"
grep -q '^certonly --non-interactive --agree-tos --email admin@example.com --cert-name example.com --authenticator dns-cloudflare' "$CERTBOT_ARGV_LOG" || fail "certbot must be invoked with certonly and the dns-cloudflare authenticator"
if grep -q -- '--nginx' "$CERTBOT_ARGV_LOG"; then fail "certbot must never be invoked with --nginx"; fi

# --- HTTP-01 fixture: a managed, enabled VHost with a document root.
mkdir -p "$TEST_ROOT/www/example_test/htmldocs" "$TEST_ROOT/www/letsencrypt"
printf '%s\n' \
    '# NVM type: static' \
    'server {' \
    "    server_name example.com;" \
    "    root $TEST_ROOT/www/example_test/htmldocs;" \
    '}' > "$TEST_ROOT/nginx/available/example.com.conf"
ln -s "$TEST_ROOT/nginx/available/example.com.conf" "$TEST_ROOT/nginx/enabled/example.com.conf"

# HTTP-01 uses the shared webroot by default (node1 standard).
: > "$CERTBOT_ARGV_LOG"
certbot_request_certificate example.com http admin@example.com false || fail "HTTP-01 request should succeed with mocked certbot"
grep -q '^certonly ' "$CERTBOT_ARGV_LOG" || fail "HTTP-01 must invoke certbot certonly"
grep -Fq -- "--webroot-path $TEST_ROOT/www/letsencrypt" "$CERTBOT_ARGV_LOG" || fail "HTTP-01 must use the shared webroot by default"
if grep -q -- '--nginx' "$CERTBOT_ARGV_LOG"; then fail "certbot must never be invoked with --nginx"; fi

# CERTBOT_WEBROOT overrides the webroot. The override is read per
# invocation.
export CERTBOT_WEBROOT="$TEST_ROOT/www/custom-webroot"
mkdir -p "$TEST_ROOT/www/custom-webroot"
: > "$CERTBOT_ARGV_LOG"
certbot_request_certificate example.com http admin@example.com false || fail "HTTP-01 with CERTBOT_WEBROOT should succeed"
grep -Fq -- "--webroot-path $TEST_ROOT/www/custom-webroot" "$CERTBOT_ARGV_LOG" || fail "CERTBOT_WEBROOT must override the HTTP-01 webroot"
if grep -q -- '--nginx' "$CERTBOT_ARGV_LOG"; then fail "certbot must never be invoked with --nginx"; fi
unset CERTBOT_WEBROOT

# --- Guard: only certonly and the exact renewal diagnosis are allowed.
certbot_assert_allowed_args certonly --non-interactive --agree-tos || fail "certonly must be allowed by the guard"
certbot_assert_allowed_args renew --dry-run --no-random-sleep-on-renew || fail "exactly 'renew --dry-run --no-random-sleep-on-renew' must be allowed by the guard"
if certbot_assert_allowed_args renew --dry-run; then fail "'renew --dry-run' without --no-random-sleep-on-renew must be refused by the guard"; fi
if certbot_assert_allowed_args renew; then fail "bare 'renew' must be refused by the guard"; fi
if certbot_assert_allowed_args renew --dry-run --no-random-sleep-on-renew --force-renewal; then fail "renewal diagnosis with extra arguments must be refused by the guard"; fi
if certbot_assert_allowed_args --nginx; then fail "'--nginx' must be refused by the guard"; fi
if certbot_assert_allowed_args certonly --nginx; then fail "'certonly --nginx' must be refused by the guard"; fi
if certbot_assert_allowed_args run --dry-run; then fail "'run' must be refused by the guard"; fi

printf '%s\n' "All Certbot rule tests passed."
