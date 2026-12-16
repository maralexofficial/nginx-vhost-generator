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

# Proxy wizard: websockets declined, parent empty, enable yes, SSL no.
run_wizard wiz.example.test 4 '' 9000 n '' y n y \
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
if run_wizard cancel.example.test 1 '' y n n; then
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
run_wizard secure.example.test 1 '' y y admin@example.test http y \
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

printf '%s\n' 'Wizard and one-liner integration tests passed.'
