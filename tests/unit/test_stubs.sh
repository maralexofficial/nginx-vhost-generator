#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export APP_ROOT="$ROOT_DIR"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
# Exported before sourcing so DEFAULT_NGINX_AVAILABLE picks it up.
export NGINX_SITES_AVAILABLE="$TEST_ROOT"
# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

TEMPLATES="$ROOT_DIR/src/templates"
PLACEHOLDERS=(
    "DOMAIN=example.test"
    "WEB_ROOT=/var/www/example.test/htmldocs"
    "ACCESS_LOG=/var/www/example.test/logs/access.log"
    "ERROR_LOG=/var/www/example.test/logs/error.log"
    "ACME_WEBROOT=/var/www/example.test/htmldocs"
    "PHP_FPM_SOCKET=/run/php/php8.4-fpm.sock"
    "SSL_CERTIFICATE=/etc/letsencrypt/live/example.test/fullchain.pem"
    "SSL_CERTIFICATE_KEY=/etc/letsencrypt/live/example.test/privkey.pem"
    "UPSTREAM=127.0.0.1:9000"
    "REDIRECT_TARGET=https://example.org/"
)

render_location() {
    stub_render "$TEMPLATES/locations/${1}.stub" "${PLACEHOLDERS[@]}"
}

# Every stub renders without leftover placeholders, with log directives
# pointing into the VHost's own logs/ directory.
for type in static php laravel proxy node redirect; do
    location="$(render_location "$type")" || fail "location fragment for ${type} should render"
    for block in http https; do
        rendered="$(stub_render "$TEMPLATES/${type}.${block}.stub" "${PLACEHOLDERS[@]}" "MAIN_LOCATION=${location}")" || fail "${type}.${block}.stub should render"
        [[ "$rendered" != *'@@'* ]] || fail "${type}.${block}.stub has leftover placeholders"
        [[ "$rendered" == *'server_name example.test;'* ]] || fail "${type}.${block}.stub should contain the domain"
        [[ "$rendered" == *'access_log /var/www/example.test/logs/access.log;'* ]] || fail "${type}.${block}.stub should contain the access log directive"
        [[ "$rendered" == *'error_log /var/www/example.test/logs/error.log;'* ]] || fail "${type}.${block}.stub should contain the error log directive"
        [[ "$rendered" == *'location ^~ /.well-known/acme-challenge/ {'$'\n''        root /var/www/example.test/htmldocs;'* ]] || fail "${type}.${block}.stub should serve ACME challenges from the webroot"
    done
    rendered_https="$(stub_render "$TEMPLATES/${type}.https.stub" "${PLACEHOLDERS[@]}" "MAIN_LOCATION=${location}")" || fail "${type}.https.stub should render"
    [[ "$rendered_https" == *'listen 443 ssl;'* && "$rendered_https" == *'http2 on;'* ]] || fail "${type}.https.stub should listen on 443 ssl with http2 on"
    [[ "$rendered_https" == *'listen [::]:443 ssl;'* ]] || fail "${type}.https.stub should listen on 443 ssl (IPv6)"
    [[ "$rendered_https" == *'include /etc/nginx/snippets/global-error-location.conf;'* ]] || fail "${type}.https.stub should include the central error pages"
    [[ "$rendered_https" == *'ssl_protocols TLSv1.2 TLSv1.3;'* ]] || fail "${type}.https.stub should enable TLS 1.2/1.3"
    [[ "$rendered_https" == *'ssl_certificate /etc/letsencrypt/live/example.test/fullchain.pem;'* ]] || fail "${type}.https.stub should reference the certificate"
    # Cert lines sit after the log lines and before the central error
    # pages (node1 standard, decided 2026-12-10).
    tls_pos="$(printf '%s' "$rendered_https" | grep -n 'BEGIN NVM MANAGED TLS' | cut -d: -f1)"
    error_pos="$(printf '%s' "$rendered_https" | grep -n 'error_log /var/www/example.test/logs/error.log;' | cut -d: -f1)"
    include_pos="$(printf '%s' "$rendered_https" | grep -n 'include /etc/nginx/snippets/global-error-location.conf;' | cut -d: -f1)"
    [[ "$error_pos" -lt "$tls_pos" && "$tls_pos" -lt "$include_pos" ]] || fail "${type}.https.stub should place the TLS block after the log lines and before the error pages"
