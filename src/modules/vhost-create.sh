#!/usr/bin/env bash

vhost_template_path() {
    case "$1" in
        static|php|laravel) printf '%s/src/templates/%s.conf' "$APP_ROOT" "$1" ;;
        *) ui_error "Unsupported VHost type: $1"; return 1 ;;
    esac
}

vhost_cleanup_new_site() {
    local site_dir="$1" docroot="$2" log_dir="$3" private_dir="$4"
    rm -f -- "${log_dir}/access.log" "${log_dir}/error.log"
    rmdir -- "$docroot" "$log_dir" "$private_dir" "$site_dir" 2>/dev/null || true
}

vhost_render_config() {
    local template="$1" domain="$2" web_root="$3" log_dir="$4" socket="$5"
    sed \
        -e "s|@@DOMAIN@@|${domain}|g" \
        -e "s|@@WEB_ROOT@@|${web_root}|g" \
        -e "s|@@ACCESS_LOG@@|${log_dir}/access.log|g" \
        -e "s|@@ERROR_LOG@@|${log_dir}/error.log|g" \
        -e "s|@@PHP_FPM_SOCKET@@|${socket}|g" \
        "$template"
}

vhost_create() {
    local domain="$1" type="$2" php_socket="${3:-}"
    local site_dir="${DEFAULT_WEB_ROOT}/${domain}"
    local docroot="${site_dir}/htmldocs" log_dir="${site_dir}/logs"
    local private_dir="${site_dir}/files"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${domain}.conf"
    local template temp_config

    require_root || return 1
    validate_domain "$domain" || { ui_error "Invalid domain name: ${domain}"; return 1; }
    template="$(vhost_template_path "$type")" || return 1
    [[ -f "$template" ]] || { ui_error "Template not found: ${template}"; return 1; }
    [[ ! -e "$site_dir" && ! -L "$site_dir" ]] || { ui_error "Web directory already exists: ${site_dir}"; return 1; }
    [[ ! -e "$config_file" && ! -L "$config_file" ]] || { ui_error "Nginx configuration already exists: ${config_file}"; return 1; }
    [[ ! -e "$enabled_link" && ! -L "$enabled_link" ]] || { ui_error "Enabled configuration already exists: ${enabled_link}"; return 1; }

    if [[ "$type" == php || "$type" == laravel ]]; then
        if [[ -z "$php_socket" ]]; then
            if [[ -n "$DEFAULT_PHP_FPM_SOCKET" ]]; then
                php_socket="$DEFAULT_PHP_FPM_SOCKET"
            else
                ui_error "PHP-FPM socket is required for ${type} VHosts."
                return 1
            fi
        fi
        [[ "$php_socket" =~ ^/[A-Za-z0-9_./-]+$ ]] || {
            ui_error "PHP-FPM socket must be an absolute path containing only safe path characters."
            return 1
        }
    fi

    mkdir -p -- "$DEFAULT_WEB_ROOT" "$DEFAULT_NGINX_AVAILABLE" "$DEFAULT_NGINX_ENABLED" || return 1
    [[ -d "$DEFAULT_WEB_ROOT" && ! -L "$DEFAULT_WEB_ROOT" ]] || { ui_error "Web root must be a real directory, not a symlink."; return 1; }
    [[ -d "$DEFAULT_NGINX_AVAILABLE" && ! -L "$DEFAULT_NGINX_AVAILABLE" ]] || { ui_error "Nginx sites-available must be a real directory, not a symlink."; return 1; }
    [[ -d "$DEFAULT_NGINX_ENABLED" && ! -L "$DEFAULT_NGINX_ENABLED" ]] || { ui_error "Nginx sites-enabled must be a real directory, not a symlink."; return 1; }

    if ! mkdir -m 0755 -- "$site_dir"; then
        ui_error "Unable to create web directory: ${site_dir}"
        return 1
    fi
    if ! mkdir -m 0755 -- "$docroot" "$log_dir" "$private_dir"; then
        ui_error "Unable to create the VHost directory structure."
        vhost_cleanup_new_site "$site_dir" "$docroot" "$log_dir" "$private_dir"
        return 1
    fi

    : > "${log_dir}/access.log"
    : > "${log_dir}/error.log"
    chmod 0640 "${log_dir}/access.log" "${log_dir}/error.log"
    chmod 0750 "$private_dir"

    if command_exists chown; then
        chown -R "${DEFAULT_WEB_OWNER}:${DEFAULT_WEB_GROUP}" "$site_dir" || {
            ui_error "Unable to set ownership on ${site_dir}"
            vhost_cleanup_new_site "$site_dir" "$docroot" "$log_dir" "$private_dir"
            return 1
        }
    fi

    if ! temp_config="$(mktemp "${DEFAULT_NGINX_AVAILABLE}/.${domain}.XXXXXX")"; then
        vhost_cleanup_new_site "$site_dir" "$docroot" "$log_dir" "$private_dir"
        return 1
    fi
    if ! vhost_render_config "$template" "$domain" "$docroot" "$log_dir" "$php_socket" > "$temp_config"; then
        rm -f -- "$temp_config"
        vhost_cleanup_new_site "$site_dir" "$docroot" "$log_dir" "$private_dir"
        return 1
    fi
    chmod 0644 "$temp_config"

    # A hard link makes the final config creation atomic and refuses to overwrite.
    if ! ln -- "$temp_config" "$config_file"; then
        rm -f -- "$temp_config"
        vhost_cleanup_new_site "$site_dir" "$docroot" "$log_dir" "$private_dir"
        ui_error "Configuration path appeared during creation; refusing to overwrite it."
        return 1
    fi
    rm -f -- "$temp_config"

    # Validate the new configuration while temporarily including it in Nginx.
    if ! ln -s -- "$config_file" "$enabled_link"; then
        rm -f -- "$config_file"
        vhost_cleanup_new_site "$site_dir" "$docroot" "$log_dir" "$private_dir"
        return 1
    fi
    if ! nginx_test; then
        rm -f -- "$enabled_link" "$config_file"
        vhost_cleanup_new_site "$site_dir" "$docroot" "$log_dir" "$private_dir"
        ui_error "Nginx rejected the generated configuration. Changes were rolled back."
        return 1
    fi
    rm -f -- "$enabled_link"

    ui_success "Created ${type} VHost for ${domain}."
    ui_info "Document root: ${docroot}"
    ui_info "Private files: ${private_dir} (not exposed by the generated configuration)"
    ui_info "Configuration: ${config_file} (created disabled)"
}
