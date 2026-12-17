#!/usr/bin/env bash
# Interactive prompts and dashboard (split from bootstrap.sh).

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