done

# Type-specific content.
static_http="$(stub_render "$TEMPLATES/static.http.stub" "${PLACEHOLDERS[@]}" "MAIN_LOCATION=$(render_location static)")" || fail "static HTTP stub should render"
[[ "$static_http" == *'listen 80;'* ]] || fail "static HTTP stub should listen on 80"
[[ "$static_http" == *'root /var/www/example.test/htmldocs;'* ]] || fail "static HTTP stub should use htmldocs as document root"
[[ "$static_http" == *'location / { try_files $uri $uri/ =404; }'* ]] || fail "static location block is wrong"

php_http="$(stub_render "$TEMPLATES/php.http.stub" "${PLACEHOLDERS[@]}" "MAIN_LOCATION=$(render_location php)")" || fail "PHP HTTP stub should render"
[[ "$php_http" == *'fastcgi_pass unix:/run/php/php8.4-fpm.sock;'* ]] || fail "PHP stub should pass the PHP-FPM socket"

laravel_http="$(stub_render "$TEMPLATES/laravel.http.stub" "${PLACEHOLDERS[@]}" "MAIN_LOCATION=$(render_location laravel)")" || fail "Laravel HTTP stub should render"
[[ "$laravel_http" == *'location / { try_files $uri $uri/ /index.php?$query_string; }'* ]] || fail "Laravel location block is wrong"

proxy_http="$(stub_render "$TEMPLATES/proxy.http.stub" "${PLACEHOLDERS[@]}" "MAIN_LOCATION=$(render_location proxy)")" || fail "proxy HTTP stub should render"
[[ "$proxy_http" == *'proxy_pass http://127.0.0.1:9000;'* ]] || fail "proxy stub should pass the upstream"
for nginx_var in '$http_upgrade' '$host' '$remote_addr' '$proxy_add_x_forwarded_for' '$scheme'; do
    [[ "$proxy_http" == *"$nginx_var"* ]] || fail "proxy stub lost ${nginx_var}"
done

redirect_http="$(stub_render "$TEMPLATES/redirect.http.stub" "${PLACEHOLDERS[@]}" "MAIN_LOCATION=$(render_location redirect)")" || fail "redirect HTTP stub should render"
[[ "$redirect_http" == *'return 301 https://example.org/;'* ]] || fail "redirect stub should return the target URL"

# The HTTPS redirect fragment must keep $ variables byte-identical
# (regression test for the 2026-12-08 incident).
redirect_location="$(stub_render "$TEMPLATES/locations/https-redirect.stub" "${PLACEHOLDERS[@]}")" || fail "HTTPS redirect fragment should render"
[[ "$redirect_location" == *'return 301 https://$host$request_uri;'* ]] || fail "HTTPS redirect must keep \$host\$request_uri byte-identical"
[[ "$laravel_http" == *'$query_string'* ]] || fail "Laravel stub lost \$query_string"

# Missing placeholders fail loudly instead of producing a broken config.
if stub_render "$TEMPLATES/locations/proxy.stub" "DOMAIN=example.test" >/dev/null 2>&1; then
    fail "rendering the proxy location without UPSTREAM must fail"
fi
if stub_render "$TEMPLATES/proxy.http.stub" "${PLACEHOLDERS[@]}" >/dev/null 2>&1; then
    fail "rendering without MAIN_LOCATION must fail"
fi

printf '%s\n' 'server_name @@BOGUS@@;' > "$TEST_ROOT/bogus.stub"
if stub_render "$TEST_ROOT/bogus.stub" "DOMAIN=example.test" >/dev/null 2>&1; then
    fail "unknown placeholder @@BOGUS@@ must fail"
fi

