#!/usr/bin/env bash

CERTBOT_LIVE_DIR="${CERTBOT_LIVE_DIR:-/etc/letsencrypt/live}"

# Resolves the certificate directory for a domain and prints it.
# Prefers the exact /etc/letsencrypt/live/<domain>/ directory when it
# holds a certificate (fullchain.pem + privkey.pem, both non-empty);
# otherwise falls back to the highest-numbered <domain>-NNNN/ suffix
# directory that does (Certbot creates those when the requested
# certificate name is already taken, e.g. mail.maralexno.de-0001).
# Fails when no usable directory exists.
certbot_certificate_dir() {
    local domain="$1" candidate
    local -a suffix_dirs=()
    if [[ -s "${CERTBOT_LIVE_DIR}/${domain}/fullchain.pem" && -s "${CERTBOT_LIVE_DIR}/${domain}/privkey.pem" ]]; then
        printf '%s' "${CERTBOT_LIVE_DIR}/${domain}"
        return 0
    fi
    for candidate in "${CERTBOT_LIVE_DIR}/${domain}"-[0-9][0-9][0-9][0-9]/; do
        [[ -d "$candidate" ]] || continue
        [[ -s "${candidate}fullchain.pem" && -s "${candidate}privkey.pem" ]] || continue
        suffix_dirs+=("${candidate%/}")
    done
    if [[ "${#suffix_dirs[@]}" -gt 0 ]]; then
        printf '%s' "${suffix_dirs[-1]}"
        return 0
    fi
    return 1
}

