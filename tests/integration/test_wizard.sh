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
# on, layout domain, enable yes, SSL no.
run_wizard wiz.example.test 4 '' 9000 n append '' '' y y 0 3600 n n y '' '' '' '' '' '' y n n y n '' y n y \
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
if run_wizard cancel.example.test 1 n n y '' '' '' '' '' '' '' '' y n n y n '' y n n; then
    fail 'cancelled wizard must not succeed'
fi
[[ ! -e "$TEST_ROOT/nginx/available/cancel.example.test.conf" ]] \
    || fail 'cancelled wizard must write nothing'
[[ ! -e "$TEST_ROOT/www/cancel_example_test" ]] \
    || fail 'cancelled wizard must create no site dir'

# Wizard subdomain layout: parent derived, no parent prompt.
run_wizard wiz-sub.example.test 1 n n y '' '' '' '' '' '' '' '' y n n y n subdomain y n y \
    || fail "subdomain wizard should succeed: $(<"$TEST_ROOT/wizard.out")"
[[ -d "$TEST_ROOT/www/example_test/subdomains/wiz-sub/htmldocs" ]] \
    || fail 'wizard subdomain layout must nest under derived parent'
grep -q '^# NVM parent: example.test$' \
    "$TEST_ROOT/nginx/available/wiz-sub.example.test.conf" || fail 'wizard parent marker'

# Wizard SSL path (certbot + enable-ssl stubbed in-process).
certbot_request_certificate() { printf 'certbot %s %s %s\n' "$1" "$2" "$3" >> "$TEST_ROOT/ssl.log"; }
vhost_enable_ssl() { printf 'enable-ssl %s\n' "$1" >> "$TEST_ROOT/ssl.log"; }
: > "$TEST_ROOT/ssl.log"
run_wizard secure.example.test 1 n n y '' '' '' '' '' '' '' '' y n n y n '' y y admin@example.test http y \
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
"$CLI" --create one-sub.example.test laravel --layout subdomain --yes >/dev/null \
    || fail 'laravel one-liner with layout subdomain'
[[ -d "$TEST_ROOT/www/example_test/subdomains/one-sub/htmldocs/public" ]] \
    || fail 'one-liner layout subdomain'
if "$CLI" --create one-app.example.test laravel --parent example.test --yes >/dev/null 2>&1; then
    fail 'removed --parent option must be refused by the one-liner'
fi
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
run_wizard auth.example.test 4 '' 8787 y overwrite '/healthz /metrics' 'GET =/oauth/callback; POST =/oauth/token' n n 10m 60 y y n '' '' '' '' '' '' y n n y n '' y n y \
    || fail "sensitive wizard should succeed: $(<"$TEST_ROOT/wizard.out")"
grep -q '^# NVM access-log: off$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'wizard --no-access-log marker missing'
grep -q '^# NVM forwarded-for: overwrite$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'wizard forwarded-for marker missing'
grep -q '^# NVM local-path: /healthz$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'wizard local-path marker missing'
grep -q '^# NVM local-path: /metrics$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'wizard second local-path marker missing'
grep -q 'location = /healthz {' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'wizard must render local-only location'
grep -q 'allow 127.0.0.1;' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'local-only location must allow loopback'
grep -q 'deny all;' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'local-only location must deny everyone else'
grep -q '^# NVM allow: GET =/oauth/callback$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'wizard allow marker missing'
grep -q 'location = /oauth/callback {' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'allow exact location must render'
grep -q 'limit_except GET { deny all; }' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'allow location must limit the method'
grep -q 'location / { return 404; }' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'allow rules must make the main location return 404'
grep -q '^# NVM intercept-errors: off$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'intercept marker missing'
grep -q 'proxy_intercept_errors off;' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'intercept off must render'
grep -q 'client_max_body_size 10m;' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'max body size must render'
grep -q 'proxy_read_timeout 60s;' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'proxy timeout must render'
grep -q '^logrotate_compress=off$' "$NVM_LOGROTATE_SETTINGS" \
    || fail 'wizard must persist logrotate compression off'
grep -q '^    nocompress$' "$LOGROTATE_CONFIG" \
    || fail 'wizard must refresh the rule to nocompress'