# Document root and type marker helpers, read from a generated config.
printf '%s\n' \
    '# NVM type: laravel' \
    'server {' \
    '    server_name app.example.test;' \
    '    root /var/www/app.example.test/htmldocs/public;' \
    '    access_log /var/www/app.example.test/logs/access.log;' \
    '    error_log /var/www/app.example.test/logs/error.log;' \
    '    location ~ \.php$ {' \
    '        fastcgi_pass unix:/run/php/php8.4-fpm.sock;' \
    '    }' \
    '}' > "$TEST_ROOT/app.example.test.conf"
[[ "$(vhost_document_root app.example.test)" == '/var/www/app.example.test/htmldocs/public' ]] || fail "vhost_document_root should read the Laravel document root"
[[ "$(vhost_type_from_config "$TEST_ROOT/app.example.test.conf")" == 'laravel' ]] || fail "vhost_type_from_config should read the type marker"
[[ "$(config_directive_value "$TEST_ROOT/app.example.test.conf" access_log)" == '/var/www/app.example.test/logs/access.log' ]] || fail "config_directive_value should read access_log"
[[ "$(config_directive_value "$TEST_ROOT/app.example.test.conf" fastcgi_pass)" == 'unix:/run/php/php8.4-fpm.sock' ]] || fail "config_directive_value should read fastcgi_pass"
if config_directive_value "$TEST_ROOT/app.example.test.conf" does_not_exist >/dev/null 2>&1; then
    fail "config_directive_value must fail for a missing directive"
fi

# Document root per type.
[[ "$(vhost_docroot_for_type /var/www/example.test laravel)" == '/var/www/example.test/htmldocs/public' ]] || fail "Laravel document root must be htmldocs/public"
[[ "$(vhost_docroot_for_type /var/www/example.test static)" == '/var/www/example.test/htmldocs' ]] || fail "static document root must be htmldocs"
[[ "$(vhost_docroot_for_type /var/www/example.test php)" == '/var/www/example.test/htmldocs' ]] || fail "PHP document root must be htmldocs"
[[ "$(vhost_docroot_for_type /var/www/example.test proxy)" == '/var/www/example.test' ]] || fail "proxy VHosts serve nothing: document root is the site directory"
[[ "$(vhost_docroot_for_type /var/www/example.test node)" == '/var/www/example.test' ]] || fail "node VHosts serve nothing: document root is the site directory"
[[ "$(vhost_docroot_for_type /var/www/example.test redirect)" == '/var/www/example.test' ]] || fail "redirect VHosts serve nothing: document root is the site directory"

# Underscored site directory names (node1 standard).
[[ "$(vhost_site_dir_name example.com)" == 'example_com' ]] || fail "example.com must map to example_com"
[[ "$(vhost_site_dir_name portainer.maralexno.de)" == 'portainer_maralexno_de' ]] || fail "portainer.maralexno.de must map to portainer_maralexno_de"

# Upstream validation (host:port, required for proxy/node).
validate_upstream 127.0.0.1:9000 || fail "127.0.0.1:9000 is a valid upstream"
validate_upstream localhost:3000 || fail "localhost:3000 is a valid upstream"
for bad_upstream in '' '9000' '127.0.0.1' '127.0.0.1:abc' '127.0.0.1:0' '127.0.0.1:65536' '127.0.0.1:9000;id' '127.0.0.1:9000 ' 'http://127.0.0.1:9000'; do
    if validate_upstream "$bad_upstream"; then fail "upstream '${bad_upstream}' must be rejected"; fi
done

# Redirect target validation.
validate_redirect_target https://example.org/ || fail "https://example.org/ is a valid redirect target"
validate_redirect_target http://example.org:8080/path || fail "redirect target with port and path is valid"
for bad_target in '' 'example.org' 'ftp://example.org/' 'https://example.org/; rm -rf /' 'https://example.org/$host' 'https://exam ple.org/' 'https://example.org:99999/'; do
    if validate_redirect_target "$bad_target"; then fail "redirect target '${bad_target}' must be rejected"; fi
