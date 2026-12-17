#!/usr/bin/env bash

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
APP_ROOT="${APP_ROOT:-$(cd -- "${CORE_DIR}/../.." && pwd -P)}"
# shellcheck source=config.sh
source "${CORE_DIR}/config.sh"
# shellcheck source=helpers.sh
source "${CORE_DIR}/helpers.sh"
# shellcheck source=ui.sh
source "${CORE_DIR}/ui.sh"
# shellcheck source=stubs.sh
source "${CORE_DIR}/stubs.sh"
# shellcheck source=stubs-options.sh
source "${CORE_DIR}/stubs-options.sh"
# shellcheck source=stubs-parse.sh
source "${CORE_DIR}/stubs-parse.sh"
# shellcheck source=custom-stubs.sh
source "${CORE_DIR}/custom-stubs.sh"
# shellcheck source=custom-stubs-validate.sh
source "${CORE_DIR}/custom-stubs-validate.sh"
# shellcheck source=custom-stubs-discover.sh
source "${CORE_DIR}/custom-stubs-discover.sh"
# shellcheck source=../modules/certbot.sh
source "${APP_ROOT}/src/modules/certbot.sh"
# shellcheck source=../modules/certbot-issue.sh
source "${APP_ROOT}/src/modules/certbot-issue.sh"
# shellcheck source=../modules/certbot-renewal.sh
source "${APP_ROOT}/src/modules/certbot-renewal.sh"
# shellcheck source=../modules/vhost-ssl.sh
source "${APP_ROOT}/src/modules/vhost-ssl.sh"
# shellcheck source=../modules/vhost-create.sh
source "${APP_ROOT}/src/modules/vhost-server-options.sh"
source "${APP_ROOT}/src/modules/vhost-create.sh"
# shellcheck source=../modules/vhost-wizard-prompts.sh
source "${APP_ROOT}/src/modules/vhost-wizard-prompts.sh"
# shellcheck source=../modules/vhost-wizard.sh
source "${APP_ROOT}/src/modules/vhost-wizard.sh"
# shellcheck source=../modules/vhost-wizard-create.sh
source "${APP_ROOT}/src/modules/vhost-wizard-create.sh"
# shellcheck source=../modules/vhost-enable.sh
source "${APP_ROOT}/src/modules/vhost-enable.sh"
# shellcheck source=../modules/vhost-disable.sh
source "${APP_ROOT}/src/modules/vhost-disable.sh"
# shellcheck source=../modules/vhost-list.sh
source "${APP_ROOT}/src/modules/vhost-list.sh"
# shellcheck source=../modules/dependencies.sh
source "${APP_ROOT}/src/modules/dependencies.sh"
# shellcheck source=../modules/logrotate.sh
source "${APP_ROOT}/src/modules/logrotate.sh"
# shellcheck source=../modules/backup.sh
source "${APP_ROOT}/src/modules/backup.sh"
# shellcheck source=../modules/vhost-inspect-detect.sh
source "${APP_ROOT}/src/modules/vhost-inspect-detect.sh"
# shellcheck source=../modules/vhost-inspect-placeholders.sh
source "${APP_ROOT}/src/modules/vhost-inspect-placeholders.sh"
# shellcheck source=../modules/vhost-inspect-compare.sh
source "${APP_ROOT}/src/modules/vhost-inspect-compare.sh"
# shellcheck source=../modules/vhost-adopt-render.sh
source "${APP_ROOT}/src/modules/vhost-adopt-render.sh"
# shellcheck source=../modules/vhost-adopt-plan.sh
source "${APP_ROOT}/src/modules/vhost-adopt-plan.sh"
# shellcheck source=../modules/vhost-adopt-apply.sh
source "${APP_ROOT}/src/modules/vhost-adopt-apply.sh"
# shellcheck source=../modules/vhost-adopt.sh
source "${APP_ROOT}/src/modules/vhost-adopt.sh"
# shellcheck source=../modules/vhost-regenerate.sh
source "${APP_ROOT}/src/modules/vhost-regenerate.sh"
# shellcheck source=../modules/vhost-delete.sh
source "${APP_ROOT}/src/modules/vhost-delete.sh"

app_init() { ui_init; certbot_startup_check "${1:-false}"; }

