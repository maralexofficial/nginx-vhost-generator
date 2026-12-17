#!/usr/bin/env bash
# Sourced scenario fragment; setup lives in the entry test.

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

