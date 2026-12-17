#!/usr/bin/env bash

# Read-only renewal diagnosis: runs `certbot renew --dry-run
# --no-random-sleep-on-renew` and reports success/failure per
# certificate. It never performs a real renewal and never touches
# any Nginx configuration. The only Certbot invocation here is
# exactly that argument list, enforced by the shared guard
# (certbot_assert_allowed_args) before certbot is called. The
# --no-random-sleep-on-renew flag disables Certbot's random delay
# of up to ~8 minutes per certificate in non-interactive renewal,
# which otherwise makes this diagnosis look like it hangs.

# Stored renewal configs decide what `certbot renew` does: an
# nginx/apache authenticator or installer, or any hook, would let the
# read-only dry run edit Nginx config or execute commands. Refuse the
# check when any renewal config is unsafe. Renewal dir overridable
# for tests via CERTBOT_RENEWAL_DIR.
certbot_assert_renewal_configs_safe() {
    local dir="${CERTBOT_RENEWAL_DIR:-/etc/letsencrypt/renewal}" f line key value
    [[ -d "$dir" ]] || return 0
    for f in "$dir"/*.conf; do
        [[ -e "$f" ]] || continue
        [[ -f "$f" && ! -L "$f" ]] || {
            ui_error "Refusing renewal check: renewal config is not a regular file: ${f}"
            return 1
        }
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="$(trim_whitespace "$line")"
            case "$line" in ''|'#'*|'['*) continue ;; esac
            key="$(trim_whitespace "${line%%=*}")"
            value="$(trim_whitespace "${line#*=}")"
            case "$key" in
                authenticator)
                    case "$value" in webroot|dns-cloudflare|standalone) ;;
                        *) ui_error "Refusing renewal check: ${f} uses authenticator '${value}'."
                           return 1 ;; esac ;;
                installer|pre_hook|post_hook|deploy_hook|renew_hook)
                    if [[ -n "$value" && "$value" != None ]]; then
                        ui_error "Refusing renewal check: ${f} sets ${key}."
                        return 1
                    fi ;;
            esac
        done < "$f"
    done
}

certbot_check_renewal() {
    local output exit_code line cert_name
    local -a certs=() failed=()
    local in_failures=false succeeded=0 failed_count=0

    require_root || return 1
    require_command certbot || return 1

    # The only renewal invocation this tool ever makes: exactly
    # `renew --dry-run --no-random-sleep-on-renew`. Any other
    # argument list is refused here.
    certbot_assert_allowed_args renew --dry-run --no-random-sleep-on-renew || return 1
    certbot_assert_renewal_configs_safe || return 1

    output="$(mktemp)" || return 1
    ui_info "Checking certificate renewal (dry run, read-only)..."
    if certbot renew --dry-run --no-random-sleep-on-renew >"$output" 2>&1; then
        exit_code=0
    else
        exit_code=$?
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ ^Processing[[:space:]]+/etc/letsencrypt/renewal/(.+)\.conf$ ]]; then
            certs+=("${BASH_REMATCH[1]}")
            continue
        fi
        if [[ "$line" == *'The following simulated renewals failed:'* ]]; then
            in_failures=true
            continue
        fi
        if [[ "$in_failures" == true && "$line" =~ ^[[:space:]]+/etc/letsencrypt/live/(.+)/fullchain\.pem[[:space:]]+\(failure\)$ ]]; then
            failed+=("${BASH_REMATCH[1]}")
        fi
    done < "$output"

    if [[ "${#certs[@]}" -eq 0 ]]; then
        if [[ "$exit_code" -eq 0 ]]; then
            ui_info "No certificates found to renew (dry run)."
            rm -f -- "$output"
            return 0
        fi
        ui_error "Renewal check failed (dry run)."
        cat -- "$output"
        rm -f -- "$output"
        return 1
    fi

    for cert_name in "${certs[@]}"; do
        local is_failed=false failed_name
        for failed_name in "${failed[@]}"; do
            [[ "$failed_name" == "$cert_name" ]] && is_failed=true
        done
        if [[ "$is_failed" == true ]]; then
            printf 'FAIL: %s\n' "$cert_name"
            failed_count=$((failed_count + 1))
        else
            printf 'OK: %s\n' "$cert_name"
            succeeded=$((succeeded + 1))
        fi
    done
    if [[ "$failed_count" -gt 0 || "$exit_code" -ne 0 ]]; then
        ui_error "Renewal check (dry run): ${succeeded} succeeded, ${failed_count} failed."
        cat -- "$output"
        rm -f -- "$output"
        return 1
    fi
    ui_success "Renewal check (dry run): ${succeeded} succeeded, 0 failed."
    rm -f -- "$output"
    return 0
}
