#!/usr/bin/env bash
# Shared fixtures for unit and integration tests: the Certbot-touched
# proxy config and the certbot renew dry-run outputs/mocks. One
# definition, parameterized by domain and paths.

# write_certbot_proxy_fixture FILE DOMAIN SITE_ROOT CERT_DIR
write_certbot_proxy_fixture() {
    cat > "$1" <<EOF
server {
    if (\$host = $2) {
        return 301 https://\$host\$request_uri;
    } # managed by Certbot
    listen 80;
    listen [::]:80;
    server_name $2;
    root $3;
    access_log $3/logs/access.log;
    error_log $3/logs/error.log;
    location / {
        proxy_pass http://127.0.0.1:9000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host \$host;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_connect_timeout 3600s;
        proxy_buffering off;
        client_max_body_size 0;
        proxy_intercept_errors on;
    }
    listen 443 ssl;
    listen [::]:443 ssl;
    # ssl_certificate $4/fullchain.pem;
    # ssl_certificate_key $4/privkey.pem;
    ssl_certificate $4/fullchain.pem; # managed by Certbot
    ssl_certificate_key $4/privkey.pem; # managed by Certbot
}
EOF
}

# write_certbot_mock FILE [with-version]
write_certbot_mock() {
    {
        printf '%s\n' '#!/usr/bin/env bash'
        printf '%s\n' 'printf '\''%s\n'\'' "$*" >> "${CERTBOT_ARGV_LOG:-/dev/null}"'
        if [[ "${2:-}" == with-version ]]; then
            printf '%s\n' 'if [[ "${1:-}" == --version ]]; then' \
                "    printf '%s\\n' 'certbot 5.0.0'" '    exit 0' 'fi'
        fi
        printf '%s\n' 'cat -- "${CERTBOT_DRYRUN_OUTPUT:-/dev/null}"' \
            'exit "${CERTBOT_DRYRUN_EXIT:-0}"'
    } > "$1"
    chmod +x "$1"
}

# write_certbot_dryrun_ok FILE [with-debug-log]
write_certbot_dryrun_ok() {
    {
        [[ "${2:-}" == with-debug-log ]] \
            && printf '%s\n' 'Saving debug log to /var/log/letsencrypt/letsencrypt.log'
        cat <<'EOF'
Processing /etc/letsencrypt/renewal/example.com.conf
Cert not due for renewal, but simulating renewal for dry run
Processing /etc/letsencrypt/renewal/other.example.com.conf
Cert not due for renewal, but simulating renewal for dry run
Congratulations, all simulated renewals succeeded:
  /etc/letsencrypt/live/example.com/fullchain.pem (success)
  /etc/letsencrypt/live/other.example.com/fullchain.pem (success)
EOF
    } > "$1"
}

# write_certbot_dryrun_fail FILE [with-ok-cert]
write_certbot_dryrun_fail() {
    {
        if [[ "${2:-}" == with-ok-cert ]]; then
            cat <<'EOF'
Processing /etc/letsencrypt/renewal/example.com.conf
Cert not due for renewal, but simulating renewal for dry run
EOF
        fi
        cat <<'EOF'
Processing /etc/letsencrypt/renewal/broken.example.com.conf
Failed to renew certificate broken.example.com
The following simulated renewals failed:
  /etc/letsencrypt/live/broken.example.com/fullchain.pem (failure)
EOF
    } > "$1"
}
