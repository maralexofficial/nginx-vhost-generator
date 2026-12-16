#!/usr/bin/env bash

# Deleting managed VHosts. --delete disables the VHost, backs up the
# config and the site directory, then removes both after confirmation.
# Unmanaged configurations are refused and must be removed manually.

# Deletes a managed VHost after confirmation: disables it, backs up
# the config and the site directory, then removes both. The site
# directory must live under the web root and must not be a symlink.
# Unmanaged configurations are refused — remove them manually.
# Usage: vhost_delete DOMAIN [--yes]
vhost_delete() {
    local domain='' yes=false arg
    local -a positionals=()
    for arg in "$@"; do
        case "$arg" in
            --yes) yes=true ;;
            --*) ui_error "Unknown option for --delete: ${arg}"; return 2 ;;
            *) positionals+=("$arg") ;;
        esac
    done
    [[ "${#positionals[@]}" -le 1 ]] || { ui_error "Only one domain for --delete."; return 2; }
    domain="${positionals[0]:-}"
    [[ -n "$domain" ]] || { ui_error "--delete requires a domain."; return 2; }

    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${domain}.conf"
    local -A values
    local site_dir backup_dir was_enabled=false
    require_root || return 1
    validate_domain "$domain" || { ui_error "Invalid domain name: ${domain}"; return 1; }
    [[ -f "$config_file" && ! -L "$config_file" ]] || {
        ui_error "VHost configuration not found: ${config_file}"
        return 1
    }
    vhost_type_from_config "$config_file" >/dev/null 2>&1 || {
        ui_error "Configuration ${config_file} was not created by this tool (no '# NVM type:' marker). Refusing to delete an unmanaged VHost; remove it manually."
        return 1
    }
    vhost_read_placeholders values "$config_file" "$domain" || {
        ui_error "Cannot read ${config_file}."
        return 1
    }
    local config_only=false
    if [[ -n "${values[PARENT]}" ]]; then
        # Nested subdomain layout: only the exact nested site dir may
        # be removed, never the parent site or siblings.
        site_dir="$(vhost_site_dir_for "$domain" "${values[PARENT]}")" || {
            ui_error "Invalid '# NVM parent:' marker in ${config_file}."
            return 1
        }
        case "${values[DOCROOT]}" in
            "$site_dir"|"$site_dir"/*) ;;
            *) config_only=true ;;
        esac
    elif [[ -n "${values[DOCROOT]}" ]]; then
        site_dir="$(vhost_site_dir_from_root "${values[DOCROOT]}")"
        # Non-standard root (not .../htmldocs[/public] and not the
        # standard site dir): never guess a directory to delete.
        case "${values[DOCROOT]}" in
            */htmldocs|*/htmldocs/public) ;;
            "${DEFAULT_WEB_ROOT}/$(vhost_site_dir_name "$domain")") ;;
            *) config_only=true ;;
        esac
    else
        site_dir="${DEFAULT_WEB_ROOT}/$(vhost_site_dir_name "$domain")"
    fi
    case "$site_dir" in
        "${DEFAULT_WEB_ROOT}"/*) ;;
        *) ui_error "Refusing to delete: the site directory ${site_dir} is outside the web root."; return 1 ;;
    esac
    [[ "$site_dir" != "$DEFAULT_WEB_ROOT" ]] || {
        ui_error "Refusing to delete the web root itself."
        return 1
    }
    if [[ -e "$site_dir" && -L "$site_dir" ]]; then
        ui_error "Refusing to delete: the site directory is a symlink: ${site_dir}"
        return 1
    fi
    if [[ -L "$enabled_link" && "$(readlink -f -- "$enabled_link")" == "$(readlink -f -- "$config_file")" ]]; then
        was_enabled=true
    fi

    ui_info "Delete plan for ${domain} (type ${values[TYPE]}):"
    ui_info "  Configuration: ${config_file}"
    if [[ "$config_only" == true ]]; then
        ui_info "  Site directory: ${site_dir} (kept: non-standard document root, only the configuration is removed)"
    else
        ui_info "  Site directory: ${site_dir}"
    fi
    ui_info "  State: $([[ "$was_enabled" == true ]] && printf 'enabled' || printf 'disabled')"
    ui_info "  A backup of the config and the site directory is created first."
    if [[ "$yes" != true ]]; then
        ui_confirm "Delete VHost ${domain} (configuration and site directory)?" || {
            ui_info "Delete of ${domain} cancelled."
            return 1
        }
    fi

    backup_dir="$(vhost_backup_dir "$domain")" || return 1
    vhost_backup_config "$domain" "$backup_dir" || return 1
    [[ "$config_only" == true ]] || vhost_backup_site "$site_dir" "$backup_dir" || return 1
    ui_info "Backup: ${backup_dir}"

    if [[ "$was_enabled" == true ]] && ! vhost_disable "$domain"; then
        ui_error "Could not disable ${domain}; nothing was deleted."
        return 1
    fi
    rm -f -- "$config_file" || {
        ui_error "Unable to remove ${config_file}."
        return 1
    }
    if [[ "$config_only" != true && -d "$site_dir" ]]; then
        rm -rf -- "$site_dir" || {
            ui_error "Unable to remove ${site_dir}. The configuration was already removed; restore it from ${backup_dir} if needed."
            return 1
        }
    fi
    if ! nginx_test; then
        ui_error "Nginx rejected the configuration after deletion. Restoring from ${backup_dir}."
        cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
        if [[ -f "${backup_dir}/site.tar.gz" ]]; then
            tar -xzf "${backup_dir}/site.tar.gz" -C "$(dirname -- "$site_dir")" || true
        fi
        if [[ "$was_enabled" == true ]]; then
            ln -sf -- "$config_file" "$enabled_link"
        fi
        nginx_test >/dev/null 2>&1 && nginx_reload >/dev/null 2>&1 || true
        return 1
    fi
    if [[ "$was_enabled" == true ]] && ! nginx_reload; then
        ui_error "Nginx reload failed after deletion. Restoring from ${backup_dir}."
        cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
        if [[ -f "${backup_dir}/site.tar.gz" ]]; then
            tar -xzf "${backup_dir}/site.tar.gz" -C "$(dirname -- "$site_dir")" || true
        fi
        ln -sf -- "$config_file" "$enabled_link"
        nginx_test >/dev/null 2>&1 && nginx_reload >/dev/null 2>&1 || true
        return 1
    fi
    ui_success "Deleted VHost ${domain}. Backup: ${backup_dir}"
}