done

# ACME webroot helper: the root inside the challenge location, falling
# back to the server document root for older configs.
printf '%s\n' \
    'server {' \
    '    server_name example.test;' \
    '    root /var/www/example_test/htmldocs;' \
    '    location ^~ /.well-known/acme-challenge/ {' \
    '        root /var/www/letsencrypt;' \
    '        default_type text/plain;' \
    '        try_files $uri =404;' \
    '    }' \
    '}' > "$TEST_ROOT/acme.example.test.conf"
[[ "$(config_acme_webroot "$TEST_ROOT/acme.example.test.conf")" == '/var/www/letsencrypt' ]] || fail "config_acme_webroot should read the ACME location root"
[[ "$(config_acme_webroot "$TEST_ROOT/app.example.test.conf")" == '/var/www/app.example.test/htmldocs/public' ]] || fail "config_acme_webroot should fall back to the document root"


# PHP location must not duplicate try_files from fastcgi-php.conf.
for stub in php.http php.https laravel.http laravel.https; do
    if [[ "$(grep -c 'try_files' "$TEMPLATES/$stub.stub")" -gt 2 ]]; then
        fail "$stub.stub duplicates try_files from snippets/fastcgi-php.conf"
    fi
done

# --local-path validation and rendering.
for good in /healthz /internal/status /a-b_c.d~e; do
    validate_local_path "$good" || fail "validate_local_path should accept $good"
done
for bad in healthz '/healthz?x=1' '/health*' / /a//b /a/../b '/a b' '/$uri' '/a\\b' ''; do
    if validate_local_path "$bad"; then
        fail "validate_local_path must refuse: $bad"
    fi
done
local_rendered="$(vhost_local_path_locations 127.0.0.1:8787 '/healthz /metrics')"
[[ "$local_rendered" == *'location = /healthz {'* ]] || fail 'local location must render exact match'
[[ "$local_rendered" == *'allow 127.0.0.1;'* && "$local_rendered" == *'allow ::1;'* && "$local_rendered" == *'deny all;'* ]] \
    || fail 'local location must be loopback-only'
[[ "$local_rendered" == *'proxy_pass http://127.0.0.1:8787;'* ]] || fail 'local location must proxy to upstream'
[[ "$(vhost_local_paths_add '/healthz' /healthz)" == '/healthz' ]] || fail 'local path list must deduplicate'
[[ "$(vhost_local_paths_add '/healthz' /metrics)" == '/healthz /metrics' ]] || fail 'local path list must append'
markers="$(vhost_print_option_markers on append '/healthz /metrics')"
[[ "$markers" == *'# NVM local-path: /healthz'* && "$markers" == *'# NVM local-path: /metrics'* ]] \
    || fail 'local path markers must render per path'

# --allow / --max-body-size / --proxy-timeout validation.
[[ "$(validate_allow_rule 'GET =/oauth/callback')" == 'GET =/oauth/callback' ]] || fail 'allow exact rule'
[[ "$(validate_allow_rule 'GET /updates/')" == 'GET /updates/' ]] || fail 'allow prefix rule'
for bad in 'FETCH =/x' 'GET /x' 'GET =x' 'get =/x' 'GET' 'GET =/x extra'; do
    if validate_allow_rule "$bad" >/dev/null; then fail "validate_allow_rule must refuse: $bad"; fi
done
for good in 0 512k 10m 1g 1024; do validate_max_body_size "$good" || fail "max body should accept $good"; done
for bad in 10x -1 '' 1.5m; do
    if validate_max_body_size "$bad"; then fail "max body must refuse: $bad"; fi
done
[[ "$(validate_proxy_timeout 60s)" == 60 ]] || fail 'timeout accepts suffix'
if validate_proxy_timeout 0 >/dev/null; then fail 'timeout must refuse 0'; fi
if validate_proxy_timeout 99999 >/dev/null; then fail 'timeout must refuse >86400'; fi

printf '%s\n' "All stub tests passed."
