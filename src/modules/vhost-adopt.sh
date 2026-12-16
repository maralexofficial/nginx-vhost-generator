#!/usr/bin/env bash

# Adopting existing VHosts into stub management.
#
# --adopt reads a live (hand-written or Certbot-touched) config, renders
# the equivalent config from the stubs, shows the plan and the diff and
# replaces the config only after explicit confirmation. Certbot markers
# are normalized by adopt, never carried over: a config Certbot edited
# is re-rendered from the stubs (plain `return 301`, certificate lines
# in standard position after the log lines, no `# managed by Certbot`
# comments, no duplicate redirect). The diff shows every such change
# before anything is replaced.
#
# Directives the stubs cannot represent are never silently dropped:
# adopt refuses when the existing config contains them, unless
# --force is given (then they are listed as a warning and dropped).
# A file holding additional VHosts (foreign server_name entries) is
# always refused, even with --force: dropping a whole VHost is never
# a side effect of a flag; split the file first, then adopt each.

# Takes over an existing VHost: reads the live config, re-renders it
# from the stubs, shows the plan and the diff, and replaces the config
# only after explicit confirmation.
# Usage: vhost_adopt DOMAIN [TYPE [EXTRA]] [--force] [--yes] [--parent PARENT_DOMAIN]
#        [toggleable options: --no-access-log|--access-log
#         --no-error-log|--error-log and proxy/node only --forwarded-for,
#         --local-path, --allow, --intercept-errors, --max-body-size,
#         --proxy-timeout, --websockets]
vhost_adopt() {
    local rc=0 domain='' type_arg='' extra='' force=false yes=false arg parent=''
    local access_log_mode='' error_log_mode='' forwarded_for='' local_paths=''
    local allow_rules='' intercept_errors='' max_body_size='' proxy_timeout='' websockets=''
    local local_paths_given=false allow_rules_given=false proxy_cache_mode='' proxy_cache_given=false
    local www_mode='' index_files='' root_return='' autoindex_mode='' custom_headers=''
    local charset_value='' exact_locations='' deny_sensitive='' deny_hidden=''
    local server_tokens_mode='' headers_given=false exact_given=false
    local error_pages='' error_root='' error_snippet='' error_pages_given=false
    local -a positionals=()
    while [[ $# -gt 0 ]]; do
        arg="$1"; shift
        case "$arg" in
            --force) force=true ;;
            --yes) yes=true ;;
            --parent) parent="${1:-}"; shift 2>/dev/null || true ;;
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

    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${domain}.conf"
    local -A values
    local type='' upstream='' redirect_target='' php_socket='' acme_webroot=''
    local has_tls=false ssl_cert='' ssl_key=''
    local old_root='' site_dir='' target_dir='' std_docroot=''
    local candidate backup_dir unrepresentable diff_output moved_dir=false move_dest=''
    local was_enabled=false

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

    # An explicit type overrides detection; type-specific values then
    # come from EXTRA (validated like --create), otherwise from the
    # existing config.
    local based_on='' extra_kind='' stub_custom=false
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

    candidate="$(mktemp "${DEFAULT_NGINX_AVAILABLE}/.${domain}.adopt.XXXXXX")" || return 1
    if ! vhost_render_full_config "$domain" "$type" "$has_tls" "$candidate" \
        "DOMAIN=${domain}" \
        "WEB_ROOT=${std_docroot}" \
        "ACCESS_LOG=$([[ "$access_log_mode" == off ]] && printf off || printf '%s/logs/access.log' "$target_dir")" \
        "ERROR_LOG=$([[ "$error_log_mode" == off ]] && printf off || printf '%s/logs/error.log' "$target_dir")" \
        "ACME_WEBROOT=${acme_webroot}" \
        "PHP_FPM_SOCKET=${php_socket}" \
        "UPSTREAM=${upstream}" \
        "REDIRECT_TARGET=${redirect_target}" \
        "SSL_CERTIFICATE=${ssl_cert}" \
        "SSL_CERTIFICATE_KEY=${ssl_key}" \
        "PARENT_DOMAIN=${parent}" \
        "ACCESS_LOG_MODE=${access_log_mode}" \
        "FORWARDED_FOR=${forwarded_for}" \
        "LOCAL_PATHS=${local_paths}" \
        "ERROR_LOG_MODE=${error_log_mode}" \
        "ALLOW_RULES=${allow_rules}" \
        "INTERCEPT_ERRORS=${intercept_errors}" \
        "MAX_BODY_SIZE=${max_body_size}" \
        "PROXY_TIMEOUT=${proxy_timeout}" \
        "PROXY_CACHE=${proxy_cache_mode}" \
        "WEBSOCKETS=${websockets}" \
        "WWW_MODE=${www_mode}" "INDEX_FILES=${index_files}" \
        "ROOT_RETURN=${root_return}" "AUTOINDEX=${autoindex_mode}" \
        "CUSTOM_HEADERS=${custom_headers}" "CHARSET=${charset_value}" \
        "EXACT_LOCATIONS=${exact_locations}" "DENY_SENSITIVE=${deny_sensitive}" \
        "DENY_HIDDEN=${deny_hidden}" "SERVER_TOKENS=${server_tokens_mode}" \
        "ERROR_PAGES=${error_pages}" "ERROR_ROOT=${error_root}" "ERROR_SNIPPET=${error_snippet}"; then
        rm -f -- "$candidate"
        return 1
    fi

    # Directives the stubs cannot represent are never silently dropped.
    # Intended normalization changes (underscored directory, standard
    # log and ACME paths) are rewritten in the comparison copy first so
    # they are not reported as lost.
    local compare_config=''
    compare_config="$(vhost_adopt_compare_config "$config_file" \
        "$old_root" "$std_docroot" \
        "${values[ACME_WEBROOT]}" "$acme_webroot" \
        "${values[ACCESS_LOG]}" "$access_log_mode" "$target_dir" \
        "${values[ERROR_LOG]}" "$forwarded_for" \
        "$intercept_errors" "$max_body_size" "$proxy_timeout" \
        "$websockets" "$error_log_mode" "$domain" "$www_mode")" || {
        rm -f -- "$candidate"
        return 1
    }
    unrepresentable="$(vhost_unrepresentable_lines "$compare_config" "$candidate")"
    rm -f -- "$compare_config"
    if [[ -n "$unrepresentable" ]]; then
        if [[ "$force" == true ]]; then
            ui_warning "The existing configuration contains directives the stubs cannot represent. They will be dropped:"
            printf '%s\n' "$unrepresentable"
        else
            ui_error "The existing configuration contains directives the stubs cannot represent:"
            printf '%s\n' "$unrepresentable"
            ui_error "Adopt refuses to drop them silently. Re-run with --force to drop them, or adjust the stubs first."
            rm -f -- "$candidate"
            return 1
        fi
    fi

    local type_note=''
    if [[ "$type" != "${values[TYPE]}" ]]; then
        type_note=" (detected: ${values[TYPE]})"
    fi
    ui_info "Adopt plan for ${domain}:"
    ui_info "  Type: ${type}${type_note}$([[ "$stub_custom" == true ]] && printf ' (custom stub, based on %s)' "$based_on"), TLS: $has_tls, State: $([[ "$was_enabled" == true ]] && printf 'enabled' || printf 'disabled')"
    ui_info "  Access log: $access_log_mode$([[ "$based_on" == proxy || "$based_on" == node ]] && printf ', X-Forwarded-For: %s' "$forwarded_for")"
    [[ -z "$local_paths" ]] || ui_info "  Local-only paths: $local_paths"
    [[ -z "$allow_rules" ]] || ui_info "  Allow rules: $allow_rules (main location returns 404)"
    if [[ "$based_on" == proxy || "$based_on" == node ]]; then
        ui_info "  Websockets: $websockets, Intercept errors: $intercept_errors, Max body: $max_body_size, Proxy timeout: ${proxy_timeout}s"
    fi
    ui_info "  Error log: $error_log_mode"
    if [[ "$site_dir" == "$target_dir" ]]; then
        ui_info "  Site directory: ${site_dir} (already standard)"
    elif [[ -d "$site_dir" ]]; then
        ui_info "  Site directory: ${site_dir} -> ${target_dir} (moved, content preserved)"
    else
        ui_info "  Site directory: ${target_dir} (created fresh; ${site_dir} does not exist)"
    fi
    if [[ "$access_log_mode" == on && -n "${values[ACCESS_LOG]}" && "${values[ACCESS_LOG]}" != "${target_dir}/logs/access.log" ]]; then
        if [[ "${values[ACCESS_LOG]}" == "${site_dir}/"* ]]; then
            ui_info "  Logs: move with the site directory to ${target_dir}/logs/"
        else
            ui_info "  Logs: ${values[ACCESS_LOG]} -> ${target_dir}/logs/access.log (existing log files stay at the old path)"
        fi
    fi
    ui_info "  Configuration diff:"
    diff_output="$(diff -u --label "${config_file} (current)" --label "${config_file} (re-rendered)" -- "$config_file" "$candidate" || true)"
    printf '%s\n' "$diff_output"

    if [[ "$yes" != true ]]; then
        ui_confirm "Adopt ${domain} and replace its configuration?" || {
            rm -f -- "$candidate"
            ui_info "Adopt of ${domain} cancelled."
            return 1
        }
    fi

    backup_dir="$(vhost_backup_dir "$domain")" || {
        rm -f -- "$candidate"
        return 1
    }
    vhost_backup_config "$domain" "$backup_dir" || {
        rm -f -- "$candidate"
        return 1
    }
    vhost_backup_site "$site_dir" "$backup_dir" || {
        rm -f -- "$candidate"
        return 1
    }
    ui_info "Backup: ${backup_dir}"

    # Replace the config first (nginx still serves the old one from
    # memory until reload), validate it, then move the directory, then
    # reload. On failure the config is restored and the directory is
    # moved back when it was moved.
    local config_mode config_owner config_group
    config_mode="$(stat -c '%a' "$config_file")"
    config_owner="$(stat -c '%u' "$config_file")"
    config_group="$(stat -c '%g' "$config_file")"
    chown "$config_owner:$config_group" "$candidate"
    chmod "$config_mode" "$candidate"
    mv -- "$candidate" "$config_file" || {
        ui_error "Unable to replace ${config_file}."
        return 1
    }
    # Move/create the site structure BEFORE validating: the rendered
    # config references target logs/, and nginx -t fails when the log
    # directory does not exist yet (redirect adopts hit exactly this).
    # Nested layout migration: an app directory whose public/ was the
    # document root (e.g. .../htmldocs/cms/public) becomes the new
    # htmldocs/ itself, so the app layout is preserved.
    move_dest="$target_dir"
    if [[ -n "$parent" && "$old_root" == "$site_dir/public" && -d "$site_dir" ]]; then
        move_dest="${target_dir}/htmldocs"
        ensure_web_readable_dir "$target_dir" || return 1
    fi
    if [[ "$site_dir" != "$target_dir" && -d "$site_dir" ]]; then
        mv -- "$site_dir" "$move_dest" || {
            cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
            nginx_test >/dev/null 2>&1 || true
            ui_error "Unable to move the site directory. The previous VHost was restored."
            return 1
        }
        moved_dir=true
    fi
    if ! vhost_ensure_site_structure "$target_dir" "$type"; then
        cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
        if [[ "$moved_dir" == true ]]; then
            mv -- "$move_dest" "$site_dir" 2>/dev/null || true
        fi
        nginx_test >/dev/null 2>&1 || true
        ui_error "Unable to create the site directory structure. The previous VHost was restored."
        return 1
    fi
    if ! vhost_validate_config "$domain"; then
        cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
        if [[ "$moved_dir" == true ]]; then
            mv -- "$move_dest" "$site_dir" 2>/dev/null || true
        fi
        nginx_test >/dev/null 2>&1 || true
        ui_error "Nginx rejected the adopted configuration. The previous VHost was restored."
        return 1
    fi
    if [[ "$was_enabled" == true ]] && ! nginx_reload; then
        cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
        if [[ "$moved_dir" == true ]]; then
            mv -- "$move_dest" "$site_dir" 2>/dev/null || true
        fi
        nginx_test >/dev/null 2>&1 && nginx_reload >/dev/null 2>&1 || true
        ui_error "Nginx reload failed. The previous VHost was restored."
        return 1
    fi
    ui_success "Adopted VHost ${domain} (type ${type}). Backup: ${backup_dir}"
}
