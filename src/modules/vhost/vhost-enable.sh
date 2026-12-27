#!/usr/bin/env bash

vhost_enable() {
    local domain="$1" config_file="${DEFAULT_NGINX_AVAILABLE}/${1}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${1}.conf"
    require_root || return 1
    validate_domain "$domain" || { ui_error "Invalid domain name: ${domain}"; return 1; }
    [[ -f "$config_file" && ! -L "$config_file" ]] || { ui_error "Available VHost configuration not found: ${config_file}"; return 1; }
    [[ ! -e "$enabled_link" && ! -L "$enabled_link" ]] || { ui_error "VHost is already enabled or the target path exists: ${enabled_link}"; return 1; }
    ln -s -- "$config_file" "$enabled_link" || { ui_error "Unable to enable VHost: ${domain}"; return 1; }
    if ! nginx_test; then
        rm -f -- "$enabled_link"
        ui_error "Nginx configuration test failed. Enable operation rolled back."
        return 1
    fi
    if ! nginx_reload; then
        rm -f -- "$enabled_link"
        nginx_test >/dev/null 2>&1 || true
        ui_error "Nginx reload failed. Enable operation rolled back."
        return 1
    fi
    ui_success "Enabled VHost: ${domain}"
}
