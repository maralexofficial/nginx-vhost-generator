#!/usr/bin/env bash

# --- Guided create wizard + full-parameter one-liner -----------------
# Prompts read from /dev/tty (never stdin), so the wizard also works
# when stdin is a pipe. NVM_WIZARD_TTY overrides the tty path (tests).
# The wizard is an optional layer: every field has a CLI equivalent
# on --create, and --yes makes the one-liner fully non-interactive.
# Prompt primitives live in vhost-wizard-prompts.sh, the interactive
# flow in vhost-wizard-create.sh; this file keeps the shared create
# orchestration and the one-liner parser.

# app_create_full DOMAIN TYPE EXTRA PARENT WEBSOCKETS ENABLE SSL EMAIL METHOD
#                 [ACCESS_LOG(on|off)] [FORWARDED_FOR(append|overwrite)]
#                 [LOCAL_PATHS(space-separated)]
# Shared orchestration for wizard and one-liner: reuses vhost_create,
# vhost_enable, certbot_request_certificate and vhost_enable_ssl.
app_create_full() {
    local domain="$1" type="$2" extra="$3" parent="$4" websockets="$5"
    local enable="$6" ssl="$7" email="$8" method="$9"
    local access_log_mode="${10:-on}" forwarded_for="${11:-append}" local_paths="${12:-}"
    local error_log_mode="${13:-on}" allow_rules="${14:-}" intercept_errors="${15:-on}"
    local max_body_size="${16:-0}" proxy_timeout="${17:-3600}" logrotate_compress="${18:-}"
    local -a create_args=("$domain" "$type")
    [[ -n "$extra" ]] && create_args+=("$extra")
    [[ -n "$parent" ]] && create_args+=(--parent "$parent")
    [[ "$websockets" == no ]] && create_args+=(--no-websockets)
    [[ "$access_log_mode" == off ]] && create_args+=(--no-access-log)
    [[ "$error_log_mode" == off ]] && create_args+=(--no-error-log)
    [[ "$intercept_errors" == off ]] && create_args+=(--no-intercept-errors)
    [[ "$max_body_size" != 0 ]] && create_args+=(--max-body-size "$max_body_size")
    [[ "$proxy_timeout" != 3600 ]] && create_args+=(--proxy-timeout "$proxy_timeout")
    [[ "${proxy_cache_mode:-on}" == off ]] && create_args+=(--proxy-cache off)
    local rule; local IFS=';'
    for rule in $allow_rules; do create_args+=(--allow "$rule"); done
    unset IFS
    [[ "$forwarded_for" == overwrite ]] && create_args+=(--forwarded-for overwrite)
    local lp
    for lp in $local_paths; do create_args+=(--local-path "$lp"); done
    [[ "${www_mode:-none}" != none ]] && create_args+=(--www-mode "$www_mode")
    [[ -n "${index_files:-}" ]] && create_args+=(--index "$index_files")
    [[ -n "${root_return:-}" ]] && create_args+=(--root-return "$root_return")
    [[ "${autoindex_mode:-off}" == on ]] && create_args+=(--autoindex)
    [[ -n "${charset_value:-}" ]] && create_args+=(--charset "$charset_value")
    local hdr
    while IFS= read -r hdr; do [[ -n "$hdr" ]] && create_args+=(--header "$hdr"); done <<< "${custom_headers:-}"
    while IFS= read -r hdr; do [[ -n "$hdr" ]] && create_args+=(--exact-location "$hdr"); done <<< "${exact_locations:-}"
    [[ "${deny_sensitive:-off}" == on ]] && create_args+=(--deny-sensitive)
    [[ -n "${deny_hidden:-}" ]] && create_args+=("$([[ "$deny_hidden" == on ]] && printf -- --deny-hidden || printf -- --no-deny-hidden)")
    [[ "${server_tokens_mode:-on}" == off ]] && create_args+=(--no-server-tokens)
    local epage
    while IFS= read -r epage; do [[ -n "$epage" ]] && create_args+=(--error-page "$epage"); done <<< "${error_pages:-}"
    [[ -n "${error_root:-}" ]] && create_args+=(--error-root "$error_root")
    [[ "${error_snippet:-on}" == off ]] && create_args+=(--error-snippet off)
    vhost_create "${create_args[@]}" || return 1
    if [[ -n "$logrotate_compress" ]]; then
        # Global setting, not a per-VHost marker: persist it in the
        # config tree and refresh the managed rule to match.
        if ! logrotate_set_compress "$logrotate_compress" || ! logrotate_write_rule; then
            ui_error "VHost $domain was created, but the logrotate compression setting could not be applied."
            return 1
        fi
    fi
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
#          [--local-path /path ...]
#          [--enable|--no-enable] [--ssl --email E [--method http|cloudflare]] [--yes]
app_create_cli() {
    local domain="${1:-}" type="${2:-}" extra='' parent='' websockets=yes
    local enable=yes ssl=no email='' method=http arg rc=0 access_log_mode error_log_mode
    local forwarded_for local_paths allow_rules intercept_errors max_body_size
    # shellcheck disable=SC2034
    local proxy_timeout local_paths_given allow_rules_given proxy_cache_mode proxy_cache_given
    local exact_given headers_given server_tokens_mode deny_hidden deny_sensitive exact_locations charset_value custom_headers autoindex_mode root_return index_files www_mode error_pages error_root error_snippet error_pages_given logrotate_compress=''
    # shellcheck disable=SC2034
    vhost_option_defaults
    shift 2 2>/dev/null || true
    while [[ $# -gt 0 ]]; do
        arg="$1"; shift
        case "$arg" in
            --parent) parent="${1:-}"; shift 2>/dev/null || true ;;
            --enable) enable=yes ;;
            --no-enable) enable=no ;;
            --ssl) ssl=yes ;;
            --no-ssl) ssl=no ;;
            --email) email="${1:-}"; shift 2>/dev/null || true ;;
            --method) method="${1:-}"; shift 2>/dev/null || true ;;
            --yes) ;;
            --logrotate-compress)
                logrotate_compress="${1:-}"; shift 2>/dev/null || true
                [[ "$logrotate_compress" == on || "$logrotate_compress" == off ]] \
                    || { ui_error "--logrotate-compress must be on or off."; return 2; }
                ;;
            *)
                rc=0; vhost_parse_option_arg "$arg" "${1:-}" || rc=$?
                if [[ $rc -eq 3 ]]; then
                    shift 2>/dev/null || true
                elif [[ $rc -eq 2 ]]; then
                    return 2
                elif [[ $rc -eq 0 ]]; then
                    :
                elif [[ "$arg" == --* ]]; then
                    ui_error "Unknown option for --create: ${arg}"; return 2
                elif [[ -z "$extra" ]]; then
                    extra="$arg"
                else
                    ui_error "Too many arguments for --create."; return 2
                fi
                ;;
        esac
    done
    if [[ "$ssl" == yes ]]; then
        [[ -n "$email" ]] || { ui_error "--ssl requires --email for the certificate."; return 2; }
        [[ "$method" == http || "$method" == cloudflare ]] \
            || { ui_error "--method must be http or cloudflare."; return 2; }
    fi
    app_create_full "$domain" "$type" "$extra" "$parent" "$websockets" \
        "$enable" "$ssl" "$email" "$method" "$access_log_mode" "$forwarded_for" "$local_paths" "$error_log_mode" "$allow_rules" "$intercept_errors" "$max_body_size" "$proxy_timeout" "$logrotate_compress"
}

