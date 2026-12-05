#!/usr/bin/env bash

CERTBOT_CONFIG_DIR="${CERTBOT_CONFIG_DIR:-/etc/nginx-vhost-generator}"
CERTBOT_ENV_FILE="${CERTBOT_ENV_FILE:-${CERTBOT_CONFIG_DIR}/.env}"
CERTBOT_CREDENTIALS_FILE="${CERTBOT_CREDENTIALS_FILE:-${CERTBOT_CONFIG_DIR}/cloudflare.ini}"

certbot_load_cloudflare_token() {
    local line key value found=false
    CLOUDFLARE_API_TOKEN=''
    [[ -f "$CERTBOT_ENV_FILE" && ! -L "$CERTBOT_ENV_FILE" ]] || {
        ui_error "Cloudflare credentials file is missing or is not a regular file."
        return 1
    }
    [[ "$(stat -c '%u' "$CERTBOT_ENV_FILE" 2>/dev/null)" == 0 &&
       "$(stat -c '%a' "$CERTBOT_ENV_FILE" 2>/dev/null)" == 600 ]] || {
        ui_error "Cloudflare credentials file must be owned by root and have mode 0600."
        return 1
    }
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[[:space:]]*# || -z "$line" ]] && continue
        [[ "$line" == *=* ]] || { ui_error "Invalid entry in credentials file."; return 1; }
        key="$(trim_whitespace "${line%%=*}")"
        value="$(trim_whitespace "${line#*=}")"
        [[ "$key" == CLOUDFLARE_API_TOKEN && "$found" == false ]] || {
            ui_error "Unsupported or duplicate key in credentials file."
            return 1
        }
        [[ -n "$value" && "$value" != *[[:space:]]* && "$value" != *\"* && "$value" != *"'"* ]] || {
            ui_error "Cloudflare API token is empty or contains unsupported characters."
            return 1
        }
        CLOUDFLARE_API_TOKEN="$value"
        found=true
    done < "$CERTBOT_ENV_FILE"
    [[ "$found" == true ]] || { ui_error "CLOUDFLARE_API_TOKEN is not configured."; return 1; }
}

certbot_prepare_cloudflare_credentials() {
    local token="$1" temp_file
    install -d -o root -g root -m 0700 "$CERTBOT_CONFIG_DIR" || return 1
    temp_file="$(mktemp "${CERTBOT_CONFIG_DIR}/.cloudflare.XXXXXX")" || return 1
    chmod 0600 "$temp_file"
    if ! printf 'dns_cloudflare_api_token = %s\n' "$token" > "$temp_file" ||
       ! mv -f -- "$temp_file" "$CERTBOT_CREDENTIALS_FILE"; then
        rm -f -- "$temp_file"
        return 1
    fi
    chown root:root "$CERTBOT_CREDENTIALS_FILE" && chmod 0600 "$CERTBOT_CREDENTIALS_FILE"
}

certbot_install_cloudflare_plugin() {
    require_root || return 1
    require_command apt-get || return 1
    if ! dpkg-query -W -f='${Status}' python3-certbot-dns-cloudflare 2>/dev/null | grep -q 'install ok installed'; then
        ui_info "Installing the Certbot Cloudflare DNS plugin from APT..."
        apt-get update && apt-get install --yes python3-certbot-dns-cloudflare || return 1
    fi
    certbot plugins 2>/dev/null | grep -q 'dns-cloudflare' || {
        ui_error "The Cloudflare DNS plugin is not available to the active Certbot installation."
        return 1
    }
}

certbot_request_certificate() {
    local domain="$1" method="$2" email="$3" wildcard="${4:-false}"
    local webroot="${DEFAULT_WEB_ROOT}/${domain}/htmldocs"
    local -a certbot_args domain_args
    require_root || return 1
    require_command certbot || return 1
    validate_domain "$domain" || { ui_error "Invalid certificate domain."; return 1; }
    [[ "$email" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] || {
        ui_error "A valid email address is required."
        return 1
    }
    [[ "$wildcard" == false || "$wildcard" == true ]] || return 2
    domain_args=(-d "$domain")
    if [[ "$wildcard" == true ]]; then
        [[ "$method" == cloudflare ]] || { ui_error "Wildcard certificates require DNS-01."; return 1; }
        domain_args+=(-d "*.${domain}")
    fi
    certbot_args=(certonly --non-interactive --agree-tos --email "$email" --cert-name "$domain")
    case "$method" in
        http)
            [[ "$wildcard" == false ]] || return 1
            [[ -d "$webroot" && -L "${DEFAULT_NGINX_ENABLED}/${domain}.conf" ]] || {
                ui_error "HTTP-01 requires an existing enabled VHost."
                return 1
            }
            certbot_args+=(--authenticator webroot --webroot-path "$webroot" "${domain_args[@]}")
            ;;
        cloudflare)
            certbot_install_cloudflare_plugin || return 1
            certbot_load_cloudflare_token || return 1
            certbot_prepare_cloudflare_credentials "$CLOUDFLARE_API_TOKEN" || return 1
            unset CLOUDFLARE_API_TOKEN
            certbot_args+=(--authenticator dns-cloudflare --dns-cloudflare-credentials "$CERTBOT_CREDENTIALS_FILE" --dns-cloudflare-propagation-seconds 30 "${domain_args[@]}")
            ;;
        *) ui_error "Unsupported challenge method."; return 2 ;;
    esac
    ui_info "Requesting a Let's Encrypt certificate for ${domain} using ${method}."
    certbot "${certbot_args[@]}" || { ui_error "Certificate request failed; Nginx configuration was not changed."; return 1; }
    ui_success "Certificate request completed for ${domain}."
}
