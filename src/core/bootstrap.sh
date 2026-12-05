#!/usr/bin/env bash

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
APP_ROOT="${APP_ROOT:-$(cd -- "${CORE_DIR}/../.." && pwd -P)}"
# shellcheck source=config.sh
source "${CORE_DIR}/config.sh"
# shellcheck source=helpers.sh
source "${CORE_DIR}/helpers.sh"
# shellcheck source=ui.sh
source "${CORE_DIR}/ui.sh"
# shellcheck source=../modules/certbot.sh
source "${APP_ROOT}/src/modules/certbot.sh"
# shellcheck source=../modules/certbot-issue.sh
source "${APP_ROOT}/src/modules/certbot-issue.sh"
# shellcheck source=../modules/vhost-ssl.sh
source "${APP_ROOT}/src/modules/vhost-ssl.sh"
# shellcheck source=../modules/vhost-create.sh
source "${APP_ROOT}/src/modules/vhost-create.sh"
# shellcheck source=../modules/vhost-enable.sh
source "${APP_ROOT}/src/modules/vhost-enable.sh"
# shellcheck source=../modules/vhost-disable.sh
source "${APP_ROOT}/src/modules/vhost-disable.sh"

app_init() { ui_init; certbot_startup_check "${1:-false}"; }

app_print_help() {
    printf '%s\n' "${APP_NAME} ${APP_VERSION}" "" "${APP_DESCRIPTION}" "" \
        "Usage:" \
        "  nginx-vhost-generator [--help|--version]" \
        "  nginx-vhost-generator --create DOMAIN TYPE [PHP_FPM_SOCKET]" \
        "  nginx-vhost-generator --enable DOMAIN" \
        "  nginx-vhost-generator --disable DOMAIN" \
        "  nginx-vhost-generator --request-certificate DOMAIN METHOD EMAIL [--wildcard]" \
        "  nginx-vhost-generator --enable-ssl DOMAIN" "" \
        "Types: static, php, laravel" "Methods: http, cloudflare" "" \
        "Options:" "  -h, --help       Show this help" "  -V, --version    Show version"
}

app_prompt_domain() {
    local domain
    read -r -p "Domain name: " domain
    printf '%s' "$(trim_whitespace "$domain")"
}

app_prompt_create() {
    local domain type socket=''
    domain="$(app_prompt_domain)"
    printf '\n%s\n' "Select VHost type:" "  1. Static" "  2. PHP-FPM" "  3. Laravel"
    read -r -p "Selection [1-3]: " type
    case "$type" in
        1) type=static ;;
        2) type=php ;;
        3) type=laravel ;;
        *) ui_error "Invalid VHost type selection."; return 1 ;;
    esac
    if [[ "$type" == php || "$type" == laravel ]]; then
        read -r -p "PHP-FPM socket (e.g. /run/php/php8.4-fpm.sock): " socket
    fi
    vhost_create "$domain" "$type" "$socket"
}

app_show_dashboard() {
    local choice domain
    while true; do
        ui_header
        ui_section "Virtual Host Management"
        printf '%s\n' "  1. Create Virtual Host" "  2. Enable Virtual Host" \
            "  3. Disable Virtual Host" "  0. Exit" ""
        read -r -p "Select an option: " choice || return 0
        case "$choice" in
            1) app_prompt_create || true ;;
            2) domain="$(app_prompt_domain)"; vhost_enable "$domain" || true ;;
            3) domain="$(app_prompt_domain)"; vhost_disable "$domain" || true ;;
            0) return 0 ;;
            *) ui_warning "Invalid selection." ;;
        esac
        printf '\n'
        read -r -p "Press Enter to continue..." _ || true
    done
}
