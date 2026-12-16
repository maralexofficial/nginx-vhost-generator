#!/usr/bin/env bash

# Adopt planning phase, split from vhost-adopt.sh by responsibility:
# resolves the VHost type (detected or explicit, including custom
# stubs), merges toggleable options (explicit flags win, otherwise
# the existing config's settings are kept), checks TLS certificate
# files and resolves the site directory, target directory, ACME
# webroot and enabled state.
#
# Called only from vhost_adopt(); reads and writes that function's
# locals through Bash dynamic scoping, exactly as the inline code
# did before the split. Return codes are vhost_adopt's return codes.

vhost_adopt_plan() {
    # An explicit type overrides detection; type-specific values then
    # come from EXTRA (validated like --create), otherwise from the
    # existing config.
    based_on=''; extra_kind=''; stub_custom=false
    if [[ -n "$type_arg" ]]; then
        vhost_stub_resolve "$type_arg" || return 1
        type="$type_arg"; based_on="$STUB_BASED_ON"
        extra_kind="$STUB_EXTRA"; stub_custom="$STUB_CUSTOM"
        case "$extra_kind" in
            none)
                if [[ "$stub_custom" == true && -n "$extra" ]]; then
                    ui_error "Custom stub '${type}' takes no EXTRA argument (extra: none)."
                    return 2
                fi
                ;;
            socket)
                if [[ -n "$extra" ]]; then
                    php_socket="$extra"
                    [[ "$php_socket" =~ ^/[A-Za-z0-9_./-]+$ ]] || {
                        ui_error "PHP-FPM socket must be an absolute path containing only safe path characters."
                        return 1
                    }
                else
                    php_socket="${values[PHP_FPM_SOCKET]}"
                fi
                ;;
            upstream)
                if [[ -n "$extra" ]]; then
                    upstream="$extra"
                    validate_upstream "$upstream" || {
                        ui_error "Upstream must be host:port (port 1-65535): ${upstream}"
                        return 1
                    }
                else
                    upstream="${values[UPSTREAM]}"
                fi
                ;;
            redirect)
                if [[ -n "$extra" ]]; then
                    redirect_target="$extra"
                    validate_redirect_target "$redirect_target" || {
                        ui_error "Redirect target must be an http(s) URL: ${redirect_target}"
                        return 1
                    }
                else
                    redirect_target="${values[REDIRECT_TARGET]}"
                fi
                ;;
        esac
    else
        based_on="$type"; extra_kind="$(stub_expected_extra "$type")"
        php_socket="${values[PHP_FPM_SOCKET]}"
        upstream="${values[UPSTREAM]}"
        redirect_target="${values[REDIRECT_TARGET]}"
    fi
    case "$based_on" in
        php|laravel)
            if [[ -z "$php_socket" ]]; then
                if [[ -n "$DEFAULT_PHP_FPM_SOCKET" ]]; then
                    php_socket="$DEFAULT_PHP_FPM_SOCKET"
                else
                    ui_error "Cannot determine the PHP-FPM socket for ${domain}."
                    return 1
                fi
            fi
            ;;
        proxy|node)
            [[ -n "$upstream" ]] || {
                ui_error "Cannot determine the upstream for ${domain}. Pass it explicitly: --adopt ${domain} ${type} host:port"
                return 1
            }
            ;;
        redirect)
            [[ -n "$redirect_target" ]] || {
                ui_error "Cannot determine the redirect target for ${domain}. Pass it explicitly: --adopt ${domain} ${type} https://target/"
                return 1
            }
            ;;
    esac

    # Toggleable options: explicit flags win; otherwise the existing
    # config's settings are kept (each option independently).
    access_log_mode="${access_log_mode:-${values[ACCESS_LOG_MODE]}}"
    error_log_mode="${error_log_mode:-${values[ERROR_LOG_MODE]:-on}}"
    forwarded_for="${forwarded_for:-${values[FORWARDED_FOR]}}"
    [[ "$local_paths_given" == true ]] || local_paths="${values[LOCAL_PATHS]:-}"
    [[ "$allow_rules_given" == true ]] || allow_rules="${values[ALLOW_RULES]:-}"
    intercept_errors="${intercept_errors:-${values[INTERCEPT_ERRORS]:-on}}"
    max_body_size="${max_body_size:-${values[MAX_BODY_SIZE]:-0}}"
    proxy_timeout="${proxy_timeout:-${values[PROXY_TIMEOUT]:-3600}}"
    websockets="${websockets:-${values[WEBSOCKETS]:-yes}}"
    [[ "$proxy_cache_given" == true ]] || proxy_cache_mode="${values[PROXY_CACHE]:-on}"
    www_mode="${www_mode:-${values[WWW_MODE]:-none}}"
    index_files="${index_files:-${values[INDEX_FILES]:-}}"
    root_return="${root_return:-${values[ROOT_RETURN]:-}}"
    autoindex_mode="${autoindex_mode:-${values[AUTOINDEX]:-off}}"
    [[ "$headers_given" == true ]] || custom_headers="${values[CUSTOM_HEADERS]:-}"
    charset_value="${charset_value:-${values[CHARSET]:-}}"
    [[ "$exact_given" == true ]] || exact_locations="${values[EXACT_LOCATIONS]:-}"
    deny_sensitive="${deny_sensitive:-${values[DENY_SENSITIVE]:-off}}"
    deny_hidden="${deny_hidden:-${values[DENY_HIDDEN]:-}}"
    server_tokens_mode="${server_tokens_mode:-${values[SERVER_TOKENS]:-on}}"
    [[ "$error_pages_given" == true ]] || error_pages="${values[ERROR_PAGES]:-}"
    error_root="${error_root:-${values[ERROR_ROOT]:-}}"
    error_snippet="${error_snippet:-${values[ERROR_SNIPPET]:-on}}"
    if [[ "$based_on" != proxy && "$based_on" != node ]] && { [[ "$forwarded_for" == overwrite ]] || [[ -n "$local_paths" ]] || [[ -n "$allow_rules" ]] || [[ "$intercept_errors" == off ]] || [[ "$max_body_size" != 0 ]] || [[ "$proxy_timeout" != 3600 ]] || [[ "$websockets" == no ]] || [[ "$proxy_cache_mode" == off ]]; }; then
        ui_error "Proxy options (--forwarded-for/--local-path/--allow/--intercept-errors/--max-body-size/--proxy-timeout/--websockets) only apply to proxy/node VHosts."
        return 2
    fi

    # TLS: the certificate files must exist — the rendered HTTPS stub
    # references them, and nginx -t fails without them.
    if [[ "$has_tls" == true ]]; then
        if [[ ! -s "$ssl_cert" || ! -s "$ssl_key" ]]; then
            ui_error "TLS is configured for ${domain}, but the certificate files were not found (${ssl_cert}, ${ssl_key}). Request a certificate first, or remove the HTTPS block, then retry."
            return 1
        fi
    fi

    # Site directory: from the old document root, or from the standard
    # paths when the config has no document root (proxy configs may
    # not have one). The target is always the underscored standard.
    old_root="${values[DOCROOT]}"
    # A proxy/redirect config whose only root is the ACME webroot has
    # no site document root; deriving the site directory from the
    # shared webroot would abort or, worse, move it. Treat it as
    # root-less so the standard site directory is used.
    if [[ -n "$old_root" && "$based_on" != static && "$based_on" != php && "$based_on" != laravel && ( "$old_root" == "${values[ACME_WEBROOT]}" || "$old_root" == */letsencrypt ) ]]; then
        old_root=""
    fi
    if [[ -z "$old_root" ]]; then
        if [[ -d "${DEFAULT_WEB_ROOT}/$(vhost_site_dir_name "$domain")" ]]; then
            site_dir="${DEFAULT_WEB_ROOT}/$(vhost_site_dir_name "$domain")"
        elif [[ -d "${DEFAULT_WEB_ROOT}/${domain}" ]]; then
            site_dir="${DEFAULT_WEB_ROOT}/${domain}"
        else
            site_dir="${DEFAULT_WEB_ROOT}/$(vhost_site_dir_name "$domain")"
        fi
    elif [[ -n "$parent" && "$old_root" == */public && "$old_root" != */htmldocs/public ]]; then
        # App directory nested in a parent htmldocs (root .../cms/public):
        # the app dir itself is the site directory to migrate.
        site_dir="$(dirname -- "$old_root")"
    else
        site_dir="$(vhost_site_dir_from_root "$old_root")"
    fi
    target_dir="$(vhost_site_dir_for "$domain" "$parent")" || {
        ui_error "--parent must be a parent domain of ${domain}: ${parent}"
        return 1
    }
    std_docroot="$(vhost_docroot_for_type "$target_dir" "$type")" || return 1
    if ! vhost_site_dir_is_safe "$site_dir" || ! vhost_site_dir_is_safe "$target_dir"; then
        ui_error "Refusing to adopt: the site directory ${site_dir} is a system path."
        return 1
    fi
    if [[ -e "$site_dir" && -L "$site_dir" ]]; then
        ui_error "Refusing to adopt: the site directory is a symlink: ${site_dir}"
        return 1
    fi
    if [[ "$site_dir" != "$target_dir" && ( -e "$target_dir" || -L "$target_dir" ) ]]; then
        ui_error "Target directory already exists: ${target_dir}"
        return 1
    fi

    # ACME webroot: an explicit override wins; a custom webroot that
    # differs from the old document root (e.g. the shared
    # /var/www/letsencrypt/) is kept so renewals keep working;
    # otherwise the new standard document root is used.
    if [[ -n "${CERTBOT_WEBROOT:-}" ]]; then
        acme_webroot="$CERTBOT_WEBROOT"
    elif [[ -n "${values[ACME_WEBROOT]}" && "${values[ACME_WEBROOT]}" != "$old_root" ]]; then
        acme_webroot="${values[ACME_WEBROOT]}"
    else
        acme_webroot="$std_docroot"
    fi

    if [[ -L "$enabled_link" && "$(readlink -f -- "$enabled_link")" == "$(readlink -f -- "$config_file")" ]]; then
        was_enabled=true
    fi
}
