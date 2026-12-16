#!/usr/bin/env bash

# --- Guided create wizard + full-parameter one-liner -----------------
# Prompts read from /dev/tty (never stdin), so the wizard also works
# when stdin is a pipe. NVM_WIZARD_TTY overrides the tty path (tests).
# The wizard is an optional layer: every field has a CLI equivalent
# on --create, and --yes makes the one-liner fully non-interactive.

wizard_tty() { printf '%s' "${NVM_WIZARD_TTY:-/dev/tty}"; }
# Open the tty once on fd 3 so sequential reads advance (a plain
# file in tests, /dev/tty interactively).
wizard_open_tty() { exec 3< "$(wizard_tty)"; }
wizard_close_tty() { exec 3<&-; }
wizard_say() { printf '%s\n' "$*" >> "$(wizard_tty)"; }
# wizard_ask PROMPT DEFAULT -> WIZARD_ANSWER (EOF aborts)
wizard_ask() {
    local prompt="$1" default="${2:-}"
    if [[ -n "$default" ]]; then
        printf '%s [%s]: ' "$prompt" "$default" >> "$(wizard_tty)"
    else
        printf '%s: ' "$prompt" >> "$(wizard_tty)"
    fi
    IFS= read -r -u 3 WIZARD_ANSWER || return 1
    WIZARD_ANSWER="$(trim_whitespace "$WIZARD_ANSWER")"
    [[ -n "$WIZARD_ANSWER" ]] || WIZARD_ANSWER="$default"
}
# wizard_yes_no PROMPT DEFAULT(yes|no) -> 0 yes, 1 no, 2 abort
wizard_yes_no() {
    local hint='[y/N]'
    [[ "$2" == yes ]] && hint='[Y/n]'
    while true; do
        wizard_ask "$1 $hint" '' || return 2
        case "$WIZARD_ANSWER" in
            '') [[ "$2" == yes ]] && return 0 || return 1 ;;
            y|Y|yes|YES) return 0 ;;
            n|N|no|NO) return 1 ;;
            *) wizard_say "Please answer yes or no." ;;
        esac
    done
}

# app_create_full DOMAIN TYPE EXTRA PARENT WEBSOCKETS ENABLE SSL EMAIL METHOD
#                 [ACCESS_LOG(on|off)] [FORWARDED_FOR(append|overwrite)]
# Shared orchestration for wizard and one-liner: reuses vhost_create,
# vhost_enable, certbot_request_certificate and vhost_enable_ssl.
app_create_full() {
    local domain="$1" type="$2" extra="$3" parent="$4" websockets="$5"
    local enable="$6" ssl="$7" email="$8" method="$9"
    local access_log_mode="${10:-on}" forwarded_for="${11:-append}"
    local -a create_args=("$domain" "$type")
    [[ -n "$extra" ]] && create_args+=("$extra")
    [[ -n "$parent" ]] && create_args+=(--parent "$parent")
    [[ "$websockets" == no ]] && create_args+=(--no-websockets)
    [[ "$access_log_mode" == off ]] && create_args+=(--no-access-log)
    [[ "$forwarded_for" == overwrite ]] && create_args+=(--forwarded-for overwrite)
    vhost_create "${create_args[@]}" || return 1
    if [[ "$enable" == yes || "$ssl" == yes ]]; then
        vhost_enable "$domain" || return 1
    fi
    if [[ "$ssl" == yes ]]; then
        certbot_request_certificate "$domain" "$method" "$email" || {
            ui_error "VHost $domain was created and enabled, but certificate issuance failed. Retry with --request-certificate."
            return 1
        }
        vhost_enable_ssl "$domain" || return 1
    fi
}

# --create DOMAIN TYPE [EXTRA] [--parent P] [--websockets|--no-websockets]
#          [--no-access-log|--access-log] [--forwarded-for append|overwrite]
#          [--enable|--no-enable] [--ssl --email E [--method http|cloudflare]] [--yes]
app_create_cli() {
    local domain="${1:-}" type="${2:-}" extra='' parent='' websockets=yes
    local enable=yes ssl=no email='' method=http arg
    local access_log_mode=on forwarded_for=append
    shift 2 2>/dev/null || true
    while [[ $# -gt 0 ]]; do
        arg="$1"; shift
        case "$arg" in
            --parent) parent="${1:-}"; shift 2>/dev/null || true ;;
            --websockets) websockets=yes ;;
            --no-websockets) websockets=no ;;
            --no-access-log) access_log_mode=off ;;
            --access-log) access_log_mode=on ;;
            --forwarded-for)
                forwarded_for="${1:-}"; shift 2>/dev/null || true
                [[ "$forwarded_for" == append || "$forwarded_for" == overwrite ]] || {
                    ui_error "--forwarded-for must be append or overwrite: ${forwarded_for}"
                    return 2
                }
                ;;
            --enable) enable=yes ;;
            --no-enable) enable=no ;;
            --ssl) ssl=yes ;;
            --no-ssl) ssl=no ;;
            --email) email="${1:-}"; shift 2>/dev/null || true ;;
            --method) method="${1:-}"; shift 2>/dev/null || true ;;
            --yes) ;;
            --*) ui_error "Unknown option for --create: ${arg}"; return 2 ;;
            *) [[ -z "$extra" ]] && extra="$arg" || { ui_error "Too many arguments for --create."; return 2; } ;;
        esac
    done
    if [[ "$ssl" == yes ]]; then
        [[ -n "$email" ]] || { ui_error "--ssl requires --email for the certificate."; return 2; }
        [[ "$method" == http || "$method" == cloudflare ]] \
            || { ui_error "--method must be http or cloudflare."; return 2; }
    fi
    app_create_full "$domain" "$type" "$extra" "$parent" "$websockets" \
        "$enable" "$ssl" "$email" "$method" "$access_log_mode" "$forwarded_for"
}

