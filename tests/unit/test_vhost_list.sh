#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/certs/example.test"
# Exported before sourcing so the path constants pick them up.
export NGINX_SITES_AVAILABLE="$TEST_ROOT/nginx/available"
export NGINX_SITES_ENABLED="$TEST_ROOT/nginx/enabled"
export LOGROTATE_CONFIG="$TEST_ROOT/logrotate.d/nginx-vhosts"
export NVM_LOGROTATE_SETTINGS="$TEST_ROOT/etc/nginx-vhost-generator/logrotate.conf"
export WEB_ROOT_BASE="$TEST_ROOT/www"
export APP_ROOT="$ROOT_DIR"
mkdir -p "$NGINX_SITES_AVAILABLE" "$NGINX_SITES_ENABLED"
# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"
ui_init

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

# --- Fixtures: managed configs built by hand (rendering is covered by
# test_stubs.sh); --list/--show only read them back. ---

# Static VHost, enabled, HTTP only.
cat > "$NGINX_SITES_AVAILABLE/static.example.test.conf" <<EOF
# NVM type: static
server {
    listen 80;
    server_name static.example.test;
    root $TEST_ROOT/www/static_example_test/htmldocs;
    access_log $TEST_ROOT/www/static_example_test/logs/access.log;
    error_log $TEST_ROOT/www/static_example_test/logs/error.log;
}
EOF
ln -s -- "$NGINX_SITES_AVAILABLE/static.example.test.conf" "$NGINX_SITES_ENABLED/static.example.test.conf"

# Proxy VHost, disabled, TLS enabled (both certificate files present).
printf '%s\n' 'test certificate' > "$TEST_ROOT/certs/example.test/fullchain.pem"
printf '%s\n' 'test private key' > "$TEST_ROOT/certs/example.test/privkey.pem"
cat > "$NGINX_SITES_AVAILABLE/proxy.example.test.conf" <<EOF
# NVM type: proxy
server {
    listen 80;
    server_name proxy.example.test;
    root $TEST_ROOT/www/proxy_example_test;
    access_log $TEST_ROOT/www/proxy_example_test/logs/access.log;
    error_log $TEST_ROOT/www/proxy_example_test/logs/error.log;
    location / {
        proxy_pass http://127.0.0.1:9000;
    }
}

# BEGIN NVM MANAGED HTTPS SERVER
server {
    listen 443 ssl http2;
    server_name proxy.example.test;
    # BEGIN NVM MANAGED TLS
    ssl_certificate $TEST_ROOT/certs/example.test/fullchain.pem;
    ssl_certificate_key $TEST_ROOT/certs/example.test/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    # END NVM MANAGED TLS
    root $TEST_ROOT/www/proxy_example_test;
    access_log $TEST_ROOT/www/proxy_example_test/logs/access.log;
    error_log $TEST_ROOT/www/proxy_example_test/logs/error.log;
    location / {
        proxy_pass http://127.0.0.1:9000;
    }
}
# END NVM MANAGED HTTPS SERVER
EOF

# Laravel VHost, enabled, HTTP only.
cat > "$NGINX_SITES_AVAILABLE/laravel.example.test.conf" <<EOF
# NVM type: laravel
server {
    listen 80;
    server_name laravel.example.test;
    root $TEST_ROOT/www/laravel_example_test/htmldocs/public;
    access_log $TEST_ROOT/www/laravel_example_test/logs/access.log;
    error_log $TEST_ROOT/www/laravel_example_test/logs/error.log;
    location ~ \.php$ {
        fastcgi_pass unix:/run/php/php8.4-fpm.sock;
    }
}
EOF
ln -s -- "$NGINX_SITES_AVAILABLE/laravel.example.test.conf" "$NGINX_SITES_ENABLED/laravel.example.test.conf"