vhost_enable_ssl() {
    local domain="$1"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${domain}.conf"
    local certificate_dir='' certificate_file='' key_file=''
    local temp_config backup_config http_block https_block
    local config_mode config_owner config_group
    local type docroot access_log error_log php_socket main_location redirect_location
    local upstream='' redirect_target='' acme_webroot=''
    local -a placeholders

    require_root || return 1
    validate_domain "$domain" || { ui_error "Invalid domain name."; return 1; }
    require_command flock || return 1
    [[ -f "$config_file" && ! -L "$config_file" ]] || {
        ui_error "Managed VHost configuration not found or is not a regular file."
        return 1
    }
    [[ -L "$enabled_link" && "$(readlink -f -- "$enabled_link")" == "$(readlink -f -- "$config_file")" ]] || {
        ui_error "The VHost must be enabled before HTTPS can be configured."
        return 1
    }
    # The certificate directory is resolved here (exact name preferred,
    # highest -NNNN suffix otherwise), so the rendered ssl_certificate
    # lines point at the directory actually found. When no usable
    # directory exists, the exact path is kept for the error below.
    certificate_dir="$(certbot_certificate_dir "$domain")" || certificate_dir="${CERTBOT_LIVE_DIR}/${domain}"
    certificate_file="${certificate_dir}/fullchain.pem"
    key_file="${certificate_dir}/privkey.pem"
    [[ -s "$certificate_file" && -s "$key_file" ]] || {
        ui_error "A valid Certbot certificate and private key were not found for ${domain}."
        return 1
    }
    if grep -q 'BEGIN NVM MANAGED TLS' "$config_file"; then
        ui_error "HTTPS is already configured for ${domain}."
        return 1
    fi
    # A configuration Certbot has edited is not a product of this tool's
    # stubs. Refuse it unchanged: only this tool edits VHost
    # configurations, Certbot only fetches certificates (certonly).
    # Remove the Certbot-managed lines, or recreate the VHost, then retry.
    if grep -q 'managed by Certbot' "$config_file"; then
        ui_error "This configuration contains Certbot-managed content ('managed by Certbot'). Certbot must never edit VHost configurations. Remove the Certbot-managed lines (or recreate the VHost) and run --enable-ssl again."
        return 1
    fi

    type="$(vhost_type_from_config "$config_file")" || {
        ui_error "Cannot determine the VHost type: the configuration has no '# NVM type:' marker (created before the stub rework). Recreate the VHost to enable HTTPS."
        return 1
    }
    case "$type" in
        static|php|laravel|proxy|node|redirect) ;;
        *)
            ui_error "Unsupported VHost type: ${type}."
            return 1
            ;;
    esac

    # The existing config is the source of the placeholder values; it is
    # never edited, only re-rendered from the stubs.
    docroot="$(config_directive_value "$config_file" root)" || {
        ui_error "Cannot determine the document root from ${config_file}."
        return 1
    }
    access_log="$(config_directive_value "$config_file" access_log)" || {
        ui_error "Cannot determine the access log from ${config_file}."
        return 1
    }
    error_log="$(config_directive_value "$config_file" error_log)" || {
        ui_error "Cannot determine the error log from ${config_file}."
        return 1
    }
    php_socket="$(config_directive_value "$config_file" fastcgi_pass)" || php_socket=''
    if [[ -n "$php_socket" && "$php_socket" != unix:* ]]; then
        ui_error "Cannot determine the PHP-FPM socket from ${config_file}."
        return 1
    fi
    php_socket="${php_socket#unix:}"

    # Proxy/node upstreams and redirect targets are read back from the
    # existing config and validated, like every other placeholder value.
    if [[ "$type" == proxy || "$type" == node ]]; then
        upstream="$(config_directive_value "$config_file" proxy_pass)" || {
            ui_error "Cannot determine the upstream from ${config_file}."
            return 1
        }
        upstream="${upstream#http://}"
        validate_upstream "$upstream" || {
            ui_error "Cannot determine a valid upstream from ${config_file}."
            return 1
        }
    fi
    if [[ "$type" == redirect ]]; then
        redirect_target="$(grep -m1 -E '^[[:space:]]*location / \{ return 301 [^;]+; \}' "$config_file" | sed -E 's/^[[:space:]]*location \/ \{ return 301 //; s/; \}$//')"
        [[ -n "$redirect_target" ]] || {
            ui_error "Cannot determine the redirect target from ${config_file}."
            return 1
        }
        validate_redirect_target "$redirect_target" || {
            ui_error "Cannot determine a valid redirect target from ${config_file}."
            return 1
        }
    fi
    acme_webroot="$(config_acme_webroot "$config_file")" || {
        ui_error "Cannot determine the ACME webroot from ${config_file}."
        return 1
    }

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

    local -A opt_values
    vhost_read_placeholders opt_values "$config_file" "$domain" || {
        rm -f -- "$temp_config" "$backup_config"
        ui_error "Cannot read options from ${config_file}."
        return 1
    }
    local forwarded_for_mode="${opt_values[FORWARDED_FOR]}"
    local access_log_mode="${opt_values[ACCESS_LOG_MODE]}"
    local error_log_mode="${opt_values[ERROR_LOG_MODE]:-on}"
    local local_paths="${opt_values[LOCAL_PATHS]:-}"
    local allow_rules="${opt_values[ALLOW_RULES]:-}"
    local intercept_errors="${opt_values[INTERCEPT_ERRORS]:-on}"
    local max_body_size="${opt_values[MAX_BODY_SIZE]:-0}"
    local proxy_timeout="${opt_values[PROXY_TIMEOUT]:-3600}"
    local websockets="${opt_values[WEBSOCKETS]:-yes}"
    [[ "$access_log_mode" == off ]] && access_log=off
    [[ "$error_log_mode" == off ]] && error_log=off
    placeholders=(
        "DOMAIN=${domain}"
        "WEB_ROOT=${docroot}"
        "ACCESS_LOG=${access_log}"
        "ERROR_LOG=${error_log}"
        "ACME_WEBROOT=${acme_webroot}"
        "PHP_FPM_SOCKET=${php_socket}"
        "UPSTREAM=${upstream}"
        "REDIRECT_TARGET=${redirect_target}"
        "SSL_CERTIFICATE=${certificate_file}"
        "SSL_CERTIFICATE_KEY=${key_file}"
    )

    http_block="$(mktemp "${DEFAULT_NGINX_AVAILABLE}/.${domain}.http.XXXXXX")" || {
        rm -f -- "$temp_config" "$backup_config"
        return 1
    }
    https_block="$(mktemp "${DEFAULT_NGINX_AVAILABLE}/.${domain}.https.XXXXXX")" || {
        rm -f -- "$temp_config" "$backup_config" "$http_block"
        return 1
    }

    # HTTP block: the same HTTP stub, but the `location /` block redirects
    # to HTTPS instead of serving content.
    redirect_location="$(stub_render "$(vhost_https_redirect_location_path)" "${placeholders[@]}")" || {
        rm -f -- "$temp_config" "$backup_config" "$http_block" "$https_block"
        return 1
    }
    if ! stub_render "$(vhost_template_path "$type")" "${placeholders[@]}" "MAIN_LOCATION=${redirect_location}" > "$http_block"; then
        rm -f -- "$temp_config" "$backup_config" "$http_block" "$https_block"
        ui_error "Could not render the HTTP block from the stub."
        return 1
    fi

    # HTTPS block: the type's HTTPS stub with the serving `location /` block.
    main_location="$(stub_render "$(vhost_location_template_path "$type")" "${placeholders[@]}")" || {
        rm -f -- "$temp_config" "$backup_config" "$http_block" "$https_block"
        return 1
    }
    main_location="$(vhost_apply_proxy_options "$main_location" "$upstream" "$forwarded_for_mode" "$websockets" "$intercept_errors" "$max_body_size" "$proxy_timeout" "$local_paths" "$allow_rules")"
    if ! stub_render "$(vhost_https_template_path "$type")" "${placeholders[@]}" "MAIN_LOCATION=${main_location}" > "$https_block"; then
        rm -f -- "$temp_config" "$backup_config" "$http_block" "$https_block"
        ui_error "Could not render the HTTPS block from the stub."
        return 1
    fi

    if ! grep -Fq 'return 301 https://$host$request_uri;' "$http_block" ||
       ! grep -q 'listen 443 ssl;' "$https_block" ||
       ! grep -q 'http2 on;' "$https_block" ||
       ! grep -q 'ssl_certificate_key' "$https_block" ||
       ! grep -Fq 'include /etc/nginx/snippets/global-error-location.conf;' "$https_block"; then
        rm -f -- "$temp_config" "$backup_config" "$http_block" "$https_block"
        ui_error "Could not generate the HTTPS server block safely."
        return 1
    fi

    local parent_marker
    parent_marker="$(grep -m1 -E '^# NVM parent: [A-Za-z0-9.-]+$' "$config_file" || true)"
    {
        printf '# NVM type: %s\n' "$type"
        [[ -z "$parent_marker" ]] || printf '%s\n' "$parent_marker"
        vhost_print_option_markers "$access_log_mode" "$forwarded_for_mode" "$local_paths" "$intercept_errors" "$allow_rules" "$max_body_size" "$websockets" "$proxy_timeout" "$error_log_mode"
        cat "$http_block"
        printf '\n# BEGIN NVM MANAGED HTTPS SERVER\n'
        cat "$https_block"
        printf '\n# END NVM MANAGED HTTPS SERVER\n'
    } > "$temp_config" || {
        rm -f -- "$temp_config" "$backup_config" "$http_block" "$https_block"
        return 1
    }
    rm -f -- "$http_block" "$https_block"
    chown "$config_owner:$config_group" "$temp_config"
    chmod "$config_mode" "$temp_config"

    if ! mv -- "$temp_config" "$config_file"; then
        rm -f -- "$temp_config" "$backup_config"
        return 1
    fi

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