app_wizard_create() {
    wizard_open_tty || return 1
    trap wizard_close_tty RETURN
    local domain type extra='' parent='' websockets=yes enable=yes
    local access_log_mode=on forwarded_for=append
    local ssl=no email='' method=http host port suggested_parent
    wizard_say "Create a new VHost (Ctrl+C aborts; nothing is written before the summary confirmation)."
    while true; do
        wizard_ask "Domain name" '' || return 1
        domain="$WIZARD_ANSWER"
        validate_domain "$domain" && break
        wizard_say "Invalid domain name: $domain"
    done
    wizard_say "Select VHost type:"
    wizard_say "  1. Static"
    wizard_say "  2. PHP-FPM"
    wizard_say "  3. Laravel"
    wizard_say "  4. Reverse proxy"
    wizard_say "  5. Node.js (reverse proxy)"
    wizard_say "  6. Redirect"
    while true; do
        wizard_ask "Selection [1-6]" '' || return 1
        case "$WIZARD_ANSWER" in
            1) type=static ;; 2) type=php ;; 3) type=laravel ;;
            4) type=proxy ;; 5) type=node ;; 6) type=redirect ;;
            *) wizard_say "Please select 1-6."; continue ;;
        esac
        break
    done
    case "$type" in
        proxy|node)
            wizard_ask "Upstream host" "127.0.0.1" || return 1
            host="$WIZARD_ANSWER"
            while true; do
                wizard_ask "Upstream port" '' || return 1
                port="$WIZARD_ANSWER"
                validate_upstream "$host:$port" && break
                wizard_say "Invalid upstream: $host:$port (port 1-65535)"
            done
            extra="$host:$port"
            if wizard_yes_no "Websockets (Upgrade headers)?" yes; then
                websockets=yes
            else
                [[ $? -eq 2 ]] && return 1
                websockets=no
            fi
            while true; do
                wizard_ask "X-Forwarded-For mode (append/overwrite)" "append" || return 1
                forwarded_for="$WIZARD_ANSWER"
                [[ "$forwarded_for" == append || "$forwarded_for" == overwrite ]] && break
                wizard_say "Mode must be append or overwrite."
            done
            ;;
        redirect)
            while true; do
                wizard_ask "Redirect target URL (https://...)" '' || return 1
                extra="$WIZARD_ANSWER"
                if [[ "$extra" == https://* ]] && validate_redirect_target "$extra"; then
                    break
                fi
                wizard_say "Redirect target must be a valid https:// URL."
            done
            ;;
        php|laravel)
            wizard_ask "PHP-FPM socket (empty for default ${DEFAULT_PHP_FPM_SOCKET:-})" '' || return 1
            extra="$WIZARD_ANSWER"
            ;;
    esac
    if wizard_yes_no "Disable access log (no request URLs in logs)?" no; then
        access_log_mode=off
    else
        [[ $? -eq 2 ]] && return 1
        access_log_mode=on
    fi
    suggested_parent="${domain#*.}"
    [[ "$suggested_parent" == "$domain" || "$suggested_parent" != *.* ]] && suggested_parent=''
    wizard_ask "Parent domain for nested layout (empty for standard layout${suggested_parent:+, e.g. $suggested_parent})" '' || return 1
    parent="$WIZARD_ANSWER"
    if [[ -n "$parent" ]] && ! vhost_site_dir_for "$domain" "$parent" >/dev/null; then
        wizard_say "Parent must be a parent domain of $domain: $parent"
        return 1
    fi
    if wizard_yes_no "Enable the VHost now?" yes; then
        enable=yes
    else
        [[ $? -eq 2 ]] && return 1
        enable=no
    fi
    if wizard_yes_no "Request a Let's Encrypt certificate via Certbot and enable SSL?" no; then
        ssl=yes
        enable=yes
        while true; do
            wizard_ask "Email address for the certificate" '' || return 1
            email="$WIZARD_ANSWER"
            [[ "$email" == *@*.* ]] && break
            wizard_say "Invalid email address: $email"
        done
        wizard_ask "Challenge method (http/cloudflare)" "http" || return 1
        method="$WIZARD_ANSWER"
        [[ "$method" == http || "$method" == cloudflare ]] || {
            wizard_say "Method must be http or cloudflare."
            return 1
        }
    else
        [[ $? -eq 2 ]] && return 1
    fi
    wizard_say ""
    wizard_say "Summary:"
    wizard_say "  Domain:     $domain"
    wizard_say "  Type:       $type"
    [[ -n "$extra" ]] && wizard_say "  Extra:      $extra"
    [[ "$type" == proxy || "$type" == node ]] && wizard_say "  Websockets: $websockets"
    wizard_say "  Access log: $access_log_mode"
    [[ "$type" == proxy || "$type" == node ]] && wizard_say "  X-Forwarded-For: $forwarded_for"
    wizard_say "  Parent:     ${parent:-none (standard layout)}"
    wizard_say "  Enable:     $enable"
    wizard_say "  SSL:        $ssl${email:+ ($method, $email)}"
    if ! wizard_yes_no "Create this VHost now?" no; then
        wizard_say "Cancelled; nothing was written."
        return 1
    fi
    app_create_full "$domain" "$type" "$extra" "$parent" "$websockets" \
        "$enable" "$ssl" "$email" "$method" "$access_log_mode" "$forwarded_for"
}
