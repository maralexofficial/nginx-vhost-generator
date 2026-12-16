#!/usr/bin/env bash
set -Eeuo pipefail
# shellcheck source=helper.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
test_init_root
test_fake_nginx_systemctl
test_export_sandbox_env
test_source_bootstrap

CLI="$ROOT_DIR/bin/nginx-vhost-generator"
STUBS="$NVM_STUBS_DIR"
mkdir -p "$STUBS/locations"

# A custom proxy type with its own location fragment.
cat > "$STUBS/myapp.http.stub" <<'STUB'
# NVM stub: myapp
# NVM description: My application proxy
# NVM extra: upstream
# NVM based-on: proxy
server {
    listen 80;
    listen [::]:80;
    server_name @@DOMAIN@@;
    root @@WEB_ROOT@@;
    access_log @@ACCESS_LOG@@;
    error_log @@ERROR_LOG@@;
    add_header X-Custom-Stub myapp always;
    location ^~ /.well-known/acme-challenge/ {
        root @@ACME_WEBROOT@@;
        default_type text/plain;
        try_files $uri =404;
    }
@@MAIN_LOCATION@@
}
STUB
cat > "$STUBS/myapp.https.stub" <<'STUB'
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    http2 on;
    server_name @@DOMAIN@@;
    root @@WEB_ROOT@@;
    access_log @@ACCESS_LOG@@;
    error_log @@ERROR_LOG@@;
    add_header X-Custom-Stub myapp always;
    # BEGIN NVM MANAGED TLS
    ssl_certificate @@SSL_CERTIFICATE@@;
    ssl_certificate_key @@SSL_CERTIFICATE_KEY@@;
    ssl_protocols TLSv1.2 TLSv1.3;
    # END NVM MANAGED TLS
    include /etc/nginx/snippets/global-error-location.conf;
    location ^~ /.well-known/acme-challenge/ {
        root @@ACME_WEBROOT@@;
        default_type text/plain;
        try_files $uri =404;
    }
@@MAIN_LOCATION@@
}
STUB
cat > "$STUBS/locations/myapp.stub" <<'STUB'
    location / {
        proxy_pass http://@@UPSTREAM@@;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Custom-App $host;
        proxy_cache_bypass $http_upgrade;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_connect_timeout 3600s;
        proxy_buffering off;
        client_max_body_size 0;
        proxy_intercept_errors on;
    }
STUB

# --list-stubs: builtin + custom, exit 0 when everything is valid.
list_output="$("$CLI" --list-stubs)" || fail '--list-stubs should succeed'
grep -q '^static .*builtin' <<< "$list_output" || fail '--list-stubs must list builtin types'
grep -q '^myapp .*custom .*proxy .*upstream .*My application proxy' <<< "$list_output" \
    || fail "--list-stubs must list the custom type, got: $list_output"

# Create with generic proxy options via based-on.
"$CLI" --create custom.example.test myapp 127.0.0.1:9100 \
    --no-access-log --forwarded-for overwrite --local-path /healthz \
    --header 'X-Frame-Options: SAMEORIGIN' --enable --yes >/dev/null \
    || fail 'custom create should succeed'
conf="$TEST_ROOT/nginx/available/custom.example.test.conf"
grep -q '^# NVM type: myapp$' "$conf" || fail 'marker must keep the custom type'
grep -q 'add_header X-Custom-Stub myapp always;' "$conf" || fail 'custom stub content missing'
grep -q 'proxy_pass http://127.0.0.1:9100;' "$conf" || fail 'custom upstream missing'
grep -q 'proxy_set_header X-Custom-App \$host;' "$conf" || fail 'custom location missing'
grep -q 'access_log off;' "$conf" || fail '--no-access-log must apply to custom types'
grep -q 'proxy_set_header X-Forwarded-For \$remote_addr;' "$conf" \
    || fail '--forwarded-for overwrite must apply to custom types'
grep -q 'location = /healthz {' "$conf" || fail '--local-path must apply to custom types'
grep -q 'add_header X-Frame-Options "SAMEORIGIN" always;' "$conf" \
    || fail 'server options must apply to custom types'
[[ -d "$TEST_ROOT/www/custom_example_test/logs" ]] || fail 'based-on proxy layout: logs/'
[[ ! -e "$TEST_ROOT/www/custom_example_test/htmldocs" ]] \
    || fail 'based-on proxy layout must not create htmldocs/'