grep -q '^# NVM error-log: off$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'error-log marker missing'
grep -q 'error_log off;' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'error_log off must render'
grep -q 'proxy_set_header X-Forwarded-Host \$host;' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'X-Forwarded-Host must be overwritten with $host'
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
"$CLI" --create nolog.example.test proxy 127.0.0.1:9003 --no-access-log --logrotate-compress on --yes >/dev/null \
    || fail 'no-access-log one-liner'
grep -q '^logrotate_compress=on$' "$NVM_LOGROTATE_SETTINGS" \
    || fail 'one-liner must persist logrotate compression on'
grep -q '^    compress$' "$LOGROTATE_CONFIG" \
    || fail 'one-liner must refresh the rule to compress'
if "$CLI" --create badcompress.example.test static --logrotate-compress bogus --yes >/dev/null 2>&1; then
    fail '--logrotate-compress must refuse invalid values'
fi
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

# One-liner --local-path: repeatable, deduplicated, validated.
"$CLI" --create local.example.test proxy 127.0.0.1:9008 --local-path /healthz --local-path /healthz --local-path /internal/status --yes >/dev/null \
    || fail 'local-path one-liner'
[[ "$(grep -c '^# NVM local-path: /healthz$' "$TEST_ROOT/nginx/available/local.example.test.conf")" -eq 1 ]] \
    || fail 'duplicate --local-path must be deduplicated'
grep -q 'location = /internal/status {' "$TEST_ROOT/nginx/available/local.example.test.conf" \
    || fail 'second local path must render'
vhost_regenerate local.example.test --yes > "$TEST_ROOT/regen-local.out" 2>&1 \
    || fail 'regenerate of local-path VHost should succeed'
grep -q 'already up to date' "$TEST_ROOT/regen-local.out" \
    || fail 'regenerate must preserve local paths'
for bad in 'healthz' '/healthz?x=1' '/health*' '/' '/a//b' '/a/../b' '/a b'; do
    if "$CLI" --create badlocal.example.test proxy 127.0.0.1:9009 --local-path "$bad" --yes >/dev/null 2>&1; then
        fail "--local-path must refuse: $bad"
    fi
done
if "$CLI" --create badlocal2.example.test static --local-path /healthz --yes >/dev/null 2>&1; then
    fail '--local-path on static must be refused'
fi

# One-liner with every toggle; regenerate is a no-op (all preserved,
# including --no-websockets).
"$CLI" --create full.example.test proxy 127.0.0.1:9013 --no-access-log --no-error-log --forwarded-for overwrite --no-websockets --no-intercept-errors --allow 'GET =/oauth/callback' --allow 'POST =/oauth/token' --allow 'GET /updates/' --local-path /healthz --max-body-size 512k --proxy-timeout 30 --enable --yes >/dev/null \
    || fail 'full-options one-liner'
grep -q '^# NVM websockets: off$' "$TEST_ROOT/nginx/available/full.example.test.conf" \
    || fail 'websockets marker missing'
if grep -q 'proxy_set_header Upgrade' "$TEST_ROOT/nginx/available/full.example.test.conf"; then
    fail '--no-websockets must drop Upgrade headers'
fi
grep -q 'location /updates/ {' "$TEST_ROOT/nginx/available/full.example.test.conf" \
    || fail 'allow prefix location must render'
vhost_regenerate full.example.test --yes > "$TEST_ROOT/regen-full.out" 2>&1 \
    || fail 'regenerate of full-options VHost should succeed'
grep -q 'already up to date' "$TEST_ROOT/regen-full.out" \
    || fail 'regenerate must preserve every toggle'
for bad in "FETCH =/x" "GET /x" "GET =x" "GET =/x?y=1" "get =/x"; do
    if "$CLI" --create badallow.example.test proxy 127.0.0.1:9014 --allow "$bad" --yes >/dev/null 2>&1; then
        fail "--allow must refuse: $bad"
    fi
done
if "$CLI" --create badbody.example.test proxy 127.0.0.1:9014 --max-body-size 10x --yes >/dev/null 2>&1; then
    fail '--max-body-size must refuse invalid size'
fi
if "$CLI" --create badtimeout.example.test proxy 127.0.0.1:9014 --proxy-timeout 0 --yes >/dev/null 2>&1; then
    fail '--proxy-timeout must refuse 0'
fi
if "$CLI" --create badallow2.example.test static --allow 'GET =/x' --yes >/dev/null 2>&1; then
    fail '--allow on static must be refused'
fi

printf '%s\n' 'Wizard and one-liner integration tests passed.'
