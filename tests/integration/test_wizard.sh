#!/usr/bin/env bash
set -Eeuo pipefail
# shellcheck source=helper.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
test_init_root
test_fake_nginx_systemctl
test_export_sandbox_env
test_source_bootstrap

# Wizard prompts come from the tty file, never stdin.
export NVM_WIZARD_TTY="$TEST_ROOT/wizard-tty"
run_wizard() {
    printf '%s\n' "$@" > "$NVM_WIZARD_TTY"
    app_wizard_create > "$TEST_ROOT/wizard.out" 2>&1
}

# Proxy wizard: websockets declined, forwarded-for append, access log
# on, parent empty, enable yes, SSL no.
run_wizard wiz.example.test 4 '' 9000 n append n '' y n y \
    || fail "proxy wizard should succeed: $(<"$TEST_ROOT/wizard.out")"
grep -q 'proxy_pass http://127.0.0.1:9000;' \
    "$TEST_ROOT/nginx/available/wiz.example.test.conf" || fail 'wizard upstream'
if grep -q 'proxy_set_header Upgrade' \
    "$TEST_ROOT/nginx/available/wiz.example.test.conf"; then
    fail 'declined websockets must drop Upgrade headers'
fi
[[ -L "$TEST_ROOT/nginx/enabled/wiz.example.test.conf" ]] \
    || fail 'wizard enable=yes must enable'

# Cancel at the summary: nothing is written.
if run_wizard cancel.example.test 1 n '' y n n; then
    fail 'cancelled wizard must not succeed'
fi
[[ ! -e "$TEST_ROOT/nginx/available/cancel.example.test.conf" ]] \
    || fail 'cancelled wizard must write nothing'
[[ ! -e "$TEST_ROOT/www/cancel_example_test" ]] \
    || fail 'cancelled wizard must create no site dir'

# Wizard SSL path (certbot + enable-ssl stubbed in-process).
certbot_request_certificate() { printf 'certbot %s %s %s\n' "$1" "$2" "$3" >> "$TEST_ROOT/ssl.log"; }
vhost_enable_ssl() { printf 'enable-ssl %s\n' "$1" >> "$TEST_ROOT/ssl.log"; }
: > "$TEST_ROOT/ssl.log"
run_wizard secure.example.test 1 n '' y y admin@example.test http y \
    || fail "ssl wizard should succeed: $(<"$TEST_ROOT/wizard.out")"
grep -q 'certbot secure.example.test http admin@example.test' "$TEST_ROOT/ssl.log" \
    || fail 'wizard must request the certificate'
grep -q 'enable-ssl secure.example.test' "$TEST_ROOT/ssl.log" \
    || fail 'wizard must enable SSL'

# Full-parameter one-liners per type, fully non-interactive (--yes).
CLI="$ROOT_DIR/bin/nginx-vhost-generator"
"$CLI" --create one-static.example.test static --no-enable --no-ssl --yes >/dev/null \
    || fail 'static one-liner'
"$CLI" --create one-php.example.test php /run/php/php8.4-fpm.sock --enable --yes >/dev/null \
    || fail 'php one-liner'
"$CLI" --create one-app.example.test laravel --parent example.test --yes >/dev/null \
    || fail 'laravel one-liner with parent'
[[ -d "$TEST_ROOT/www/example_test/subdomains/one-app/htmldocs/public" ]] \
    || fail 'one-liner parent layout'
"$CLI" --create one-proxy.example.test proxy 127.0.0.1:9001 --websockets --yes >/dev/null \
    || fail 'proxy one-liner'
grep -q 'proxy_set_header Upgrade' \
    "$TEST_ROOT/nginx/available/one-proxy.example.test.conf" \
    || fail 'websockets=yes keeps Upgrade headers'
"$CLI" --create one-node.example.test node 127.0.0.1:9002 --no-websockets --yes >/dev/null \
    || fail 'node one-liner'
if grep -q 'proxy_set_header Upgrade' \
    "$TEST_ROOT/nginx/available/one-node.example.test.conf"; then
    fail '--no-websockets must drop Upgrade headers'
fi
"$CLI" --create one-go.example.test redirect https://example.org/ --yes >/dev/null \
    || fail 'redirect one-liner'
grep -q 'return 301 https://example.org/' \
    "$TEST_ROOT/nginx/available/one-go.example.test.conf" || fail 'redirect target'
if "$CLI" --create bad-ssl.example.test static --ssl --yes >/dev/null 2>&1; then
    fail '--ssl without --email must be refused'
fi

# Wizard proxy with both independent toggles: access log off and
# X-Forwarded-For overwrite, each marker-persisted.
run_wizard auth.example.test 4 '' 8787 y overwrite y '' y n y \
    || fail "sensitive wizard should succeed: $(<"$TEST_ROOT/wizard.out")"
grep -q '^# NVM access-log: off$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'wizard --no-access-log marker missing'
grep -q '^# NVM forwarded-for: overwrite$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'wizard forwarded-for marker missing'
grep -q 'access_log off;' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'wizard must render access_log off'
grep -q 'proxy_set_header X-Forwarded-For \$remote_addr;' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'wizard must overwrite X-Forwarded-For'
if grep -q 'proxy_add_x_forwarded_for' "$TEST_ROOT/nginx/available/auth.example.test.conf"; then
    fail 'overwrite must not append X-Forwarded-For'
fi
# Regenerate preserves both toggles (no-op).
vhost_regenerate auth.example.test --yes > "$TEST_ROOT/regen.out" 2>&1 \
    || fail "regenerate of toggled VHost should succeed: $(<"$TEST_ROOT/regen.out")"
grep -q 'already up to date' "$TEST_ROOT/regen.out" \
    || fail 'regenerate must preserve access-log/forwarded-for markers'

# One-liner parity: each flag independently, and toggling back.
"$CLI" --create nolog.example.test proxy 127.0.0.1:9003 --no-access-log --yes >/dev/null \
    || fail 'no-access-log one-liner'
grep -q 'access_log off;' "$TEST_ROOT/nginx/available/nolog.example.test.conf" \
    || fail '--no-access-log must render access_log off'
grep -q 'proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;' \
    "$TEST_ROOT/nginx/available/nolog.example.test.conf" \
    || fail 'access-log toggle must not change forwarded-for default append'
"$CLI" --create xff.example.test node 127.0.0.1:9004 --forwarded-for overwrite --access-log --yes >/dev/null \
    || fail 'forwarded-for one-liner'
grep -q 'proxy_set_header X-Forwarded-For \$remote_addr;' "$TEST_ROOT/nginx/available/xff.example.test.conf" \
    || fail '--forwarded-for overwrite must set X-Forwarded-For to client address'
grep -q "access_log $TEST_ROOT/www/xff_example_test/logs/access.log;" \
    "$TEST_ROOT/nginx/available/xff.example.test.conf" \
    || fail 'forwarded-for toggle must not disable the access log'
if "$CLI" --create badxff.example.test static --forwarded-for overwrite --yes >/dev/null 2>&1; then
    fail '--forwarded-for overwrite on static must be refused'
fi
if "$CLI" --create badmode.example.test proxy 127.0.0.1:9005 --forwarded-for bogus --yes >/dev/null 2>&1; then
    fail '--forwarded-for with invalid mode must be refused'
fi

printf '%s\n' 'Wizard and one-liner integration tests passed.'