# Show + regenerate (no-op) keep the custom type.
show_output="$("$CLI" --show custom.example.test)" || fail '--show custom should succeed'
grep -q 'custom (based on proxy, extra: upstream)' <<< "$show_output" \
    || fail "--show must report the custom stub, got: $show_output"
vhost_regenerate custom.example.test --yes > "$TEST_ROOT/regen.out" 2>&1 \
    || fail "regenerate custom should succeed: $(<"$TEST_ROOT/regen.out")"
grep -q 'already up to date' "$TEST_ROOT/regen.out" \
    || fail 'regenerate of a custom VHost must be a no-op'

# Enable SSL renders the custom HTTPS stub.
mkdir -p "$CERTBOT_LIVE_DIR/custom.example.test"
printf 'cert\n' > "$CERTBOT_LIVE_DIR/custom.example.test/fullchain.pem"
printf 'key\n' > "$CERTBOT_LIVE_DIR/custom.example.test/privkey.pem"
"$CLI" --enable-ssl custom.example.test >/dev/null || fail 'enable-ssl custom should succeed'
grep -q '^# NVM type: myapp$' "$conf" || fail 'marker must survive enable-ssl'
grep -q 'listen 443 ssl;' "$conf" || fail 'custom HTTPS block missing'
[[ "$(grep -c 'add_header X-Custom-Stub myapp always;' "$conf")" -eq 2 ]] \
    || fail 'custom stub content must render in HTTP and HTTPS blocks'
grep -q 'return 301 https://custom.example.test\$request_uri;' "$conf" \
    || fail 'HTTP must redirect to HTTPS'
vhost_regenerate custom.example.test --yes > "$TEST_ROOT/regen-ssl.out" 2>&1 \
    || fail 'regenerate after enable-ssl should succeed'
grep -q 'already up to date' "$TEST_ROOT/regen-ssl.out" \
    || fail 'regenerate after enable-ssl must be a no-op'

# Wizard lists the custom type dynamically (selection 7 = myapp).
export NVM_WIZARD_TTY="$TEST_ROOT/wizard-tty"
printf '%s\n' wiz-custom.example.test 7 '' 9101 y append '' '' y y 0 3600 \
    n n y '' '' '' '' '' '' y n n y n '' y n y > "$NVM_WIZARD_TTY"
app_wizard_create > "$TEST_ROOT/wizard.out" 2>&1 \
    || fail "custom wizard should succeed: $(<"$TEST_ROOT/wizard.out")"
grep -q '^# NVM type: myapp$' "$TEST_ROOT/nginx/available/wiz-custom.example.test.conf" \
    || fail 'wizard must create the custom type'
grep -q 'proxy_pass http://127.0.0.1:9101;' \
    "$TEST_ROOT/nginx/available/wiz-custom.example.test.conf" \
    || fail 'wizard upstream for custom type'

# Adopt a hand-written proxy config as the custom type.
mkdir -p "$TEST_ROOT/nginx/available" "$TEST_ROOT/www/adopt_example_test/logs"
cat > "$TEST_ROOT/nginx/available/adopt.example.test.conf" <<EOF
server {
    listen 80;
    server_name adopt.example.test;
    root $TEST_ROOT/www/adopt_example_test;
    access_log $TEST_ROOT/www/adopt_example_test/logs/access.log;
    error_log $TEST_ROOT/www/adopt_example_test/logs/error.log;
    location / {
        proxy_pass http://127.0.0.1:9102;
    }
}
EOF
"$CLI" --adopt adopt.example.test myapp --yes > "$TEST_ROOT/adopt.out" 2>&1 \
    || fail "adopt as custom type should succeed: $(<"$TEST_ROOT/adopt.out")"
grep -q '^# NVM type: myapp$' "$TEST_ROOT/nginx/available/adopt.example.test.conf" \
    || fail 'adopt must record the custom type'
grep -q 'proxy_pass http://127.0.0.1:9102;' \
    "$TEST_ROOT/nginx/available/adopt.example.test.conf" \
    || fail 'adopt must keep the upstream from the existing config'

# A custom static type without a location fragment falls back to the
# based-on builtin location; extra: none refuses an EXTRA argument.
sed -e 's/myapp/docs/g' -e 's/My application proxy/Documentation site/' \
    -e 's/extra: upstream/extra: none/' -e 's/based-on: proxy/based-on: static/' \
    "$STUBS/myapp.http.stub" > "$STUBS/docs.http.stub"
sed -e 's/myapp/docs/g' "$STUBS/myapp.https.stub" > "$STUBS/docs.https.stub"
if "$CLI" --create docs-bad.example.test docs some-extra --yes >/dev/null 2>&1; then
    fail 'extra: none custom type must refuse an EXTRA argument'
