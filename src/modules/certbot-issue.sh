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

# Hard rule: Certbot only fetches certificates (certonly) or simulates
# renewal (exactly `renew --dry-run --no-random-sleep-on-renew`,
# read-only diagnosis via
# --check-renewal). It must never edit Nginx configuration — only this
# tool renders and edits VHost configurations. Never run Certbot with
# the nginx installer or any Certbot mode that installs into Nginx.
# This is the single place that decides which Certbot invocations are
# allowed; every call site checks its arguments here before invoking
# certbot. That renewal diagnosis may only be constructed by
# certbot_check_renewal; certbot_request_certificate builds certonly
# commands and nothing else.
certbot_assert_allowed_args() {
    local -a args=("$@")
    # Exact allowlist: only the argument shapes this tool constructs.
    # Any other flag (installer/authenticator/hooks in separate or
    # --flag=value form, short -a/-i, unknown flags) is refused, so
    # Certbot can never edit Nginx configuration.
    if [[ "${#args[@]}" -eq 3 && "${args[0]}" == renew && "${args[1]}" == --dry-run && "${args[2]}" == --no-random-sleep-on-renew ]]; then
        return 0
    fi
    [[ "${args[0]:-}" == certonly ]] || {
        ui_error "Refusing to run Certbot with unsupported arguments."
        return 1
    }
    local i arg value
    for ((i=1; i<${#args[@]}; i++)); do
        arg="${args[i]}"
        case "$arg" in
            --non-interactive|--agree-tos) ;;
            --email|--cert-name|-d)
                i=$((i+1)); [[ $i -lt ${#args[@]} && "${args[i]}" != -* ]] || return 1 ;;
            --authenticator)
                i=$((i+1)); value="${args[i]:-}"
                [[ "$value" == webroot || "$value" == dns-cloudflare ]] || {
                    ui_error "Refusing to run Certbot with unsupported arguments."
                    return 1
                } ;;
            --webroot-path|--dns-cloudflare-credentials)
                i=$((i+1)); [[ $i -lt ${#args[@]} ]] || return 1
                validate_absolute_path "${args[i]}" || return 1 ;;
            --dns-cloudflare-propagation-seconds)
                i=$((i+1)); [[ "${args[i]:-}" =~ ^[0-9]+$ ]] || return 1 ;;
            *)
                ui_error "Refusing to run Certbot with unsupported arguments."
                return 1 ;;
        esac
    done
}

# Resolves the HTTP-01 webroot for a domain. CERTBOT_WEBROOT overrides
# it (read per invocation so one command can use a different webroot
# without re-sourcing configuration); otherwise the shared webroot
# (node1 standard: /var/www/letsencrypt/) is used. There is no config
# file value for the webroot: the manager reads no general config file,
# only the Cloudflare token file, so the environment override is the
# only override besides the default.
certbot_webroot_for_domain() {
    local webroot="${CERTBOT_WEBROOT:-$DEFAULT_CERTBOT_WEBROOT}"
    validate_absolute_path "$webroot" || {
        ui_error "Invalid CERTBOT_WEBROOT: ${webroot}"
        return 1
    }
    printf '%s' "$webroot"
}

# Creates the shared HTTP-01 webroot when it is the effective webroot
# (no CERTBOT_WEBROOT override). Best effort only: the caller still
# fails loudly when the directory does not exist afterwards.
certbot_ensure_shared_webroot() {
    [[ -n "${CERTBOT_WEBROOT:-}" ]] && return 0
    # The challenge files must be readable by the web server user, so
    # the webroot (and any parent created for it) is forced to 0755
    # even under a restrictive umask; an existing webroot with a
    # restrictive mode is corrected for the same reason.
    ensure_web_readable_dir "$DEFAULT_CERTBOT_WEBROOT" 2>/dev/null || {
        ui_warning "Could not create the shared HTTP-01 webroot: ${DEFAULT_CERTBOT_WEBROOT}"
        return 1
    }
}

certbot_request_certificate() {
    local domain="$1" method="$2" email="$3" wildcard="${4:-false}"
    local -a certbot_args domain_args
    local webroot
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
            # The webroot is the shared directory (node1 standard) or
            # the CERTBOT_WEBROOT override. The document root is no
            # longer the default: one shared directory answers the
            # challenge for every domain, and per-VHost document roots
            # (Laravel: htmldocs/public) stay out of the challenge path.
            webroot="$(certbot_webroot_for_domain)" || {
                ui_error "HTTP-01 requires a configured webroot."
                return 1
            }
            certbot_ensure_shared_webroot || true
            [[ -d "$webroot" ]] || {
                ui_error "HTTP-01 webroot directory does not exist: ${webroot}"
                return 1
            }
            [[ -L "${DEFAULT_NGINX_ENABLED}/${domain}.conf" ]] || {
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
    # Hard rule: Certbot only fetches certificates (certonly). It must
    # never edit Nginx configuration — only this tool renders and edits
    # VHost configurations. Never run Certbot with the nginx installer
    # or any Certbot mode that installs into Nginx.
    certbot_assert_allowed_args "${certbot_args[@]}" || return 1
    certbot "${certbot_args[@]}" || { ui_error "Certificate request failed; Nginx configuration was not changed."; return 1; }
    ui_success "Certificate request completed for ${domain}."
}
