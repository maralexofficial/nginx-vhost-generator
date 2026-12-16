#!/usr/bin/env bash

# Option-detection adopt integration scenarios, split from
# test_vhost_adopt.sh by responsibility. Sourced by that entry
# point after the shared sandbox setup; not run standalone.

# --- 14. Adopt detects / sets / clears local-only paths -------------
mkdir -p "$TEST_ROOT/www/health_example_test/logs"
cat > "$NGINX_SITES_AVAILABLE/health.example.test.conf" <<EOF
server {
    listen 80;
    server_name health.example.test;
    root $TEST_ROOT/www/health_example_test;
    access_log $TEST_ROOT/www/health_example_test/logs/access.log;
    error_log $TEST_ROOT/www/health_example_test/logs/error.log;
    location / {
        proxy_pass http://127.0.0.1:9010;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
    location = /healthz {
        allow 127.0.0.1;
        allow ::1;
        deny all;
        proxy_pass http://127.0.0.1:9010;
    }
}
EOF
vhost_adopt health.example.test proxy 127.0.0.1:9010 --yes --force >/dev/null || fail "adopt detecting local path should succeed"
grep -q '^# NVM local-path: /healthz$' "$NGINX_SITES_AVAILABLE/health.example.test.conf" || fail "adopt must record detected local path"
grep -q 'location = /healthz {' "$NGINX_SITES_AVAILABLE/health.example.test.conf" || fail "adopt must keep local-only location"
vhost_regenerate health.example.test --yes > "$TEST_ROOT/regen-health.out" 2>&1 || fail "regenerate after local-path adopt should succeed"
grep -q 'already up to date' "$TEST_ROOT/regen-health.out" || fail "regenerate must preserve adopted local path"

# Explicit --local-path on adopt sets the list; --no-local-paths clears.
mkdir -p "$TEST_ROOT/www/setlocal_example_test/logs"
cat > "$NGINX_SITES_AVAILABLE/setlocal.example.test.conf" <<EOF
server {
    listen 80;
    server_name setlocal.example.test;
    root $TEST_ROOT/www/setlocal_example_test;
    access_log $TEST_ROOT/www/setlocal_example_test/logs/access.log;
    error_log $TEST_ROOT/www/setlocal_example_test/logs/error.log;
    location / { proxy_pass http://127.0.0.1:9011; }
}
EOF
vhost_adopt setlocal.example.test proxy 127.0.0.1:9011 --local-path /healthz --yes --force >/dev/null || fail "adopt with --local-path should succeed"
grep -q 'location = /healthz {' "$NGINX_SITES_AVAILABLE/setlocal.example.test.conf" || fail "adopt --local-path must render"

mkdir -p "$TEST_ROOT/www/clearlocal_example_test/logs"
cat > "$NGINX_SITES_AVAILABLE/clearlocal.example.test.conf" <<EOF
server {
    listen 80;
    server_name clearlocal.example.test;
    root $TEST_ROOT/www/clearlocal_example_test;
    access_log $TEST_ROOT/www/clearlocal_example_test/logs/access.log;
    error_log $TEST_ROOT/www/clearlocal_example_test/logs/error.log;
    location / { proxy_pass http://127.0.0.1:9012; }
    location = /healthz {
        allow 127.0.0.1;
        deny all;
        proxy_pass http://127.0.0.1:9012;
    }
}
EOF
vhost_adopt clearlocal.example.test proxy 127.0.0.1:9012 --no-local-paths --yes --force >/dev/null || fail "adopt with --no-local-paths should succeed"
if grep -q 'location = /healthz' "$NGINX_SITES_AVAILABLE/clearlocal.example.test.conf"; then
    fail "--no-local-paths must clear local-only locations"
fi

# --- 15. Adopt detects allow/intercept/body/timeout/websockets/error -
mkdir -p "$TEST_ROOT/www/broker_example_test/logs"
cat > "$NGINX_SITES_AVAILABLE/broker.example.test.conf" <<EOF
server {
    listen 80;
    server_name broker.example.test;
    root $TEST_ROOT/www/broker_example_test;
    access_log off;
    error_log off;
    location = /oauth/callback {
        limit_except GET { deny all; }
        proxy_pass http://127.0.0.1:9015;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_intercept_errors off;
        client_max_body_size 10m;
        proxy_read_timeout 60s;
        proxy_send_timeout 60s;
        proxy_connect_timeout 60s;
    }
    location / { return 404; }
}
EOF
vhost_adopt broker.example.test proxy 127.0.0.1:9015 --yes --force >/dev/null || fail "adopt detecting broker options should succeed"
for marker in '# NVM allow: GET =/oauth/callback' '# NVM intercept-errors: off' '# NVM max-body-size: 10m' '# NVM proxy-timeout: 60' '# NVM websockets: off' '# NVM error-log: off'; do
    grep -q "^${marker}$" "$NGINX_SITES_AVAILABLE/broker.example.test.conf" || fail "adopt must record marker: $marker"
done
grep -q 'location / { return 404; }' "$NGINX_SITES_AVAILABLE/broker.example.test.conf" || fail "adopt must keep allow 404 main location"
vhost_regenerate broker.example.test --yes > "$TEST_ROOT/regen-broker.out" 2>&1 || fail "regenerate after broker adopt should succeed"
grep -q 'already up to date' "$TEST_ROOT/regen-broker.out" || fail "regenerate must preserve broker options"

printf '%s\n' 'VHost adopt/regenerate/delete integration tests passed.'