app_print_help() {
    printf '%s\n' "${APP_NAME} ${APP_VERSION}" "" "${APP_DESCRIPTION}" "" \
        "Usage:" \
        "  nginx-vhost-generator [--help|--version]" \
        "  nginx-vhost-generator --wizard" \
        "  nginx-vhost-generator --create DOMAIN TYPE [EXTRA] [--parent P] [--websockets|--no-websockets]" \
        "      [--no-access-log|--access-log] [--forwarded-for append|overwrite]" \
        "      [--local-path /path ...] [--allow 'METHOD =/path' ...]" \
        "      [--no-intercept-errors] [--max-body-size SIZE] [--proxy-timeout SEC]" \
        "      [--no-error-log|--error-log] [--www-mode none|alias|to-www|to-apex]" \
        "      [--index 'a b'] [--root-return CODE|--no-root-return]" \
        "      [--autoindex|--no-autoindex] [--header 'Name: value' ...|--no-headers]" \
        "      [--charset NAME] [--exact-location '/path mime/type' ...|--no-exact-locations]" \
        "      [--deny-sensitive|--no-deny-sensitive] [--deny-hidden|--no-deny-hidden]" \
        "      [--server-tokens|--no-server-tokens] [--error-page 'CODE =/path' ...]" \
        "      [--error-root PATH] [--error-snippet on|off] [--logrotate-compress on|off]" \
        "      [--enable|--no-enable]" \
        "      [--ssl --email E [--method http|cloudflare]] [--yes]" \
        "  nginx-vhost-generator --enable DOMAIN" \
        "  nginx-vhost-generator --disable DOMAIN" \
        "  nginx-vhost-generator --list-stubs" \
        "  nginx-vhost-generator --list" \
        "  nginx-vhost-generator --show DOMAIN" \
        "  nginx-vhost-generator --ensure-logrotate [--logrotate-compress on|off]" \
        "  nginx-vhost-generator --logrotate-compress on|off" \
        "  nginx-vhost-generator --request-certificate DOMAIN METHOD EMAIL [--wildcard]" \
        "  nginx-vhost-generator --enable-ssl DOMAIN" \
        "  nginx-vhost-generator --check-renewal" \
        "  nginx-vhost-generator --adopt DOMAIN [TYPE [EXTRA]] [--force] [--yes] [--parent PARENT_DOMAIN]" \
        "      [--no-access-log|--access-log] [--forwarded-for append|overwrite]" \
        "      [--local-path /path ...] [--allow 'METHOD =/path' ...] [--no-allow]" \
        "      [--no-intercept-errors] [--max-body-size SIZE] [--proxy-timeout SEC]" \
        "      [--no-error-log|--error-log] [--websockets|--no-websockets]" \
        "      [--www-mode none|alias|to-www|to-apex] [--index 'a b']" \
        "      [--root-return CODE|--no-root-return] [--autoindex|--no-autoindex]" \
        "      [--header 'Name: value' ...|--no-headers] [--charset NAME]" \
        "      [--exact-location '/path mime/type' ...|--no-exact-locations]" \
        "      [--deny-sensitive|--no-deny-sensitive] [--deny-hidden|--no-deny-hidden]" \
        "      [--server-tokens|--no-server-tokens] [--error-page 'CODE =/path' ...]" \
        "      [--error-root PATH] [--error-snippet on|off]" \
        "  nginx-vhost-generator --regenerate [DOMAIN|--all] [--yes]" \
        "  nginx-vhost-generator --delete DOMAIN [--yes]" "" \
        "Types: static, php, laravel, proxy, node, redirect, plus custom" \
        "       stub types from /etc/nginx-vhost-generator/stubs (see --list-stubs)" \
        "Methods: http, cloudflare" "" \
        "EXTRA: PHP-FPM socket (php/laravel), upstream host:port (proxy/node)," \
        "       redirect target URL (redirect); custom types follow their" \
        "       '# NVM extra:' metadata (none|upstream|socket|redirect)" \
        "--list-stubs: builtin + custom stub types; invalid custom stubs" \
        "       are listed with their error and the command exits non-zero" \
        "--no-access-log: render 'access_log off;' (toggle back with --access-log);" \
        "       recorded in a marker, preserved by --regenerate/--enable-ssl" \
        "--forwarded-for overwrite: proxy/node only; X-Forwarded-For is set to" \
        "       the client address instead of appending (default: append)" \
        "--local-path /path: proxy/node only, repeatable; exact-match location" \
        "       that only answers loopback clients (e.g. /healthz stays local)" \
        "--allow 'METHOD =/path'|'METHOD /prefix/': proxy/node only, repeatable;" \
        "       main location returns 404, only allowed routes proxy" \
        "--no-intercept-errors / --max-body-size SIZE / --proxy-timeout SEC:" \
        "       proxy/node tuning (defaults: intercept on, body 0, timeout 3600)" \
        "--no-error-log: render 'error_log off;' (toggle back with --error-log)" \
        "Server options (all toggleable, marker-persisted, preserved by" \
        "       --regenerate/--enable-ssl, detected by --adopt, asked in the wizard):" \
        "--www-mode none|alias|to-www|to-apex: www handling (default none;" \
        "       alias serves both names, to-www/to-apex 301-redirect the" \
        "       non-canonical name to the canonical one)" \
        "--index 'a b': index files, space-separated (default: stub index)" \
        "--root-return CODE: location / returns CODE instead of serving" \
        "       (toggle off with --no-root-return)" \
        "--autoindex / --no-autoindex: directory listing on/off (default off)" \
        "--header 'Name: value': repeatable add_header ... always;" \
        "       --no-headers clears the list" \
        "--charset NAME: render 'charset NAME;' (NAME=off renders none)" \
        "--exact-location '/path mime/type': repeatable exact-match location" \
        "       with default_type mime/type; --no-exact-locations clears" \
        "--deny-sensitive / --no-deny-sensitive: deny .env/.ini/.log/.sql/" \
        "       .sqlite/.bak/.conf/.dist files (default off)" \
        "--deny-hidden / --no-deny-hidden: deny hidden files except" \
        "       /.well-known (stub default on for static/php/laravel)" \
        "--server-tokens / --no-server-tokens: nginx version in error pages" \
        "       and Server header (default on; off renders server_tokens off;)" \
        "--error-page 'CODE [CODE...] =/path': repeatable custom error page" \
        "       (e.g. '502 503 504 =/maintenance.html'); internal location" \
        "       is generated; --no-error-pages clears" \
        "--proxy-cache on|off: off renders 'proxy_cache off;' (proxy/node)\n" \
        "--error-root PATH: directory holding the error-page files" \
        "       (default: site root); --no-error-root clears" \
        "--error-snippet on|off: global error-location snippet include" \
        "       in the HTTPS block (default on)" \
        "--logrotate-compress on|off: compress rotated logs (default on;" \
        "       persisted in the config tree, respected by --ensure-logrotate," \
        "       install/update and --create; off renders nocompress)" \
        "--parent: nest a subdomain under the parent site directory" \
        "       (<webroot>/<parent>/subdomains/<label>/{files,htmldocs,logs})" "" \
        "Options:" "  -h, --help       Show this help" "  -V, --version    Show version"
}