# Redirect VHost, disabled, TLS enabled. The HTTP block redirects to
# HTTPS first; the HTTPS block carries the real target. --show must
# report the target, not the HTTPS redirect.
cat > "$NGINX_SITES_AVAILABLE/go.example.test.conf" <<EOF
# NVM type: redirect
server {
    listen 80;
    server_name go.example.test;
    root $TEST_ROOT/www/go_example_test;
    access_log $TEST_ROOT/www/go_example_test/logs/access.log;
    error_log $TEST_ROOT/www/go_example_test/logs/error.log;
    location / { return 301 https://\$host\$request_uri; }
}

# BEGIN NVM MANAGED HTTPS SERVER
server {
    listen 443 ssl http2;
    server_name go.example.test;
    # BEGIN NVM MANAGED TLS
    ssl_certificate $TEST_ROOT/certs/example.test/fullchain.pem;
    ssl_certificate_key $TEST_ROOT/certs/example.test/privkey.pem;
    # END NVM MANAGED TLS
    root $TEST_ROOT/www/go_example_test;
    access_log $TEST_ROOT/www/go_example_test/logs/access.log;
    error_log $TEST_ROOT/www/go_example_test/logs/error.log;
    location / { return 301 https://example.org/; }
}
# END NVM MANAGED HTTPS SERVER
EOF

# Unmanaged config: no marker, not created by this tool.
cat > "$NGINX_SITES_AVAILABLE/unmanaged.example.test.conf" <<'EOF'
server {
    listen 80;
    server_name unmanaged.example.test;
    root /var/www/html;
}
EOF

# --- --list ---

list_output="$(vhost_list)" || fail "--list should succeed"
printf '%s\n' "$list_output" | grep -q '^DOMAIN' || fail "--list should print a header row"
printf '%s\n' "$list_output" | grep -q '^static\.example\.test[[:space:]]\+static[[:space:]]\+yes[[:space:]]\+no' || fail "--list row for the enabled static VHost is wrong"
printf '%s\n' "$list_output" | grep -q '^proxy\.example\.test[[:space:]]\+proxy[[:space:]]\+no[[:space:]]\+yes' || fail "--list row for the disabled TLS proxy VHost is wrong"
printf '%s\n' "$list_output" | grep -q '^laravel\.example\.test[[:space:]]\+laravel[[:space:]]\+yes[[:space:]]\+no' || fail "--list row for the enabled Laravel VHost is wrong"
printf '%s\n' "$list_output" | grep -q '^go\.example\.test[[:space:]]\+redirect[[:space:]]\+no[[:space:]]\+yes' || fail "--list row for the redirect VHost is wrong"
printf '%s\n' "$list_output" | grep -q 'unmanaged\.example\.test' && fail "--list must not list unmanaged configs as managed VHosts"
printf '%s\n' "$list_output" | grep -q '1 configuration(s).*not managed by this tool' || fail "--list should note the unmanaged configuration"
# Rows are sorted alphabetically by domain.
line_go="$(printf '%s\n' "$list_output" | grep -n '^go\.example\.test' | cut -d: -f1)"
line_static="$(printf '%s\n' "$list_output" | grep -n '^static\.example\.test' | cut -d: -f1)"
[[ "$line_go" -lt "$line_static" ]] || fail "--list rows should be sorted alphabetically"

# --- --show ---

show_static="$(vhost_show static.example.test)" || fail "--show should succeed for a managed VHost"
printf '%s\n' "$show_static" | grep -q '^Domain:[[:space:]]\+static\.example\.test$' || fail "--show should print the domain"
printf '%s\n' "$show_static" | grep -q '^Type:[[:space:]]\+static$' || fail "--show should print the type"
printf '%s\n' "$show_static" | grep -q "^Configuration:[[:space:]]\+$TEST_ROOT/nginx/available/static\.example\.test\.conf$" || fail "--show should print the config path"
printf '%s\n' "$show_static" | grep -q '^State:[[:space:]]\+enabled$' || fail "--show should print the enabled state"
printf '%s\n' "$show_static" | grep -q "^Document root:[[:space:]]\+$TEST_ROOT/www/static_example_test/htmldocs$" || fail "--show should print the document root"
printf '%s\n' "$show_static" | grep -q "^Access log:[[:space:]]\+$TEST_ROOT/www/static_example_test/logs/access\.log$" || fail "--show should print the access log"
printf '%s\n' "$show_static" | grep -q "^Error log:[[:space:]]\+$TEST_ROOT/www/static_example_test/logs/error\.log$" || fail "--show should print the error log"
printf '%s\n' "$show_static" | grep -q '^SSL:[[:space:]]\+no' || fail "--show should report no SSL for an HTTP-only VHost"

show_proxy="$(vhost_show proxy.example.test)" || fail "--show should succeed for the proxy VHost"
printf '%s\n' "$show_proxy" | grep -q '^State:[[:space:]]\+disabled$' || fail "--show should print the disabled state"
printf '%s\n' "$show_proxy" | grep -q '^Upstream:[[:space:]]\+127\.0\.0\.1:9000$' || fail "--show should print the upstream"
printf '%s\n' "$show_proxy" | grep -q '^SSL:[[:space:]]\+yes$' || fail "--show should report SSL for a TLS VHost"
printf '%s\n' "$show_proxy" | grep -q "^Certificate:[[:space:]]\+$TEST_ROOT/certs/example\.test/fullchain\.pem (present)$" || fail "--show should print the certificate path and its presence"
printf '%s\n' "$show_proxy" | grep -q "^Private key:[[:space:]]\+$TEST_ROOT/certs/example\.test/privkey\.pem (present)$" || fail "--show should print the private key path and its presence"

# A missing certificate file is reported, not hidden.
rm -- "$TEST_ROOT/certs/example.test/privkey.pem"
show_proxy_missing="$(vhost_show proxy.example.test)" || fail "--show should succeed when a certificate file is missing"
printf '%s\n' "$show_proxy_missing" | grep -q "^Private key:[[:space:]]\+$TEST_ROOT/certs/example\.test/privkey\.pem (missing)$" || fail "--show should report a missing private key file"

show_laravel="$(vhost_show laravel.example.test)" || fail "--show should succeed for the Laravel VHost"
printf '%s\n' "$show_laravel" | grep -q '^PHP-FPM socket:[[:space:]]\+/run/php/php8\.4-fpm\.sock$' || fail "--show should print the PHP-FPM socket"
printf '%s\n' "$show_laravel" | grep -q "^Document root:[[:space:]]\+$TEST_ROOT/www/laravel_example_test/htmldocs/public$" || fail "--show should print the Laravel document root"

show_redirect="$(vhost_show go.example.test)" || fail "--show should succeed for the redirect VHost"
printf '%s\n' "$show_redirect" | grep -q '^Redirect target:[[:space:]]\+https://example\.org/$' || fail "--show must report the redirect target, not the HTTPS redirect"

# --show refuses unmanaged, missing and invalid domains.
if vhost_show unmanaged.example.test >/dev/null 2>&1; then
    fail "--show must refuse a config without the type marker"
fi
if vhost_show missing.example.test >/dev/null 2>&1; then
    fail "--show must refuse a missing VHost"
fi
if vhost_show 'bad..domain' >/dev/null 2>&1; then
    fail "--show must refuse an invalid domain"
fi

# --- logrotate rule content ---

rule="$(logrotate_rule_content)" || fail "logrotate_rule_content should print the rule"
printf '%s\n' "$rule" | grep -q '^# Managed by nginx-vhost-generator' || fail "logrotate rule should carry the managed header"
printf '%s\n' "$rule" | grep -Fq "$TEST_ROOT/www/*/logs/*.log {" || fail "logrotate rule should cover the per-VHost logs"
printf '%s\n' "$rule" | grep -q '^    daily$' || fail "logrotate rule should rotate daily"
printf '%s\n' "$rule" | grep -q '^    rotate 14$' || fail "logrotate rule should keep 14 rotations"
for directive in missingok notifempty compress delaycompress sharedscripts; do
    printf '%s\n' "$rule" | grep -q "^    ${directive}$" || fail "logrotate rule should render ${directive} by default"
done
printf '%s\n' "$rule" | grep -q '^    create 0640 www-data adm$' || fail "logrotate rule should create logs as 0640 www-data adm"
printf '%s\n' "$rule" | grep -q '^    postrotate$' || fail "logrotate rule should have a postrotate block"
printf '%s\n' "$rule" | grep -q '^        invoke-rc.d nginx rotate$' || fail "logrotate rule should rotate nginx after rotation"
printf '%s\n' "$rule" | grep -q '^    endscript$' || fail "logrotate rule should close the postrotate block"

# --- logrotate_write_rule: create, no-op, update with backup, refuse foreign files ---

logrotate_write_rule || fail "logrotate_write_rule should create the rule file"
[[ -f "$LOGROTATE_CONFIG" ]] || fail "logrotate rule file should exist after writing"
[[ "$(stat -c '%a' -- "$LOGROTATE_CONFIG")" == '644' ]] || fail "logrotate rule file should be mode 0644"
[[ "$(<"$LOGROTATE_CONFIG")" == "$rule" ]] || fail "logrotate rule file content should match the generated rule"

logrotate_write_rule || fail "logrotate_write_rule should succeed when the rule is already up to date"

printf '%s\n' '# Managed by nginx-vhost-generator. Do not edit manually; run --ensure-logrotate to regenerate.' 'old content' > "$LOGROTATE_CONFIG"
logrotate_write_rule || fail "logrotate_write_rule should update a changed managed rule"
[[ "$(<"$LOGROTATE_CONFIG")" == "$rule" ]] || fail "logrotate rule file should be updated to the generated rule"
backup_count="$(find "$(dirname -- "$LOGROTATE_CONFIG")" -maxdepth 1 -name "$(basename -- "$LOGROTATE_CONFIG").bak-*" | wc -l)"
[[ "$backup_count" -eq 1 ]] || fail "updating a changed managed rule should keep one backup"

printf '%s\n' '/some/other/path/*.log {' '    daily' '}' > "$LOGROTATE_CONFIG"
if logrotate_write_rule >/dev/null 2>&1; then
    fail "logrotate_write_rule must refuse a rule file without the managed header"
fi
[[ "$(<"$LOGROTATE_CONFIG")" == '/some/other/path/*.log {
    daily
}' ]] || fail "a refused logrotate rule file must stay unchanged"

rm -- "$LOGROTATE_CONFIG"
ln -s -- /etc/passwd "$LOGROTATE_CONFIG"
if logrotate_write_rule >/dev/null 2>&1; then
    fail "logrotate_write_rule must refuse a symlinked rule path"
fi
rm -- "$LOGROTATE_CONFIG"

# --- logrotate compression setting: default on, persisted off/on ---
[[ "$(logrotate_compress_setting)" == on ]] || fail "logrotate compression must default to on"
logrotate_set_compress off || fail "logrotate_set_compress off should succeed"
[[ "$(logrotate_compress_setting)" == off ]] || fail "logrotate compression off must persist"
[[ "$(stat -c '%a' -- "$NVM_LOGROTATE_SETTINGS")" == '600' ]] || fail "logrotate settings should be mode 0600"
rule_off="$(logrotate_rule_content)" || fail "logrotate_rule_content off should print"
printf '%s\n' "$rule_off" | grep -q '^    nocompress$' || fail "off must render explicit nocompress"
if printf '%s\n' "$rule_off" | grep -qE '^    (compress|delaycompress)$'; then
    fail "off must not render compress/delaycompress"
fi
for directive in missingok notifempty sharedscripts; do
    printf '%s\n' "$rule_off" | grep -q "^    ${directive}$" || fail "off rule should still render ${directive}"
done
logrotate_write_rule || fail "logrotate_write_rule should write the off rule"
grep -q '^    nocompress$' "$LOGROTATE_CONFIG" || fail "written rule must respect persisted off"
if logrotate_set_compress bogus >/dev/null 2>&1; then
    fail "logrotate_set_compress must refuse invalid values"
fi
[[ "$(logrotate_compress_setting)" == off ]] || fail "invalid value must not change the setting"
printf '%s\n' 'logrotate_compress=maybe' > "$NVM_LOGROTATE_SETTINGS"
if logrotate_compress_setting >/dev/null 2>&1; then
    fail "invalid persisted setting must fail closed"
fi
if logrotate_rule_content >/dev/null 2>&1; then
    fail "invalid persisted setting must not render a rule"
fi
rm -- "$NVM_LOGROTATE_SETTINGS"
ln -s -- /etc/passwd "$NVM_LOGROTATE_SETTINGS"
if logrotate_compress_setting >/dev/null 2>&1; then
    fail "symlinked logrotate settings must be refused"
fi
rm -- "$NVM_LOGROTATE_SETTINGS" "$LOGROTATE_CONFIG"
logrotate_set_compress on || fail "logrotate_set_compress on should succeed"
[[ "$(logrotate_compress_setting)" == on ]] || fail "logrotate compression on must persist"

# --- logrotate binary detection (PATH-controlled) ---

cat > "$TEST_ROOT/bin/logrotate" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "$TEST_ROOT/bin/logrotate"
ORIGINAL_PATH="$PATH"
PATH="$TEST_ROOT/bin:/usr/bin:/bin"
logrotate_binary_available || fail "logrotate_binary_available should find the fake logrotate binary"
PATH="/usr/bin:/bin"
if logrotate_binary_available; then
    fail "logrotate_binary_available must not find logrotate without it on PATH"
fi
PATH="$ORIGINAL_PATH"

printf '%s\n' "VHost list/show and logrotate unit tests passed."
