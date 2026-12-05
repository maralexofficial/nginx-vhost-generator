#!/usr/bin/env bash

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=config.sh
source "${CORE_DIR}/config.sh"
# shellcheck source=helpers.sh
source "${CORE_DIR}/helpers.sh"
# shellcheck source=ui.sh
source "${CORE_DIR}/ui.sh"

app_init() {
    ui_init
}

app_print_help() {
    printf '%s\n' "${APP_NAME} ${APP_VERSION}" "" "${APP_DESCRIPTION}" "" \
        "Usage:" \
        "  nginx-vhost-generator [--help|--version]" "" \
        "Options:" \
        "  -h, --help       Show this help" \
        "  -V, --version    Show version"
}

app_show_dashboard() {
    ui_header
    ui_section "Core System"
    ui_status "Application bootstrap" "OK"
    ui_status "Configuration loader" "OK"
    ui_status "Terminal interface" "OK"
    ui_status "Module framework" "READY"
    ui_section "Management"
    printf '  %s\n' "VHost and SSL management modules will be introduced in later phases."
    printf '\n%s\n' "Core foundation initialized."
    printf '\n'
}
