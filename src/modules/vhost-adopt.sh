#!/usr/bin/env bash

# Adopt orchestration: arguments, preflight, phase dispatch.
# Existing behaviour is preserved or adoption refuses; never forced
# silently. See docs/ARCHITECTURE.md.

# Takes over an existing VHost: reads the live config, re-renders it
# from the stubs, shows the plan and the diff, and replaces the config
# only after explicit confirmation.
# --no-error-log|--error-log and proxy/node only --forwarded-for,
vhost_adopt() {
    local rc=0 domain='' type_arg='' extra='' force=false yes=false arg parent='' layout=''
    local access_log_mode='' error_log_mode='' forwarded_for='' local_paths=''
    local allow_rules='' intercept_errors='' max_body_size='' proxy_timeout='' websockets=''
    local local_paths_given=false allow_rules_given=false proxy_cache_mode='' proxy_cache_given=false
    local www_mode='' index_files='' root_return='' autoindex_mode='' custom_headers=''
    local charset_value='' exact_locations='' deny_sensitive='' deny_hidden=''
    local server_tokens_mode='' headers_given=false exact_given=false
    local error_pages='' error_root='' error_snippet='' error_pages_given=false
    local access_log_given=false error_log_given=false forwarded_for_given=false
    local intercept_errors_given=false max_body_size_given=false proxy_timeout_given=false websockets_given=false
    local www_mode_given=false index_given=false root_return_given=false autoindex_given=false
    local charset_given=false deny_sensitive_given=false deny_hidden_given=false server_tokens_given=false
    local error_root_given=false error_snippet_given=false
    local -a positionals=()
    while [[ $# -gt 0 ]]; do
        arg="$1"; shift
        case "$arg" in
            --force) force=true ;;
            --yes) yes=true ;;
            --layout) layout="${1:-}"; shift 2>/dev/null || true ;;
            --*)
                rc=0; vhost_parse_option_arg "$arg" "${1:-}" || rc=$?
                case $rc in
                    0) ;; 3) shift 2>/dev/null || true ;;
                    2) return 2 ;;
                    *) ui_error "Unknown option for --adopt: ${arg}"; return 2 ;;
                esac ;;
            *) positionals+=("$arg") ;;
        esac
    done
    [[ "${#positionals[@]}" -le 3 ]] || { ui_error "Too many arguments for --adopt."; return 2; }
    domain="${positionals[0]:-}"
    type_arg="${positionals[1]:-}"
    extra="${positionals[2]:-}"
    [[ -n "$domain" ]] || { ui_error "--adopt requires a domain."; return 2; }
    local layout_rc=0
    parent="$(vhost_resolve_layout_parent "$domain" "$layout")" || layout_rc=$?
    if [[ $layout_rc -ne 0 ]]; then
        ui_error "--layout must be subdomain or domain, and subdomain needs a parent domain (strip the first label)."
        return 2
    fi

    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${domain}.conf"
    local -A values
    local type='' upstream='' redirect_target='' php_socket='' acme_webroot=''
    local has_tls=false ssl_cert='' ssl_key=''
    local old_root='' site_dir='' target_dir='' std_docroot=''
    local candidate backup_dir unrepresentable diff_output moved_dir=false move_dest=''
    local was_enabled=false based_on='' extra_kind='' stub_custom=false

    require_root || return 1
    validate_domain "$domain" || { ui_error "Invalid domain name: ${domain}"; return 1; }
    [[ -f "$config_file" && ! -L "$config_file" ]] || {
        ui_error "VHost configuration not found: ${config_file}"
        return 1
    }
    if vhost_type_from_config "$config_file" >/dev/null 2>&1; then
        ui_error "VHost ${domain} is already managed by this tool (has a '# NVM type:' marker). Use --regenerate to re-render it."
        return 1
    fi
    local foreign_names
    foreign_names="$(vhost_foreign_server_names "$config_file" "$domain")" || {
        ui_error "Cannot read ${config_file}."
        return 1
    }
    if [[ -n "$foreign_names" ]]; then
        ui_error "Refusing to adopt ${domain}: ${config_file} also contains VHost(s) for: $(printf '%s' "$foreign_names" | paste -sd' ' -)"
        ui_error "Adopting would silently drop them. Split the file into one config per VHost first, then adopt each. --force does not bypass this protection."
        return 1
    fi
    vhost_read_placeholders values "$config_file" "$domain" || {
        ui_error "Cannot read ${config_file}."
        return 1
    }
    type="${values[TYPE]}"
    has_tls="${values[HAS_TLS]}"
    ssl_cert="${values[SSL_CERTIFICATE]}"
    ssl_key="${values[SSL_CERTIFICATE_KEY]}"

    vhost_adopt_plan || return $?
    vhost_adopt_apply
}
