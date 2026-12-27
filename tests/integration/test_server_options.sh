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
    error_page 502 503 504 = /maintenance.html;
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
grep -q '# NVM error-page: 502 503 504 =/maintenance.html' "$conf" || fail 'adopt spaced = detect canonical marker'
grep -q '# NVM error-root: /opt/legacyapp' "$conf" || fail 'adopt error-root detect'
grep -q 'error_page 502 503 504 = /maintenance.html;' "$conf" || fail 'adopt spaced = render'
grep -q 'internal;' "$conf" || fail 'adopt internal location'
grep -q 'add_header X-Frame-Options "SAMEORIGIN" always;' "$conf" || fail 'adopt header detect'
grep -q 'charset utf-8;' "$conf" || fail 'adopt charset detect'
grep -q 'index index.php index.html;' "$conf" || fail 'adopt index detect'

# Regenerate is a no-op for the adopted config.
out="$("$CLI" --regenerate legacy.example.test --yes 2>&1)" || fail 'regenerate'
[[ "$out" == *'already up to date'* ]] || fail "regenerate noop: $out"

# Error pages: create with maintenance page, root and snippet off.
"$CLI" --create legacyproxy.example.test proxy 127.0.0.1:3001 \
    --error-page '502 503 504 =/maintenance.html' \
    --error-page '404 =/not-found.html' --error-root /opt/myapp \
    --error-snippet off --no-enable --yes >/dev/null || fail 'error page create'
conf="$TEST_ROOT/nginx/available/legacyproxy.example.test.conf"
grep -q 'error_page 502 503 504 = /maintenance.html;' "$conf" || fail 'error_page line renders = as own token'
grep -q 'error_page 404 = /not-found.html;' "$conf" || fail 'second error_page'
grep -q '# NVM error-page: 502 503 504 =/maintenance.html' "$conf" || fail 'error-page marker keeps = form'
if grep -q 'error_page 502 503 504 =/maintenance.html;' "$conf"; then fail 'one-token =/path must not render'; fi
grep -q 'location = /maintenance.html' "$conf" || fail 'internal location'
grep -q 'root /opt/myapp;' "$conf" || fail 'error root'
grep -q '# NVM error-snippet: off' "$conf" || fail 'snippet marker'
out="$("$CLI" --regenerate legacyproxy.example.test --yes 2>&1)" || fail 'error page regenerate'
[[ "$out" == *'already up to date'* ]] || fail "error page regenerate noop: $out"
# Plain form keeps the original status; spaced '= /path' input is
# accepted and stored in the canonical '=/path' marker form.
"$CLI" --create plainerr.example.test proxy 127.0.0.1:3001 \
    --error-page '502 503 504 /maintenance.html' \
    --error-page '404 = /not-found.html' --error-root /opt/myapp \
    --no-enable --yes >/dev/null || fail 'plain/spaced error page create'
conf="$TEST_ROOT/nginx/available/plainerr.example.test.conf"
grep -q 'error_page 502 503 504 /maintenance.html;' "$conf" || fail 'plain error_page render'
grep -q 'error_page 404 = /not-found.html;' "$conf" || fail 'spaced = error_page render'
grep -q '# NVM error-page: 502 503 504 /maintenance.html' "$conf" || fail 'plain marker'
grep -q '# NVM error-page: 404 =/not-found.html' "$conf" || fail 'spaced = marker canonical'
out="$("$CLI" --regenerate plainerr.example.test --yes 2>&1)" || fail 'plain error page regenerate'
[[ "$out" == *'already up to date'* ]] || fail "plain error page regenerate noop: $out"
if "$CLI" --create bad3.example.test static --error-page 'abc =/x.html' --yes >/dev/null 2>&1; then
    fail 'invalid error-page must fail'
fi
if "$CLI" --create bad4.example.test static --error-root relative/path --yes >/dev/null 2>&1; then
    fail 'relative error-root must fail'
fi

# Proxy cache off: create renders directive + marker, regenerate noop.
"$CLI" --create cache.example.test proxy 127.0.0.1:3001 --proxy-cache off --no-enable --yes >/dev/null || fail 'proxy-cache create'
conf="$TEST_ROOT/nginx/available/cache.example.test.conf"
grep -q 'proxy_cache off;' "$conf" || fail 'proxy_cache off render'
grep -q '# NVM proxy-cache: off' "$conf" || fail 'proxy-cache marker'
out="$("$CLI" --regenerate cache.example.test --yes 2>&1)" || fail 'proxy-cache regenerate'
[[ "$out" == *'already up to date'* ]] || fail "proxy-cache regenerate noop: $out"
if "$CLI" --create bad5.example.test proxy 127.0.0.1:3001 --proxy-cache maybe --yes >/dev/null 2>&1; then
    fail 'invalid proxy-cache must fail'
fi

