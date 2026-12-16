#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=helper.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
test_init_root
mkdir -p "$TEST_ROOT/certs/example.test"
test_fake_nginx_systemctl
test_export_sandbox_env
test_source_bootstrap

printf '%s\\n' 'test certificate' > "$TEST_ROOT/certs/example.test/fullchain.pem"
printf '%s\\n' 'test private key' > "$TEST_ROOT/certs/example.test/privkey.pem"

vhost_create example.test static
vhost_enable example.test
cp "$TEST_ROOT/nginx/available/example.test.conf" "$TEST_ROOT/original.conf"

vhost_enable_ssl example.test
grep -Fq 'return 301 https://example.test$request_uri;' "$TEST_ROOT/nginx/available/example.test.conf"
grep -q 'http2 on;' "$TEST_ROOT/nginx/available/example.test.conf"
grep -q 'ssl_protocols TLSv1.2 TLSv1.3;' "$TEST_ROOT/nginx/available/example.test.conf"
grep -q 'ssl_certificate_key' "$TEST_ROOT/nginx/available/example.test.conf"
grep -Fq 'location ^~ /.well-known/acme-challenge/' "$TEST_ROOT/nginx/available/example.test.conf"

# Golden test: the TLS output must match the expected stub-rendered config
# byte-for-byte, including the $ variables.
cat > "$TEST_ROOT/expected-tls.conf" <<EOF
# NVM type: static
# Static files served from the document root.
server {
    listen 80;
    listen [::]:80;
    server_name example.test;
    root $TEST_ROOT/www/example_test/htmldocs;
    access_log $TEST_ROOT/www/example_test/logs/access.log;
    error_log $TEST_ROOT/www/example_test/logs/error.log;
    location ^~ /.well-known/acme-challenge/ {
        root $TEST_ROOT/www/letsencrypt;
        default_type text/plain;
        try_files \$uri =404;
    }
    location / {
        return 301 https://example.test\$request_uri;
    }
}

# BEGIN NVM MANAGED HTTPS SERVER
# Static files served from the document root.
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    http2 on;
    server_name example.test;
    root $TEST_ROOT/www/example_test/htmldocs;
    index index.html;
    access_log $TEST_ROOT/www/example_test/logs/access.log;
    error_log $TEST_ROOT/www/example_test/logs/error.log;
    # BEGIN NVM MANAGED TLS
    ssl_certificate $TEST_ROOT/certs/example.test/fullchain.pem;
    ssl_certificate_key $TEST_ROOT/certs/example.test/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:NVM_TLS_CACHE:10m;
    ssl_session_timeout 1d;
    ssl_session_tickets off;
    # END NVM MANAGED TLS
    # Central error pages (managed on the host in /var/www/nginx-errors/).
    include /etc/nginx/snippets/global-error-location.conf;
    location ^~ /.well-known/acme-challenge/ {
        root $TEST_ROOT/www/letsencrypt;
        default_type text/plain;
        try_files \$uri =404;
    }
    location / {
        try_files \$uri \$uri/ =404;
    }
    location ~ /\.(?!well-known).* {
        deny all;
    }
}

# END NVM MANAGED HTTPS SERVER
EOF
diff -u "$TEST_ROOT/expected-tls.conf" "$TEST_ROOT/nginx/available/example.test.conf" || {
    printf '%s\\n' 'TLS output does not match the expected stub-rendered config.' >&2
    exit 1
}

if vhost_enable_ssl example.test; then
    printf '%s\\n' 'Duplicate HTTPS activation should be rejected.' >&2
    exit 1
fi

# A config without the type marker (created before the stub rework) cannot
# be TLS-enabled.
mkdir -p "$TEST_ROOT/certs/legacy.example.test"
vhost_create legacy.example.test static
vhost_enable legacy.example.test
printf '%s\\n' 'test certificate' > "$TEST_ROOT/certs/legacy.example.test/fullchain.pem"
printf '%s\\n' 'test private key' > "$TEST_ROOT/certs/legacy.example.test/privkey.pem"
sed -i '1d' "$TEST_ROOT/nginx/available/legacy.example.test.conf"
if vhost_enable_ssl legacy.example.test; then
    printf '%s\\n' 'TLS activation without a type marker should be rejected.' >&2
    exit 1
fi

