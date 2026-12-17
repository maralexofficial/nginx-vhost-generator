#!/usr/bin/env bash

# Re-rendering managed VHosts from the stubs. --regenerate shows the
# diff first and replaces a config only after confirmation, with a
# backup of the previous config. Unchanged VHosts are reported as
# already up to date and are not touched.

# Re-renders one managed VHost from the stubs. Shows the diff first;
# replaces only after confirmation (unless YES is true). Reports
# "already up to date" when nothing changed.
# Usage: vhost_regenerate_one DOMAIN YES(true/false)
vhost_regenerate_one() {
    local domain="$1" yes="$2"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local -A values
    local candidate backup_dir
    [[ -f "$config_file" && ! -L "$config_file" ]] || {
        ui_error "Managed VHost configuration not found: ${config_file}"
        return 1
    }
    vhost_type_from_config "$config_file" >/dev/null 2>&1 || {
        ui_error "Configuration ${config_file} was not created by this tool (no '# NVM type:' marker). Use --adopt to take it over."
        return 1
    }
    vhost_read_placeholders values "$config_file" "$domain" || {
        ui_error "Cannot read ${config_file}."
        return 1
    }
    candidate="$(mktemp "${DEFAULT_NGINX_AVAILABLE}/.${domain}.regen.XXXXXX")" || return 1
    if ! vhost_render_full_config "$domain" "${values[TYPE]}" "${values[HAS_TLS]}" "$candidate" \
        "DOMAIN=${domain}" \
        "WEB_ROOT=${values[DOCROOT]}" \
        "ACCESS_LOG=$([[ "${values[ACCESS_LOG_MODE]}" == off ]] && printf off || printf '%s' "${values[ACCESS_LOG]}")" \
        "ERROR_LOG=$([[ "${values[ERROR_LOG_MODE]:-on}" == off ]] && printf off || printf '%s' "${values[ERROR_LOG]}")" \
        "ACME_WEBROOT=${values[ACME_WEBROOT]}" \
        "PHP_FPM_SOCKET=${values[PHP_FPM_SOCKET]}" \
        "UPSTREAM=${values[UPSTREAM]}" \
        "REDIRECT_TARGET=${values[REDIRECT_TARGET]}" \
        "SSL_CERTIFICATE=${values[SSL_CERTIFICATE]}" \
        "SSL_CERTIFICATE_KEY=${values[SSL_CERTIFICATE_KEY]}" \
        "PARENT_DOMAIN=${values[PARENT]}" \
        "ACCESS_LOG_MODE=${values[ACCESS_LOG_MODE]}" \
        "FORWARDED_FOR=${values[FORWARDED_FOR]}" \
        "LOCAL_PATHS=${values[LOCAL_PATHS]:-}" \
        "ERROR_LOG_MODE=${values[ERROR_LOG_MODE]:-on}" \
        "ALLOW_RULES=${values[ALLOW_RULES]:-}" \
        "INTERCEPT_ERRORS=${values[INTERCEPT_ERRORS]:-on}" \
        "MAX_BODY_SIZE=${values[MAX_BODY_SIZE]:-0}" \
        "PROXY_TIMEOUT=${values[PROXY_TIMEOUT]:-3600}" \
        "PROXY_CACHE=${values[PROXY_CACHE]:-on}" \
        "WEBSOCKETS=${values[WEBSOCKETS]:-yes}" \
        "WWW_MODE=${values[WWW_MODE]:-none}" "INDEX_FILES=${values[INDEX_FILES]:-}" \
        "ROOT_RETURN=${values[ROOT_RETURN]:-}" "AUTOINDEX=${values[AUTOINDEX]:-off}" \
        "CUSTOM_HEADERS=${values[CUSTOM_HEADERS]:-}" "CHARSET=${values[CHARSET]:-}" \
        "EXACT_LOCATIONS=${values[EXACT_LOCATIONS]:-}" "DENY_SENSITIVE=${values[DENY_SENSITIVE]:-off}" \
        "DENY_HIDDEN=${values[DENY_HIDDEN]:-}" "SERVER_TOKENS=${values[SERVER_TOKENS]:-on}" \
        "ERROR_PAGES=${values[ERROR_PAGES]:-}" "ERROR_ROOT=${values[ERROR_ROOT]:-}" "ERROR_SNIPPET=${values[ERROR_SNIPPET]:-on}"; then
        rm -f -- "$candidate"
        return 1
    fi
    if diff -q -- "$config_file" "$candidate" >/dev/null 2>&1; then
        rm -f -- "$candidate"
        ui_info "VHost ${domain} is already up to date."
        return 0
    fi
    ui_info "Changes for ${domain}:"
    diff -u --label "${config_file} (current)" --label "${config_file} (re-rendered)" -- "$config_file" "$candidate" || true
    if [[ "$yes" != true ]]; then
        ui_confirm "Replace the configuration of ${domain} with the re-rendered version?" || {
            rm -f -- "$candidate"
            ui_info "Regeneration of ${domain} cancelled."
            return 1
        }
    fi
    backup_dir="$(vhost_backup_dir "$domain")" || {
        rm -f -- "$candidate"
        return 1
    }
    vhost_backup_config "$domain" "$backup_dir" || {
        rm -f -- "$candidate"
        return 1
    }
    ui_info "Backup: ${backup_dir}/${domain}.conf"
    if ! vhost_replace_config "$domain" "$candidate" "${backup_dir}/${domain}.conf"; then
        return 1
    fi
    ui_success "Regenerated VHost ${domain}."
}

# Re-renders managed VHosts from the stubs; diff first, replace only
# after confirmation per VHost (or once with --yes).
# Usage: vhost_regenerate [DOMAIN|--all] [--yes]
vhost_regenerate() {
    local target='' yes=false arg
    local -a positionals=()
    for arg in "$@"; do
        case "$arg" in
            --yes) yes=true ;;
            --all) positionals+=(--all) ;;
            --*) ui_error "Unknown option for --regenerate: ${arg}"; return 2 ;;
            *) positionals+=("$arg") ;;
        esac
    done
    [[ "${#positionals[@]}" -le 1 ]] || { ui_error "Only one VHost or --all for --regenerate."; return 2; }
    target="${positionals[0]:-}"
    [[ -n "$target" ]] || { ui_error "--regenerate requires a domain or --all."; return 2; }
    require_root || return 1
    if [[ "$target" == --all ]]; then
        local config_file domain status=0 found=false
        for config_file in "${DEFAULT_NGINX_AVAILABLE}"/*.conf; do
            [[ -e "$config_file" ]] || continue
            domain="$(basename -- "$config_file" .conf)"
            if ! validate_domain "$domain"; then
                ui_warning "Skipping config with invalid domain in file name: ${config_file}"
                status=1
                continue
            fi
            [[ -f "$config_file" && ! -L "$config_file" ]] || continue
            vhost_type_from_config "$config_file" >/dev/null 2>&1 || continue
            found=true
            vhost_regenerate_one "$domain" "$yes" || status=1
        done
        [[ "$found" == true ]] || ui_info "No managed VHosts found."
        return "$status"
    fi
    validate_domain "$target" || { ui_error "Invalid domain name: ${target}"; return 1; }
    vhost_regenerate_one "$target" "$yes"
}
