#!/usr/bin/env bash

vhost_disable() {
    local domain="$1" enabled_link="${DEFAULT_NGINX_ENABLED}/${1}.conf"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${1}.conf"
    require_root || return 1
    validate_domain "$domain" || { ui_error "Invalid domain name: ${domain}"; return 1; }
    [[ -L "$enabled_link" ]] || { ui_error "Enabled VHost symlink not found: ${enabled_link}"; return 1; }
    [[ "$(readlink -f -- "$enabled_link")" == "$(readlink -f -- "$config_file")" ]] || {
        ui_error "Refusing to remove a symlink that does not target this VHost configuration."
        return 1
    }
    rm -- "$enabled_link" || { ui_error "Unable to disable VHost: ${domain}"; return 1; }
    if ! nginx_test; then
        ln -s -- "$config_file" "$enabled_link"
        ui_error "Nginx configuration test failed. Disable operation rolled back."
        return 1
    fi
    if ! nginx_reload; then
        ln -s -- "$config_file" "$enabled_link"
        nginx_test >/dev/null 2>&1 || true
        ui_error "Nginx reload failed. Disable operation rolled back."
        return 1
    fi
    ui_success "Disabled VHost: ${domain}"
}