mkdir -p "$TEST_ROOT/certs/rollback.example.test"
vhost_create rollback.example.test static
vhost_enable rollback.example.test
printf '%s\\n' 'test certificate' > "$TEST_ROOT/certs/rollback.example.test/fullchain.pem"
printf '%s\\n' 'test private key' > "$TEST_ROOT/certs/rollback.example.test/privkey.pem"
cp "$TEST_ROOT/nginx/available/rollback.example.test.conf" "$TEST_ROOT/rollback.original"
export FAKE_NGINX_FAIL=1
if vhost_enable_ssl rollback.example.test; then
    printf '%s\\n' 'TLS activation should fail when nginx -t fails.' >&2
    exit 1
fi
cmp -s "$TEST_ROOT/rollback.original" "$TEST_ROOT/nginx/available/rollback.example.test.conf" || {
    printf '%s\\n' 'TLS rollback did not restore the original configuration.' >&2
    exit 1
}
export FAKE_NGINX_FAIL=0
# Proxy VHost: TLS activation keeps the upstream, timeouts and error
# handling, and adds http2 plus the central error pages.
mkdir -p "$TEST_ROOT/certs/proxy.example.test"
vhost_create proxy.example.test proxy 127.0.0.1:9000
vhost_enable proxy.example.test
printf '%s\\n' 'test certificate' > "$TEST_ROOT/certs/proxy.example.test/fullchain.pem"
printf '%s\\n' 'test private key' > "$TEST_ROOT/certs/proxy.example.test/privkey.pem"
vhost_enable_ssl proxy.example.test
grep -q 'proxy_pass http://127.0.0.1:9000;' "$TEST_ROOT/nginx/available/proxy.example.test.conf"
grep -q 'http2 on;' "$TEST_ROOT/nginx/available/proxy.example.test.conf"
grep -q 'include /etc/nginx/snippets/global-error-location.conf;' "$TEST_ROOT/nginx/available/proxy.example.test.conf"
grep -q 'proxy_intercept_errors on;' "$TEST_ROOT/nginx/available/proxy.example.test.conf"
grep -q 'proxy_buffering off;' "$TEST_ROOT/nginx/available/proxy.example.test.conf"

# Proxy with both toggles: enable-ssl preserves markers, access_log
# off in both blocks and X-Forwarded-For overwrite.
mkdir -p "$TEST_ROOT/certs/auth.example.test"
vhost_create auth.example.test proxy 127.0.0.1:8787 --no-access-log --no-error-log --forwarded-for overwrite --local-path /healthz --allow 'GET =/oauth/callback' --no-intercept-errors --max-body-size 10m --proxy-timeout 60 --no-websockets
vhost_enable auth.example.test
printf '%s\n' 'test certificate' > "$TEST_ROOT/certs/auth.example.test/fullchain.pem"
printf '%s\n' 'test private key' > "$TEST_ROOT/certs/auth.example.test/privkey.pem"
vhost_enable_ssl auth.example.test
grep -q '^# NVM access-log: off$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'enable-ssl must preserve the access-log marker'
grep -q '^# NVM forwarded-for: overwrite$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'enable-ssl must preserve the forwarded-for marker'
[[ "$(grep -c 'access_log off;' "$TEST_ROOT/nginx/available/auth.example.test.conf")" -eq 2 ]] \
    || fail 'access_log off must render in HTTP and HTTPS blocks'
grep -q 'proxy_set_header X-Forwarded-For \$remote_addr;' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'enable-ssl must preserve X-Forwarded-For overwrite'
if grep -q 'proxy_add_x_forwarded_for' "$TEST_ROOT/nginx/available/auth.example.test.conf"; then
    fail 'enable-ssl must not restore X-Forwarded-For append'
fi
grep -q '^# NVM local-path: /healthz$' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'enable-ssl must preserve the local-path marker'
[[ "$(grep -c 'location = /healthz {' "$TEST_ROOT/nginx/available/auth.example.test.conf")" -eq 1 ]] \
    || fail 'local-only location must render once (HTTPS block, not the redirect block)'
for marker in '# NVM allow: GET =/oauth/callback' '# NVM intercept-errors: off' '# NVM max-body-size: 10m' '# NVM proxy-timeout: 60' '# NVM websockets: off' '# NVM error-log: off'; do
    grep -q "^${marker}$" "$TEST_ROOT/nginx/available/auth.example.test.conf" \
        || fail "enable-ssl must preserve marker: $marker"
done
grep -q 'location / { return 404; }' "$TEST_ROOT/nginx/available/auth.example.test.conf" \
    || fail 'enable-ssl must preserve allow main-location 404'
if grep -q 'proxy_set_header Upgrade' "$TEST_ROOT/nginx/available/auth.example.test.conf"; then
    fail 'enable-ssl must preserve websockets off'
