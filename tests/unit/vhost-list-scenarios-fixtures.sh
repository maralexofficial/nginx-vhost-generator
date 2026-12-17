#!/usr/bin/env bash
# Sourced scenario fragment; setup lives in the entry test.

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

