#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export APP_ROOT="$ROOT_DIR"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
export NGINX_SITES_AVAILABLE="$TEST_ROOT"
# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

# --- Fixture: hand-written static config, no marker -------------------
cat > "$TEST_ROOT/static.example.test.conf" <<'EOF'
server {
    listen 80;
    listen [::]:80;
    server_name static.example.test;
    root /var/www/static.example.test/htmldocs;
    index index.html;
    access_log /var/www/static.example.test/logs/access.log;
    error_log /var/www/static.example.test/logs/error.log;
    location / { try_files $uri $uri/ =404; }
}
EOF

# --- Fixture: Certbot-touched proxy config (wg.maralexno.de style) ---
cat > "$TEST_ROOT/certbot.example.test.conf" <<'EOF'
server {
    if ($host = certbot.example.test) {
        return 301 https://$host$request_uri;
    } # managed by Certbot
    listen 80;
    listen [::]:80;
    server_name certbot.example.test;
    root /var/www/certbot.example.test;
    access_log /var/www/certbot.example.test/logs/access.log;
    error_log /var/www/certbot.example.test/logs/error.log;
    location / {
        proxy_pass http://127.0.0.1:9000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host $host;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_connect_timeout 3600s;
        proxy_buffering off;
        client_max_body_size 0;
        proxy_intercept_errors on;
    }
    listen 443 ssl;
    listen [::]:443 ssl;
    # ssl_certificate /etc/letsencrypt/live/certbot.example.test/fullchain.pem;
    # ssl_certificate_key /etc/letsencrypt/live/certbot.example.test/privkey.pem;
    ssl_certificate /etc/letsencrypt/live/certbot.example.test/fullchain.pem; # managed by Certbot
    ssl_certificate_key /etc/letsencrypt/live/certbot.example.test/privkey.pem; # managed by Certbot
}
EOF

# --- Fixture: Laravel config -----------------------------------------
cat > "$TEST_ROOT/laravel.example.test.conf" <<'EOF'
server {
    listen 80;
    server_name laravel.example.test;
    root /var/www/laravel.example.test/htmldocs/public;
    index index.php;
    access_log /var/www/laravel.example.test/logs/access.log;
    error_log /var/www/laravel.example.test/logs/error.log;
    location / { try_files $uri $uri/ /index.php?$query_string; }
    location ~ \.php$ {
        try_files $uri =404;
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/php8.4-fpm.sock;
    }
}
EOF