# Adopt proxy with proxy_cache off + plain error_page form, no --force.
mkdir -p "$TEST_ROOT/certs/oldproxy.example.test"
printf 'cert\n' > "$TEST_ROOT/certs/oldproxy.example.test/fullchain.pem"
printf 'key\n' > "$TEST_ROOT/certs/oldproxy.example.test/privkey.pem"
cat > "$TEST_ROOT/nginx/available/oldproxy.example.test.conf" <<EOF
server {
    listen 80;
    server_name oldproxy.example.test;
    return 301 https://\$host\$request_uri;
}
server {
    listen 443 ssl;
    http2 on;
    server_name oldproxy.example.test;
    access_log $TEST_ROOT/www/oldproxy_example_test/logs/access.log;
    error_log $TEST_ROOT/www/oldproxy_example_test/logs/error.log;
    ssl_certificate $TEST_ROOT/certs/oldproxy.example.test/fullchain.pem;
    ssl_certificate_key $TEST_ROOT/certs/oldproxy.example.test/privkey.pem;
    include /etc/nginx/snippets/global-error-location.conf;
    error_page 502 503 504 /maintenance.html;
    location = /maintenance.html {
        internal;
        root /opt/maintapp;
    }
    location / {
        proxy_pass http://127.0.0.1:3001;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_cache_bypass \$http_upgrade;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_connect_timeout 3600s;
        proxy_buffering off;
        proxy_cache off;
        client_max_body_size 0;
        proxy_intercept_errors on;
    }
    location ^~ /.well-known/acme-challenge/ {
        root /var/www/letsencrypt;
        default_type text/plain;
        try_files \$uri =404;
    }
}
EOF
"$CLI" --adopt oldproxy.example.test proxy 127.0.0.1:3001 --yes >/dev/null || fail 'adopt proxy_cache off + plain error_page without force'
conf="$TEST_ROOT/nginx/available/oldproxy.example.test.conf"
grep -q '# NVM proxy-cache: off' "$conf" || fail 'adopt proxy-cache marker'
grep -q 'proxy_cache off;' "$conf" || fail 'adopt proxy_cache render'
grep -q '# NVM error-page: 502 503 504 /maintenance.html' "$conf" || fail 'adopt plain error-page marker stays plain'
grep -q 'error_page 502 503 504 /maintenance.html;' "$conf" || fail 'adopt plain error_page render stays plain'


# Regenerate with flags changes options in place; unspecified stay.
"$CLI" --create regenopt.example.test proxy 127.0.0.1:3001 \
    --www-mode alias --header 'X-One: 1' --header 'X-Two: 2' \
    --no-websockets --max-body-size 10m --no-enable --yes >/dev/null \
    || fail 'regen options create'
conf="$TEST_ROOT/nginx/available/regenopt.example.test.conf"
"$CLI" --regenerate regenopt.example.test --no-access-log \
    --proxy-cache off --header 'X-Three: 3' --yes >/dev/null \
    || fail 'regenerate with flags'
grep -q 'access_log off;' "$conf" || fail 'regen access-log off'
grep -q 'proxy_cache off;' "$conf" || fail 'regen proxy-cache off'
grep -q 'X-Three' "$conf" || fail 'regen header list replaced (new)'
if grep -q 'X-One' "$conf"; then fail 'regen header list must replace, not append'; fi
grep -q '# NVM www-mode: alias' "$conf" || fail 'regen keeps unspecified www-mode'
grep -q 'client_max_body_size 10m;' "$conf" || fail 'regen keeps unspecified max-body'
out="$("$CLI" --regenerate regenopt.example.test --yes 2>&1)" || fail 'regen noop after flags'
[[ "$out" == *'already up to date'* ]] || fail "regen noop after flags: $out"
# Back to defaults, clear list.
"$CLI" --regenerate regenopt.example.test --www-mode none \
    --max-body-size 0 --websockets --no-headers --access-log \
    --proxy-cache on --yes >/dev/null || fail 'regen back to defaults'
if grep -q '# NVM www-mode' "$conf"; then fail 'www-mode none clears marker'; fi
if grep -q 'X-Three' "$conf"; then fail '--no-headers clears list'; fi
grep -q 'proxy_set_header Upgrade' "$conf" || fail 'websockets back on'
grep -q 'client_max_body_size 0;' "$conf" || fail 'max-body back to 0'
# --all with flags refused, nothing changed.
before="$(md5sum "$conf")"
if "$CLI" --regenerate --all --no-access-log --yes >/dev/null 2>&1; then
    fail '--all with option flags must fail'
fi
[[ "$(md5sum "$conf")" == "$before" ]] || fail '--all refusal must not change configs'
# Proxy flag on static refused; unknown flag refused.
if "$CLI" --regenerate site.example.test --proxy-cache off --yes >/dev/null 2>&1; then
    fail 'proxy flag on static must fail'
fi
if "$CLI" --regenerate regenopt.example.test --bogus --yes >/dev/null 2>&1; then
    fail 'unknown regenerate flag must fail'
fi
# --no-index restores stub index on the static site.
conf="$TEST_ROOT/nginx/available/site.example.test.conf"
grep -q 'index index.php index.html;' "$conf" || fail 'precondition custom index'
"$CLI" --regenerate site.example.test --no-index --yes >/dev/null \
    || fail 'regenerate --no-index'
if grep -q 'index index.php index.html;' "$conf"; then fail '--no-index must drop custom index'; fi
if grep -q '# NVM index' "$conf"; then fail '--no-index must clear index marker'; fi

printf 'Server options integration tests passed.\n'
