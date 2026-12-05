#!/usr/bin/env bash

CERTBOT_LIVE_DIR="${CERTBOT_LIVE_DIR:-/etc/letsencrypt/live}"

vhost_enable_ssl() {
    local domain="$1"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${domain}.conf"
    local certificate_dir="${CERTBOT_LIVE_DIR}/${domain}"
    local certificate_file="${certificate_dir}/fullchain.pem"
    local key_file="${certificate_dir}/privkey.pem"
    local temp_config backup_config tls_block
    local config_mode config_owner config_group

    require_root || return 1
    validate_domain "$domain" || { ui_error "Invalid domain name."; return 1; }
    require_command perl || return 1
    require_command flock || return 1
    [[ -f "$config_file" && ! -L "$config_file" ]] || {
        ui_error "Managed VHost configuration not found or is not a regular file."
        return 1
    }
    [[ -L "$enabled_link" && "$(readlink -f -- "$enabled_link")" == "$(readlink -f -- "$config_file")" ]] || {
        ui_error "The VHost must be enabled before HTTPS can be configured."
        return 1
    }
    [[ -s "$certificate_file" && -s "$key_file" ]] || {
        ui_error "A valid Certbot certificate and private key were not found for ${domain}."
        return 1
    }
    if grep -q 'BEGIN NVM MANAGED TLS' "$config_file"; then
        ui_error "HTTPS is already configured for ${domain}."
        return 1
    fi

    exec 9>"${config_file}.lock"
    flock -n 9 || { ui_error "Another operation is modifying this VHost."; return 1; }

    config_mode="$(stat -c '%a' "$config_file")"
    config_owner="$(stat -c '%u' "$config_file")"
    config_group="$(stat -c '%g' "$config_file")"
    temp_config="$(mktemp "${DEFAULT_NGINX_AVAILABLE}/.${domain}.tls.XXXXXX")" || return 1
    backup_config="$(mktemp "${DEFAULT_NGINX_AVAILABLE}/.${domain}.backup.XXXXXX")" || {
        rm -f -- "$temp_config"
        return 1
    }
    cp -p -- "$config_file" "$backup_config" || {
        rm -f -- "$temp_config" "$backup_config"
        return 1
    }

    if ! perl -0pe 's{location\s+/\s*\{.*?^\s*\}}{location / { return 301 https://\$host\$request_uri; }}ms' \
        "$config_file" > "$temp_config"; then
        rm -f -- "$temp_config" "$backup_config"
        return 1
    fi
    if ! grep -Fq 'return 301 https://$host$request_uri;' "$temp_config"; then
        rm -f -- "$temp_config" "$backup_config"
        ui_error "Could not safely identify the generated HTTP location block; no changes made."
        return 1
    fi

    tls_block="$(mktemp "${DEFAULT_NGINX_AVAILABLE}/.${domain}.https.XXXXXX")" || {
        rm -f -- "$temp_config" "$backup_config"
        return 1
    }
    if ! CERT_DOMAIN="$domain" CERTBOT_LIVE_DIR="$CERTBOT_LIVE_DIR" perl -0pe '
        s{^(\s*listen )80;}{${1}443 ssl;}m;
        s{^(\s*listen \[::\]:)80;}{${1}443 ssl;}m;
        s{^(\s*server_name [^;]+;\s*)}{
            $1 .
            "    # BEGIN NVM MANAGED TLS\n" .
            "    ssl_certificate $ENV{CERTBOT_LIVE_DIR}/$ENV{CERT_DOMAIN}/fullchain.pem;\n" .
            "    ssl_certificate_key $ENV{CERTBOT_LIVE_DIR}/$ENV{CERT_DOMAIN}/privkey.pem;\n" .
            "    ssl_protocols TLSv1.2 TLSv1.3;\n" .
            "    ssl_session_cache shared:NVM_TLS_CACHE:10m;\n" .
            "    ssl_session_timeout 1d;\n" .
            "    ssl_session_tickets off;\n" .
            "    # END NVM MANAGED TLS\n"
        }me;
    ' "$backup_config" > "$tls_block"; then
        rm -f -- "$temp_config" "$backup_config" "$tls_block"
        return 1
    fi

    if ! grep -q 'listen 443 ssl;' "$tls_block" ||
       ! grep -q 'listen \[::\]:443 ssl;' "$tls_block" ||
       ! grep -q 'ssl_certificate_key' "$tls_block"; then
        rm -f -- "$temp_config" "$backup_config" "$tls_block"
        ui_error "Could not generate the HTTPS server block safely."
        return 1
    fi

    {
        cat "$temp_config"
        printf '\n# BEGIN NVM MANAGED HTTPS SERVER\n'
        cat "$tls_block"
        printf '\n# END NVM MANAGED HTTPS SERVER\n'
    } > "${temp_config}.combined" || {
        rm -f -- "$temp_config" "$backup_config" "$tls_block" "${temp_config}.combined"
        return 1
    }
    mv -- "${temp_config}.combined" "$temp_config"
    chown "$config_owner:$config_group" "$temp_config"
    chmod "$config_mode" "$temp_config"

    if ! mv -- "$temp_config" "$config_file"; then
        rm -f -- "$temp_config" "$backup_config" "$tls_block"
        return 1
    fi
    rm -f -- "$tls_block"

    if ! nginx_test; then
        mv -- "$backup_config" "$config_file"
        nginx_test >/dev/null 2>&1 || true
        ui_error "Nginx rejected the HTTPS configuration. The original VHost was restored."
        return 1
    fi
    if ! nginx_reload; then
        mv -- "$backup_config" "$config_file"
        nginx_test >/dev/null 2>&1 && nginx_reload >/dev/null 2>&1 || true
        ui_error "Nginx reload failed. The original VHost was restored."
        return 1
    fi

    rm -f -- "$backup_config"
    ui_success "HTTPS enabled for ${domain}; HTTP requests are redirected to HTTPS."
    ui_info "TLS protocols: TLSv1.2 and TLSv1.3"
    ui_info "HTTP-01 challenge path remains accessible for certificate renewal."
}