# --- Fixture: redirect config ----------------------------------------
cat > "$TEST_ROOT/go.example.test.conf" <<'EOF'
server {
    listen 80;
    server_name go.example.test;
    root /var/www/go.example.test;
    access_log /var/www/go.example.test/logs/access.log;
    error_log /var/www/go.example.test/logs/error.log;
    location / { return 301 https://example.org/; }
}
EOF

# --- Fixture: TLS static config (HTTPS redirect in the HTTP block) ---
cat > "$TEST_ROOT/tls.example.test.conf" <<'EOF'
server {
    listen 80;
    server_name tls.example.test;
    root /var/www/tls.example.test/htmldocs;
    access_log /var/www/tls.example.test/logs/access.log;
    error_log /var/www/tls.example.test/logs/error.log;
    location / { return 301 https://$host$request_uri; }
}
server {
    listen 443 ssl http2;
    server_name tls.example.test;
    ssl_certificate /etc/letsencrypt/live/tls.example.test/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/tls.example.test/privkey.pem;
    root /var/www/tls.example.test/htmldocs;
    access_log /var/www/tls.example.test/logs/access.log;
    error_log /var/www/tls.example.test/logs/error.log;
    location / { try_files $uri $uri/ =404; }
}
EOF

# --- Type detection ---------------------------------------------------
clean="$(vhost_clean_config_copy "$TEST_ROOT/static.example.test.conf")"
[[ "$(vhost_detect_type "$clean")" == static ]] || fail "static config should detect as static"
rm -f -- "$clean"
clean="$(vhost_clean_config_copy "$TEST_ROOT/certbot.example.test.conf")"
[[ "$(vhost_detect_type "$clean")" == proxy ]] || fail "proxy config should detect as proxy"
rm -f -- "$clean"
clean="$(vhost_clean_config_copy "$TEST_ROOT/laravel.example.test.conf")"
[[ "$(vhost_detect_type "$clean")" == laravel ]] || fail "Laravel config should detect as laravel"
rm -f -- "$clean"
clean="$(vhost_clean_config_copy "$TEST_ROOT/go.example.test.conf")"
[[ "$(vhost_detect_type "$clean")" == redirect ]] || fail "redirect config should detect as redirect"
rm -f -- "$clean"
clean="$(vhost_clean_config_copy "$TEST_ROOT/tls.example.test.conf")"
[[ "$(vhost_detect_type "$clean")" == static ]] || fail "TLS static config must not detect as redirect (HTTPS redirect is not a redirect target)"
rm -f -- "$clean"

# --- Placeholder reading ---------------------------------------------
declare -A values
vhost_read_placeholders values "$TEST_ROOT/certbot.example.test.conf" certbot.example.test || fail "reading the Certbot-touched config should succeed"
[[ "${values[TYPE]}" == proxy ]] || fail "type should be proxy, got ${values[TYPE]}"
[[ "${values[HAS_TLS]}" == true ]] || fail "Certbot config should detect TLS"
[[ "${values[UPSTREAM]}" == 127.0.0.1:9000 ]] || fail "upstream should be 127.0.0.1:9000, got ${values[UPSTREAM]}"
# Trailing '# managed by Certbot' comments must not leak into values.
[[ "${values[SSL_CERTIFICATE]}" == /etc/letsencrypt/live/certbot.example.test/fullchain.pem ]] || fail "certificate path must not contain the Certbot comment, got ${values[SSL_CERTIFICATE]}"
[[ "${values[SSL_CERTIFICATE_KEY]}" == /etc/letsencrypt/live/certbot.example.test/privkey.pem ]] || fail "key path must not contain the Certbot comment, got ${values[SSL_CERTIFICATE_KEY]}"
[[ "${values[DOCROOT]}" == /var/www/certbot.example.test ]] || fail "docroot should be the site directory for proxy configs, got ${values[DOCROOT]}"

declare -A tls_values
vhost_read_placeholders tls_values "$TEST_ROOT/tls.example.test.conf" tls.example.test || fail "reading the TLS config should succeed"
[[ "${tls_values[HAS_TLS]}" == true ]] || fail "TLS config should detect TLS"
[[ "${tls_values[TYPE]}" == static ]] || fail "TLS config type should be static"

declare -A laravel_values
vhost_read_placeholders laravel_values "$TEST_ROOT/laravel.example.test.conf" laravel.example.test || fail "reading the Laravel config should succeed"
[[ "${laravel_values[TYPE]}" == laravel ]] || fail "type should be laravel, got ${laravel_values[TYPE]}"
[[ "${laravel_values[PHP_FPM_SOCKET]}" == /run/php/php8.4-fpm.sock ]] || fail "socket should be read back, got ${laravel_values[PHP_FPM_SOCKET]}"

declare -A redirect_values
vhost_read_placeholders redirect_values "$TEST_ROOT/go.example.test.conf" go.example.test || fail "reading the redirect config should succeed"
[[ "${redirect_values[REDIRECT_TARGET]}" == https://example.org/ ]] || fail "redirect target should be read back, got ${redirect_values[REDIRECT_TARGET]}"

# --- Normalization / unrepresentable directives -----------------------
# A config that only differs by Certbot lines and the http2 upgrade
# has nothing unrepresentable once rendered from the stubs.
rendered="$TEST_ROOT/rendered.conf"
vhost_render_full_config certbot.example.test proxy true "$rendered" \
    "DOMAIN=certbot.example.test" \
    "WEB_ROOT=/var/www/certbot_example_test" \
    "ACCESS_LOG=/var/www/certbot_example_test/logs/access.log" \
    "ERROR_LOG=/var/www/certbot_example_test/logs/error.log" \
    "ACME_WEBROOT=/var/www/certbot_example_test" \
    "PHP_FPM_SOCKET=" \
    "UPSTREAM=127.0.0.1:9000" \
    "REDIRECT_TARGET=" \
    "SSL_CERTIFICATE=/etc/letsencrypt/live/certbot.example.test/fullchain.pem" \
    "SSL_CERTIFICATE_KEY=/etc/letsencrypt/live/certbot.example.test/privkey.pem" || fail "rendering the Certbot config should succeed"
compare_config="$(vhost_rewrite_paths "$TEST_ROOT/certbot.example.test.conf" \
    "/var/www/certbot.example.test" "/var/www/certbot_example_test" \
    "/var/www/certbot.example.test/logs/access.log" "/var/www/certbot_example_test/logs/access.log" \
    "/var/www/certbot.example.test/logs/error.log" "/var/www/certbot_example_test/logs/error.log")"
unrepresentable="$(vhost_unrepresentable_lines "$compare_config" "$rendered")"
rm -f -- "$compare_config"
# The fixture proxy location lacks X-Real-IP / X-Forwarded-* headers
# and proxy_cache_bypass that the stub adds, but those are lines the
# stub ADDS (new-minus-old), not lines the old config loses. Only
# old-minus-new counts, so the only acceptable leftovers here are
# none: the fixture uses the same directives with the same values.
[[ -z "$unrepresentable" ]] || fail "Certbot-touched proxy config should have no unrepresentable directives, got: $unrepresentable"

# An extra location block the stubs cannot represent must be flagged.
cat > "$TEST_ROOT/extra.example.test.conf" <<'EOF'
server {
    listen 80;
    server_name extra.example.test;
    root /var/www/extra.example.test/htmldocs;
    access_log /var/www/extra.example.test/logs/access.log;
    error_log /var/www/extra.example.test/logs/error.log;
    location / { try_files $uri $uri/ =404; }
    location /api/ {
        proxy_pass http://127.0.0.1:8080;
    }
}
EOF
vhost_render_full_config extra.example.test static false "$rendered" \
    "DOMAIN=extra.example.test" \
    "WEB_ROOT=/var/www/extra_example_test/htmldocs" \
    "ACCESS_LOG=/var/www/extra_example_test/logs/access.log" \
    "ERROR_LOG=/var/www/extra_example_test/logs/error.log" \
    "ACME_WEBROOT=/var/www/extra_example_test/htmldocs" \
    "PHP_FPM_SOCKET=" \
    "UPSTREAM=" \
    "REDIRECT_TARGET=" \
    "SSL_CERTIFICATE=" \
    "SSL_CERTIFICATE_KEY=" || fail "rendering the extra-location config should succeed"
compare_config="$(vhost_rewrite_paths "$TEST_ROOT/extra.example.test.conf" \
    "/var/www/extra.example.test/htmldocs" "/var/www/extra_example_test/htmldocs" \
    "/var/www/extra.example.test/logs/access.log" "/var/www/extra_example_test/logs/access.log" \
    "/var/www/extra.example.test/logs/error.log" "/var/www/extra_example_test/logs/error.log")"
unrepresentable="$(vhost_unrepresentable_lines "$compare_config" "$rendered")"
rm -f -- "$compare_config"
printf '%s\n' "$unrepresentable" | grep -q 'proxy_pass http://127.0.0.1:8080;' || fail "the extra /api/ proxy_pass must be reported as unrepresentable, got: $unrepresentable"
printf '%s\n' "$unrepresentable" | grep -q 'location /api/ {' || fail "the extra /api/ location must be reported as unrepresentable, got: $unrepresentable"

# --- Rendering --------------------------------------------------------
# Rendered configs carry the marker and no leftover placeholders.
head -n 1 "$rendered" | grep -q '^# NVM type: static$' || fail "rendered config should start with the type marker"
if grep -q '@@' "$rendered"; then
    fail "rendered config must not contain leftover placeholders"
fi

# --- Site directory derivation ----------------------------------------
[[ "$(vhost_site_dir_from_root /var/www/example.test/htmldocs/public)" == /var/www/example.test ]] || fail "Laravel root should map to the site directory"
[[ "$(vhost_site_dir_from_root /var/www/example.test/htmldocs)" == /var/www/example.test ]] || fail "static root should map to the site directory"
[[ "$(vhost_site_dir_from_root /var/www/example.test)" == /var/www/example.test ]] || fail "proxy root is the site directory itself"
vhost_site_dir_is_safe /var/www/example.test || fail "/var/www/example.test should be a safe site directory"
if vhost_site_dir_is_safe /var/www; then
    fail "/var/www itself must never be moved or deleted"
fi
if vhost_site_dir_is_safe /etc; then
    fail "/etc must never be moved or deleted"
fi

# --- Confirmation helper ----------------------------------------------
printf 'yes\n' | ui_confirm "Confirm?" || fail "'yes' should confirm"
if printf 'no\n' | ui_confirm "Confirm?"; then
    fail "'no' must not confirm"
fi
if printf '\n' | ui_confirm "Confirm?"; then
    fail "an empty answer must not confirm"
fi
if printf 'YES\n' | ui_confirm "Confirm?"; then
    fail "only an exact lowercase 'yes' must confirm"
fi

printf '%s\n' 'VHost adopt unit tests passed.'
