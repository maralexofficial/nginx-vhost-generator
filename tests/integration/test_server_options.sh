#!/usr/bin/env bash
set -Eeuo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
test_init_root
test_fake_nginx_systemctl
test_export_sandbox_env
test_source_bootstrap
CLI="$ROOT_DIR/bin/nginx-vhost-generator"

# Static with alias, index, charset, headers, deny-sensitive, autoindex.
"$CLI" --create site.example.test static --www-mode alias \
    --index 'index.php index.html' --charset utf-8 --autoindex \
    --header 'Access-Control-Allow-Origin: *' \
    --header 'X-Frame-Options: SAMEORIGIN' --deny-sensitive \
    --no-enable --yes >/dev/null || fail 'static server options create'
conf="$TEST_ROOT/nginx/available/site.example.test.conf"
grep -q 'server_name site.example.test www.site.example.test;' "$conf" || fail 'www alias'
grep -q 'index index.php index.html;' "$conf" || fail 'index'
grep -q 'charset utf-8;' "$conf" || fail 'charset'
grep -q 'autoindex on;' "$conf" || fail 'autoindex'
grep -q 'add_header Access-Control-Allow-Origin "\*" always;' "$conf" || fail 'cors header'
grep -q 'sqlite3|bak' "$conf" || fail 'deny sensitive'
grep -q '# NVM www-mode: alias' "$conf" || fail 'www marker'
grep -q '# NVM header: X-Frame-Options: SAMEORIGIN' "$conf" || fail 'header marker'

# Autoconfig style: exact location + root return + no server tokens.
"$CLI" --create auto.example.test static --root-return 404 \
    --exact-location '/mail/config-v1.1.xml application/xml' \
    --no-server-tokens --no-deny-hidden --no-enable --yes >/dev/null \
    || fail 'autoconfig style create'
conf="$TEST_ROOT/nginx/available/auto.example.test.conf"
grep -q 'return 404;' "$conf" || fail 'root return'
grep -q 'location = /mail/config-v1.1.xml' "$conf" || fail 'exact location'
grep -q 'default_type application/xml;' "$conf" || fail 'exact mime'
grep -q 'server_tokens off;' "$conf" || fail 'server tokens'
if grep -q 'location ~ /\\.' "$conf"; then fail 'deny-hidden off must remove block'; fi

# Invalid values are refused.
if "$CLI" --create bad.example.test static --www-mode sideways --yes >/dev/null 2>&1; then
    fail 'invalid www-mode must fail'
fi
if "$CLI" --create bad2.example.test static --header 'Bad: "x"' --yes >/dev/null 2>&1; then
    fail 'quoted header value must fail'
fi

# Adopt detects server options from a hand-written config.
mkdir -p "$TEST_ROOT/www/legacy_example_test/htmldocs" "$TEST_ROOT/www/legacy_example_test/logs"
printf 'hello\n' > "$TEST_ROOT/www/legacy_example_test/htmldocs/index.html"
mkdir -p "$TEST_ROOT/nginx/available" "$TEST_ROOT/nginx/enabled" "$TEST_ROOT/certs/legacy.example.test"
printf 'cert\n' > "$TEST_ROOT/certs/legacy.example.test/fullchain.pem"
printf 'key\n' > "$TEST_ROOT/certs/legacy.example.test/privkey.pem"
cat > "$TEST_ROOT/nginx/available/legacy.example.test.conf" <<EOF
server {
    listen 80;
    server_name legacy.example.test www.legacy.example.test;
    return 301 https://\$host\$request_uri;
}
server {
    listen 443 ssl;
    server_name legacy.example.test www.legacy.example.test;
    root $TEST_ROOT/www/legacy_example_test/htmldocs;
    index index.php index.html;
    charset utf-8;
    access_log $TEST_ROOT/www/legacy_example_test/logs/access.log;
    error_log $TEST_ROOT/www/legacy_example_test/logs/error.log;
    ssl_certificate $TEST_ROOT/certs/legacy.example.test/fullchain.pem;
    ssl_certificate_key $TEST_ROOT/certs/legacy.example.test/privkey.pem;
    include /etc/nginx/snippets/global-error-location.conf;
    add_header X-Frame-Options "SAMEORIGIN" always;
    location ~ /\\.(?!well-known).* {
        deny all;
    }
    location ~* \\.(env|ini|log|sql|sqlite|sqlite3|bak|conf|dist)\$ {
        deny all;
    }
    error_page 502 503 504 =/maintenance.html;
    location = /maintenance.html {
        internal;
        root /opt/legacyapp;
    }
    location / { try_files \$uri \$uri/ =404; }
}
EOF
"$CLI" --adopt legacy.example.test static --yes --force >/dev/null \
    || fail 'adopt with server options'
conf="$TEST_ROOT/nginx/available/legacy.example.test.conf"
grep -q '# NVM www-mode: alias' "$conf" || fail 'adopt www detect'
grep -q '# NVM error-page: 502 503 504 =/maintenance.html' "$conf" || fail 'adopt error-page detect'
grep -q '# NVM error-root: /opt/legacyapp' "$conf" || fail 'adopt error-root detect'
grep -q 'error_page 502 503 504 =/maintenance.html;' "$conf" || fail 'adopt error_page render'
grep -q 'internal;' "$conf" || fail 'adopt internal location'
grep -q 'add_header X-Frame-Options "SAMEORIGIN" always;' "$conf" || fail 'adopt header detect'
grep -q 'charset utf-8;' "$conf" || fail 'adopt charset detect'
grep -q 'index index.php index.html;' "$conf" || fail 'adopt index detect'

# Regenerate is a no-op for the adopted config.
out="$("$CLI" --regenerate legacy.example.test --yes 2>&1)" || fail 'regenerate'
[[ "$out" == *'already up to date'* ]] || fail "regenerate noop: $out"

# Error pages: create with maintenance page, root and snippet off.
"$CLI" --create maint.example.test proxy 127.0.0.1:3001 \
    --error-page '502 503 504 =/maintenance.html' \
    --error-page '404 =/not-found.html' --error-root /opt/myapp \
    --error-snippet off --no-enable --yes >/dev/null || fail 'error page create'
conf="$TEST_ROOT/nginx/available/maint.example.test.conf"
grep -q 'error_page 502 503 504 =/maintenance.html;' "$conf" || fail 'error_page line'
grep -q 'error_page 404 =/not-found.html;' "$conf" || fail 'second error_page'
grep -q 'location = /maintenance.html' "$conf" || fail 'internal location'
grep -q 'root /opt/myapp;' "$conf" || fail 'error root'
grep -q '# NVM error-snippet: off' "$conf" || fail 'snippet marker'
out="$("$CLI" --regenerate maint.example.test --yes 2>&1)" || fail 'error page regenerate'
[[ "$out" == *'already up to date'* ]] || fail "error page regenerate noop: $out"
if "$CLI" --create bad3.example.test static --error-page 'abc =/x.html' --yes >/dev/null 2>&1; then
    fail 'invalid error-page must fail'
fi
if "$CLI" --create bad4.example.test static --error-root relative/path --yes >/dev/null 2>&1; then
    fail 'relative error-root must fail'
fi

printf 'Server options integration tests passed.\n'
