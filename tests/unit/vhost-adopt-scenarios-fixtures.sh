#!/usr/bin/env bash
# Sourced scenario fragment; setup lives in the entry test.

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