app_prompt_domain() {
    local domain
    read -r -p "Domain name: " domain
    printf '%s' "$(trim_whitespace "$domain")"
}

# Shared type/extra prompt for create and adopt. $1 = create|adopt.
# Sets APP_PROMPT_TYPE and APP_PROMPT_EXTRA; returns 1 on bad input.
app_prompt_type_extra() {
    local mode="$1" selection index=0 name error
    local -a types=()
    APP_PROMPT_TYPE=''; APP_PROMPT_EXTRA=''
    if [[ "$mode" == adopt ]]; then
        printf '\n%s\n' "Select VHost type (0 = auto-detect from the existing config):" "  0. Auto-detect"
    else
        printf '\n%s\n' "Select VHost type:"
    fi
    while IFS= read -r name; do
        index=$((index + 1)); types+=("$name")
        printf '  %d. %s (%s)\n' "$index" "$name" "$(stub_builtin_description "$name")"
    done < <(stub_builtin_types)
    custom_stub_discover
    for name in "${CUSTOM_STUB_VALID[@]}"; do
        custom_stub_load "$name" || continue
        index=$((index + 1)); types+=("$name")
        printf '  %d. %s (%s; custom, based on %s)\n' "$index" "$name" "$STUB_DESCRIPTION" "$STUB_BASED_ON"
    done
    for error in "${CUSTOM_STUB_ERRORS[@]}"; do
        ui_warning "Invalid custom stub: ${error}"
    done
    if [[ "$mode" == adopt ]]; then
        read -r -p "Selection [0-${index}]: " selection
    else
        read -r -p "Selection [1-${index}]: " selection
    fi
    if [[ "$selection" == 0 && "$mode" == adopt ]]; then
        APP_PROMPT_TYPE=''
    elif [[ "$selection" =~ ^[0-9]+$ && "$selection" -ge 1 && "$selection" -le "$index" ]]; then
        APP_PROMPT_TYPE="${types[$((selection - 1))]}"
    else
        ui_error "Invalid VHost type selection."
        return 1
    fi
    [[ -n "$APP_PROMPT_TYPE" ]] || return 0
    vhost_stub_resolve "$APP_PROMPT_TYPE" || return 1
    local suffix=''
    [[ "$mode" == adopt ]] && suffix=' (empty = use the one from the config)'
    case "$STUB_EXTRA" in
        socket)
            if [[ "$mode" == adopt ]]; then
                read -r -p "PHP-FPM socket${suffix}: " APP_PROMPT_EXTRA
            else
                read -r -p "PHP-FPM socket (e.g. /run/php/php8.4-fpm.sock, empty for default): " APP_PROMPT_EXTRA
            fi ;;
        upstream)
            if [[ "$mode" == adopt ]]; then
                read -r -p "Upstream host:port${suffix}: " APP_PROMPT_EXTRA
            else
                read -r -p "Upstream host:port (e.g. 127.0.0.1:9000): " APP_PROMPT_EXTRA
            fi ;;
        redirect)
            if [[ "$mode" == adopt ]]; then
                read -r -p "Redirect target URL${suffix}: " APP_PROMPT_EXTRA
            else
                read -r -p "Redirect target URL (e.g. https://example.org/): " APP_PROMPT_EXTRA
            fi ;;
    esac
}

