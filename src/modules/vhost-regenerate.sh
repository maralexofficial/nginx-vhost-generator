#!/usr/bin/env bash

# Re-rendering managed VHosts from the stubs, optionally changing
# marker-persisted options. Diff first, backup, confirmation.
# See docs/OPTIONS.md.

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
    local based_on
    vhost_stub_resolve "${values[TYPE]}" || return 1
    based_on="$STUB_BASED_ON"
    vhost_validate_given_option_types "$based_on" || return 2
    vhost_merge_options
    candidate="$(mktemp "${DEFAULT_NGINX_AVAILABLE}/.${domain}.regen.XXXXXX")" || return 1
    local -a placeholders=(
        "DOMAIN=${domain}" "WEB_ROOT=${values[DOCROOT]}"
        "ACCESS_LOG=$([[ "$access_log_mode" == off ]] && printf off || printf '%s' "${values[ACCESS_LOG]}")"
        "ERROR_LOG=$([[ "$error_log_mode" == off ]] && printf off || printf '%s' "${values[ERROR_LOG]}")"
        "ACME_WEBROOT=${values[ACME_WEBROOT]}"
        "PHP_FPM_SOCKET=${values[PHP_FPM_SOCKET]}"
        "UPSTREAM=${values[UPSTREAM]}"
        "REDIRECT_TARGET=${values[REDIRECT_TARGET]}"
        "SSL_CERTIFICATE=${values[SSL_CERTIFICATE]}"
        "SSL_CERTIFICATE_KEY=${values[SSL_CERTIFICATE_KEY]}"
        "PARENT_DOMAIN=${values[PARENT]}"
    )
    vhost_option_placeholders placeholders
    if ! vhost_render_full_config "$domain" "${values[TYPE]}" "${values[HAS_TLS]}" "$candidate" "${placeholders[@]}"; then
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

# Re-renders managed VHosts; option flags change one VHost only.
# Usage: vhost_regenerate [DOMAIN|--all] [--yes] [OPTION ...]
vhost_regenerate() {
    local target='' yes=false arg rc=0 options_given=false
    local access_log_mode error_log_mode forwarded_for local_paths allow_rules
    local intercept_errors max_body_size proxy_timeout websockets
    local local_paths_given allow_rules_given proxy_cache_mode proxy_cache_given
    local www_mode index_files root_return autoindex_mode custom_headers
    local charset_value exact_locations deny_sensitive deny_hidden
    local server_tokens_mode headers_given exact_given error_pages
    local error_root error_snippet error_pages_given
    local access_log_given error_log_given forwarded_for_given
    local intercept_errors_given max_body_size_given proxy_timeout_given
    local websockets_given www_mode_given index_given root_return_given
    local autoindex_given charset_given deny_sensitive_given
    local deny_hidden_given server_tokens_given error_root_given
    local error_snippet_given
    local -a positionals=()
    vhost_option_defaults
    while [[ $# -gt 0 ]]; do
        arg="$1"; shift
        case "$arg" in
            --yes) yes=true ;;
            --all) positionals+=(--all) ;;
            --*)
                rc=0; vhost_parse_option_arg "$arg" "${1:-}" || rc=$?
                case $rc in
                    0) options_given=true ;;
                    3)
                        [[ $# -ge 1 ]] || { ui_error "Missing value for ${arg}."; return 2; }
                        shift; options_given=true ;;
                    2) return 2 ;;
                    *) ui_error "Unknown option for --regenerate: ${arg}"; return 2 ;;
                esac ;;
            *) positionals+=("$arg") ;;
        esac
    done
    [[ "${#positionals[@]}" -le 1 ]] || { ui_error "Only one VHost or --all for --regenerate."; return 2; }
    target="${positionals[0]:-}"
    [[ -n "$target" ]] || { ui_error "--regenerate requires a domain or --all."; return 2; }
    if [[ "$target" == --all && "$options_given" == true ]]; then
        ui_error "--all cannot be combined with option flags; change options per VHost: --regenerate DOMAIN [OPTION ...]"
        return 2
    fi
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
