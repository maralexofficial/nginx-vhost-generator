#!/usr/bin/env bash

command_exists() { command -v -- "$1" >/dev/null 2>&1; }
is_root() { [[ "${EUID}" -eq 0 ]]; }

require_command() {
    local command_name="$1"
    if ! command_exists "$command_name"; then
        ui_error "Required command not found: ${command_name}"
        return 1
    fi
}

trim_whitespace() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    printf '%s' "$value"
}

validate_domain() {
    local domain="$1" label
    [[ ${#domain} -le 253 ]] || return 1
    [[ "$domain" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || return 1
    [[ "$domain" == *.* ]] || return 1
    [[ "$domain" != *..* ]] || return 1
    local -a labels
    IFS='.' read -r -a labels <<< "$domain"
    for label in "${labels[@]}"; do
        [[ ${#label} -ge 1 && ${#label} -le 63 ]] || return 1
        [[ "$label" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]] || return 1
    done
}

require_root() {
    if ! is_root; then
        ui_error "This operation requires root privileges. Run with sudo."
        return 1
    fi
}

nginx_test() {
    require_command nginx || return 1
    nginx -t
}

nginx_reload() {
    if command_exists systemctl; then
        systemctl reload nginx
    else
        service nginx reload
    fi
}
