#!/usr/bin/env bash

CERTBOT_OS_RELEASE_FILE="${CERTBOT_OS_RELEASE_FILE:-/etc/os-release}"

certbot_is_available() {
    command_exists certbot || return 1
    certbot --version >/dev/null 2>&1
}

# Parses os-release as data (never sourced): prints the value of KEY
# with optional surrounding quotes stripped.
certbot_os_release_value() {
    local key="$1" line value
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in
            "$key="*)
                value="${line#*=}"
                value="${value%\"}"; value="${value#\"}"
                value="${value%\'}"; value="${value#\'}"
                printf '%s' "$value"
                return 0
                ;;
        esac
    done < "$CERTBOT_OS_RELEASE_FILE"
    return 1
}

certbot_is_supported_system() {
    [[ -r "$CERTBOT_OS_RELEASE_FILE" ]] || return 1
    [[ "$(certbot_os_release_value ID)" == debian \
        && "$(certbot_os_release_value VERSION_ID)" == 13 ]]
}

certbot_install() {
    require_root || return 1
    certbot_is_supported_system || {
        ui_error "Automatic Certbot installation is supported only on Debian 13."
        return 1
    }
    require_command apt-get || return 1

    ui_info "Refreshing APT package metadata..."
    apt-get update || {
        ui_error "APT package index update failed. Certbot was not installed."
        return 1
    }
    ui_info "Installing Certbot from the configured Debian package repositories..."
    apt-get install --yes certbot || {
        ui_error "Certbot installation failed."
        return 1
    }

    if certbot_is_available; then
        ui_success "Certbot is installed and responding: $(certbot --version 2>&1)"
        return 0
    fi

    ui_error "Certbot installation completed, but its executable or version check failed."
    return 1
}

certbot_startup_check() {
    local allow_prompt="${1:-false}" answer
    if certbot_is_available; then
        ui_status "Certbot" "OK"
        return 0
    fi

    ui_status "Certbot" "WARN"
    ui_warning "Certbot is not installed or is not responding. SSL features will remain unavailable."

    # Never prompt in scripts, redirected sessions, or command-oriented invocations.
    if [[ "$allow_prompt" != true || ! -t 0 || ! -t 1 ]]; then
        return 0
    fi

    if ! certbot_is_supported_system; then
        ui_warning "Optional automatic installation is currently supported only on Debian 13."
        return 0
    fi
    if ! is_root; then
        ui_info "Run the manager with sudo to install Certbot automatically."
        return 0
    fi

    printf '\n'
    read -r -p "Install Certbot now using APT? [y/N]: " answer || answer=''
    case "$answer" in
        y|Y|yes|YES)
            certbot_install || ui_warning "Continuing without SSL functionality."
            ;;
        *)
            ui_info "Certbot installation skipped. You can install it later from the system package repositories."
            ;;
    esac
    return 0
}
