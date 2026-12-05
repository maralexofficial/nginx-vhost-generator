#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/certs/example.test"

cat > "$TEST_ROOT/bin/nginx" <<'SH'
#!/usr/bin/env bash
[[ "${1:-}" == -t ]] || exit 2
[[ "${FAKE_NGINX_FAIL:-0}" != 1 ]]
SH
cat > "$TEST_ROOT/bin/systemctl" <<'SH'
#!/usr/bin/env bash
[[ "$*" == 'reload nginx' ]]
SH
chmod +x "$TEST_ROOT/bin/nginx" "$TEST_ROOT/bin/systemctl"

export PATH="$TEST_ROOT/bin:$PATH"
export WEB_ROOT_BASE="$TEST_ROOT/www"
export NGINX_SITES_AVAILABLE="$TEST_ROOT/nginx/available"
export NGINX_SITES_ENABLED="$TEST_ROOT/nginx/enabled"
export CERTBOT_LIVE_DIR="$TEST_ROOT/certs"
WEB_OWNER="$(id -un)"
export WEB_OWNER
WEB_GROUP="$(id -gn)"
export WEB_GROUP
APP_ROOT="$ROOT_DIR"
# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"
ui_init

printf '%s\n' 'test certificate' > "$TEST_ROOT/certs/example.test/fullchain.pem"
printf '%s\n' 'test private key' > "$TEST_ROOT/certs/example.test/privkey.pem"

vhost_create example.test static
vhost_enable example.test
cp "$TEST_ROOT/nginx/available/example.test.conf" "$TEST_ROOT/original.conf"

vhost_enable_ssl example.test
grep -Fq 'return 301 https://$host$request_uri;' "$TEST_ROOT/nginx/available/example.test.conf"
grep -q 'listen 443 ssl;' "$TEST_ROOT/nginx/available/example.test.conf"
grep -q 'ssl_protocols TLSv1.2 TLSv1.3;' "$TEST_ROOT/nginx/available/example.test.conf"
grep -q 'ssl_certificate_key' "$TEST_ROOT/nginx/available/example.test.conf"
grep -q 'location \^~ /\.well-known/acme-challenge/' "$TEST_ROOT/nginx/available/example.test.conf"

if vhost_enable_ssl example.test; then
    printf '%s\n' 'Duplicate HTTPS activation should be rejected.' >&2
    exit 1
fi

mkdir -p "$TEST_ROOT/certs/rollback.example.test"
vhost_create rollback.example.test static
vhost_enable rollback.example.test
printf '%s\n' 'test certificate' > "$TEST_ROOT/certs/rollback.example.test/fullchain.pem"
printf '%s\n' 'test private key' > "$TEST_ROOT/certs/rollback.example.test/privkey.pem"
cp "$TEST_ROOT/nginx/available/rollback.example.test.conf" "$TEST_ROOT/rollback.original"
export FAKE_NGINX_FAIL=1
if vhost_enable_ssl rollback.example.test; then
    printf '%s\n' 'TLS activation should fail when nginx -t fails.' >&2
    exit 1
fi
cmp -s "$TEST_ROOT/rollback.original" "$TEST_ROOT/nginx/available/rollback.example.test.conf" || {
    printf '%s\n' 'TLS rollback did not restore the original configuration.' >&2
    exit 1
}
printf '%s\n' 'TLS activation and rollback integration tests passed.'