fi
"$CLI" --create docs.example.test docs --index 'index.html home.html' --yes >/dev/null \
    || fail 'custom static create should succeed'
grep -q '^# NVM type: docs$' "$TEST_ROOT/nginx/available/docs.example.test.conf" \
    || fail 'custom static marker missing'
grep -q 'index index.html home.html;' "$TEST_ROOT/nginx/available/docs.example.test.conf" \
    || fail '--index must apply via based-on static'
grep -q 'try_files \$uri \$uri/ =404;' "$TEST_ROOT/nginx/available/docs.example.test.conf" \
    || fail 'builtin location fallback must render'
[[ -d "$TEST_ROOT/www/docs_example_test/htmldocs" ]] \
    || fail 'based-on static layout must create htmldocs/'
if "$CLI" --create docs-proxy.example.test docs --local-path /healthz --yes >/dev/null 2>&1; then
    fail 'proxy-only options must be refused for based-on static'
fi

# Invalid custom stubs: listed with an error, --list-stubs exits
# non-zero, and --create refuses them. Each case is cleaned up.
expect_invalid() {
    local name="$1"
    if "$CLI" --list-stubs > "$TEST_ROOT/list-invalid.out" 2>&1; then
        fail "--list-stubs must exit non-zero with invalid stub: $name"
    fi
    grep -q "$name" "$TEST_ROOT/list-invalid.out" \
        || fail "--list-stubs must report invalid stub $name, got: $(<"$TEST_ROOT/list-invalid.out")"
}
cleanup_stub() { rm -f -- "$STUBS/$1.http.stub" "$STUBS/$1.https.stub" "$STUBS/locations/$1.stub"; }
clone_stub() {
    sed "s/myapp/$1/g" "$STUBS/myapp.http.stub" > "$STUBS/$1.http.stub"
    sed "s/myapp/$1/g" "$STUBS/myapp.https.stub" > "$STUBS/$1.https.stub"
}

clone_stub static; expect_invalid static; cleanup_stub static
clone_stub Bad_Name; expect_invalid Bad_Name; cleanup_stub Bad_Name
clone_stub orphan; rm -f -- "$STUBS/orphan.https.stub"; expect_invalid orphan; cleanup_stub orphan
clone_stub linked; rm -f -- "$STUBS/linked.http.stub"
ln -s -- "$STUBS/myapp.http.stub" "$STUBS/linked.http.stub"
expect_invalid linked; cleanup_stub linked
clone_stub mismatch
sed -i 's/extra: upstream/extra: socket/' "$STUBS/mismatch.http.stub"
expect_invalid mismatch; cleanup_stub mismatch
clone_stub bogusbase
sed -i 's/based-on: proxy/based-on: bogus/' "$STUBS/bogusbase.http.stub"
expect_invalid bogusbase; cleanup_stub bogusbase
clone_stub badplace
printf '%s\n' '# @@BOGUS@@' >> "$STUBS/badplace.http.stub"
expect_invalid badplace
if "$CLI" --create badplace.example.test badplace 127.0.0.1:9103 --yes >/dev/null 2>&1; then
    fail 'unknown placeholder must refuse --create'
fi
cleanup_stub badplace
clone_stub internal
printf '%s\n' '# @@WWW_MODE@@' >> "$STUBS/internal.http.stub"
expect_invalid internal; cleanup_stub internal
clone_stub sslescape
printf '%s\n' '# @@SSL_CERTIFICATE@@' >> "$STUBS/sslescape.http.stub"
expect_invalid sslescape; cleanup_stub sslescape
clone_stub badloc
printf '%s\n' '    location / { return 200 "@@MAIN_LOCATION@@"; }' > "$STUBS/locations/badloc.stub"
expect_invalid badloc; cleanup_stub badloc
printf '%s\n' 'server { listen 80; }' > "$STUBS/stray.stub"
expect_invalid stray; rm -f -- "$STUBS/stray.stub"

# Traversal / unknown types never reach the filesystem.
if "$CLI" --create trav.example.test '../myapp' 127.0.0.1:9104 --yes >/dev/null 2>&1; then
    fail 'traversal type name must be refused'
fi
if "$CLI" --create unknown.example.test nosuchtype --yes >/dev/null 2>&1; then
    fail 'unknown type must be refused'
fi

# Everything valid again.
"$CLI" --list-stubs >/dev/null || fail '--list-stubs must succeed after cleanup'

printf '%s\n' 'Custom stub integration tests passed.'