fi

# Redirect VHost: TLS activation keeps the redirect target.
mkdir -p "$TEST_ROOT/certs/go.example.test"
vhost_create go.example.test redirect https://example.org/
vhost_enable go.example.test
printf '%s\\n' 'test certificate' > "$TEST_ROOT/certs/go.example.test/fullchain.pem"
printf '%s\\n' 'test private key' > "$TEST_ROOT/certs/go.example.test/privkey.pem"
vhost_enable_ssl go.example.test
grep -q 'return 301 https://example.org/;' "$TEST_ROOT/nginx/available/go.example.test.conf"
grep -q 'http2 on;' "$TEST_ROOT/nginx/available/go.example.test.conf"

# A config Certbot has edited is refused untouched: only this tool edits
# VHost configurations, Certbot only fetches certificates.
mkdir -p "$TEST_ROOT/certs/tainted.example.test"
vhost_create tainted.example.test static
vhost_enable tainted.example.test
printf '%s\\n' 'test certificate' > "$TEST_ROOT/certs/tainted.example.test/fullchain.pem"
printf '%s\\n' 'test private key' > "$TEST_ROOT/certs/tainted.example.test/privkey.pem"
printf '%s\\n' '# managed by Certbot' >> "$TEST_ROOT/nginx/available/tainted.example.test.conf"
cp "$TEST_ROOT/nginx/available/tainted.example.test.conf" "$TEST_ROOT/tainted.original"
if vhost_enable_ssl tainted.example.test; then
    printf '%s\\n' 'TLS activation must refuse Certbot-managed configs.' >&2
    exit 1
fi
cmp -s "$TEST_ROOT/tainted.original" "$TEST_ROOT/nginx/available/tainted.example.test.conf" || {
    printf '%s\\n' 'Refused TLS activation must not change the config.' >&2
    exit 1
}

# A suffixed certificate directory (Certbot creates <domain>-NNNN when
# the name is taken) is recognised by --enable-ssl, and the rendered
# certificate lines point at the directory actually found.
mkdir -p "$TEST_ROOT/certs/suffixed.example.test-0001"
vhost_create suffixed.example.test static
vhost_enable suffixed.example.test
printf '%s\n' 'test certificate' > "$TEST_ROOT/certs/suffixed.example.test-0001/fullchain.pem"
printf '%s\n' 'test private key' > "$TEST_ROOT/certs/suffixed.example.test-0001/privkey.pem"
vhost_enable_ssl suffixed.example.test
grep -q "ssl_certificate $TEST_ROOT/certs/suffixed.example.test-0001/fullchain.pem;" "$TEST_ROOT/nginx/available/suffixed.example.test.conf" || {
    printf '%s\n' '--enable-ssl should use the -0001 certificate directory when only it exists.' >&2
    exit 1
}
grep -q "ssl_certificate_key $TEST_ROOT/certs/suffixed.example.test-0001/privkey.pem;" "$TEST_ROOT/nginx/available/suffixed.example.test.conf" || {
    printf '%s\n' '--enable-ssl should use the -0001 key file when only it exists.' >&2
    exit 1
}

# When both the exact directory and a suffixed one exist, the exact
# directory wins.
mkdir -p "$TEST_ROOT/certs/both.example.test" "$TEST_ROOT/certs/both.example.test-0001"
vhost_create both.example.test static
vhost_enable both.example.test
printf '%s\n' 'test certificate' > "$TEST_ROOT/certs/both.example.test/fullchain.pem"
printf '%s\n' 'test private key' > "$TEST_ROOT/certs/both.example.test/privkey.pem"
printf '%s\n' 'other certificate' > "$TEST_ROOT/certs/both.example.test-0001/fullchain.pem"
printf '%s\n' 'other private key' > "$TEST_ROOT/certs/both.example.test-0001/privkey.pem"
vhost_enable_ssl both.example.test
grep -q "ssl_certificate $TEST_ROOT/certs/both.example.test/fullchain.pem;" "$TEST_ROOT/nginx/available/both.example.test.conf" || {
    printf '%s\n' '--enable-ssl should prefer the exact certificate directory over a suffixed one.' >&2
    exit 1
}
if grep -q -- '-0001' "$TEST_ROOT/nginx/available/both.example.test.conf"; then
    printf '%s\n' '--enable-ssl must not reference the suffixed directory when the exact one exists.' >&2
    exit 1
fi

printf '%s\\n' 'TLS activation and rollback integration tests passed.'