app_prompt_create() {
    app_wizard_create
}


app_prompt_adopt() {
    local domain
    domain="$(app_prompt_domain)"
    app_prompt_type_extra adopt || return 1
    vhost_adopt "$domain" "$APP_PROMPT_TYPE" "$APP_PROMPT_EXTRA"
}

app_prompt_regenerate() {
    local target
    read -r -p "Domain (or 'all' for every managed VHost): " target
    target="$(trim_whitespace "$target")"
    if [[ "$target" == all ]]; then
        vhost_regenerate --all
    else
        vhost_regenerate "$target"
    fi
}

app_prompt_certificate() {
    local domain method email wildcard=''
    domain="$(app_prompt_domain)"
    printf '\n%s\n' "Select challenge method:" "  1. HTTP-01 (webroot)" "  2. Cloudflare DNS-01"
    read -r -p "Selection [1-2]: " method
    case "$method" in
        1) method=http ;;
        2) method=cloudflare ;;
        *) ui_error "Invalid method selection."; return 1 ;;
    esac
    read -r -p "Email address: " email
    if [[ "$method" == cloudflare ]]; then
        read -r -p "Wildcard certificate? [y/N]: " wildcard
        case "$wildcard" in
            y|Y|yes|YES) certbot_request_certificate "$domain" "$method" "$email" true ;;
            *) certbot_request_certificate "$domain" "$method" "$email" ;;
        esac
    else
        certbot_request_certificate "$domain" "$method" "$email"
    fi
}

app_show_dashboard() {
    local choice domain
    while true; do
        ui_header
        ui_section "Virtual Host Management"
        printf '%s\n' "  1. Create Virtual Host" "  2. Enable Virtual Host" \
            "  3. Disable Virtual Host" "  4. List Virtual Hosts" \
            "  5. Show Virtual Host" "  6. Request Certificate" \
            "  7. Enable HTTPS" "  8. Adopt Existing VHost" \
            "  9. Regenerate VHost" " 10. Delete VHost" \
            " 11. Ensure Log Rotation" " 12. Check Certificate Renewal (Dry Run)" "  0. Exit" ""
        read -r -p "Select an option: " choice || return 0
        case "$choice" in
            1) app_prompt_create || true ;;
            2) domain="$(app_prompt_domain)"; vhost_enable "$domain" || true ;;
            3) domain="$(app_prompt_domain)"; vhost_disable "$domain" || true ;;
            4) vhost_list || true ;;
            5) domain="$(app_prompt_domain)"; vhost_show "$domain" || true ;;
            6) app_prompt_certificate || true ;;
            7) domain="$(app_prompt_domain)"; vhost_enable_ssl "$domain" || true ;;
            8) app_prompt_adopt || true ;;
            9) app_prompt_regenerate || true ;;
            10) domain="$(app_prompt_domain)"; vhost_delete "$domain" || true ;;
            11) logrotate_ensure_rule || true ;;
            12) certbot_check_renewal || true ;;
            0) return 0 ;;
            *) ui_warning "Invalid selection." ;;
        esac
        printf '\n'
        read -r -p "Press Enter to continue..." _ || true
    done
}
