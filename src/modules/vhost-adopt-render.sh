#!/usr/bin/env bash

# Rendering and safely replacing VHost configurations from the stubs.
# Shared by --adopt and --regenerate: render the full HTTP/HTTPS
# config byte-identically to --create plus --enable-ssl, validate it
# with nginx -t, replace the live config atomically with rollback to
# the caller's backup, and align the site directory structure.

# Renders a full config (HTTP block + optional HTTPS block) from the
# stubs into OUTPUT, byte-identical to what --create followed by
# --enable-ssl produces. Arguments: DOMAIN TYPE HAS_TLS(true/false)
# OUTPUT, then placeholder assignments as KEY=value pairs.
vhost_render_full_config() {
    local domain="$1" type="$2" has_tls="$3" output="$4"
    shift 4
    local http_block https_block main_location redirect_location parent='' ph
    local access_log_mode=on forwarded_for=append local_paths='' upstream=''
    local error_log_mode=on allow_rules='' intercept_errors=on
    local max_body_size=0 proxy_timeout=3600 websockets=yes proxy_cache_mode=on
    local www_mode index_files root_return autoindex_mode custom_headers
    local charset_value exact_locations deny_sensitive deny_hidden server_tokens_mode error_pages error_root error_snippet error_pages_given
    local headers_given exact_given
    vhost_server_option_defaults
    local ssl_cert='' ssl_key='' access_log_val='' error_log_val=''
    local -a placeholders=("$@")
    for ph in "${placeholders[@]}"; do
        case "$ph" in
            PARENT_DOMAIN=*) parent="${ph#PARENT_DOMAIN=}" ;;
            ACCESS_LOG_MODE=*) access_log_mode="${ph#ACCESS_LOG_MODE=}" ;;
            FORWARDED_FOR=*) forwarded_for="${ph#FORWARDED_FOR=}" ;;
            LOCAL_PATHS=*) local_paths="${ph#LOCAL_PATHS=}" ;;
            UPSTREAM=*) upstream="${ph#UPSTREAM=}" ;;
            ERROR_LOG_MODE=*) error_log_mode="${ph#ERROR_LOG_MODE=}" ;;
            ALLOW_RULES=*) allow_rules="${ph#ALLOW_RULES=}" ;;
            INTERCEPT_ERRORS=*) intercept_errors="${ph#INTERCEPT_ERRORS=}" ;;
            MAX_BODY_SIZE=*) max_body_size="${ph#MAX_BODY_SIZE=}" ;;
            PROXY_TIMEOUT=*) proxy_timeout="${ph#PROXY_TIMEOUT=}" ;;
            PROXY_CACHE=*) proxy_cache_mode="${ph#PROXY_CACHE=}" ;;
            WEBSOCKETS=*) websockets="${ph#WEBSOCKETS=}" ;;
            WWW_MODE=*) www_mode="${ph#WWW_MODE=}" ;;
            INDEX_FILES=*) index_files="${ph#INDEX_FILES=}" ;;
            ROOT_RETURN=*) root_return="${ph#ROOT_RETURN=}" ;;
            AUTOINDEX=*) autoindex_mode="${ph#AUTOINDEX=}" ;;
            CUSTOM_HEADERS=*) custom_headers="${ph#CUSTOM_HEADERS=}" ;;
            CHARSET=*) charset_value="${ph#CHARSET=}" ;;
            EXACT_LOCATIONS=*) exact_locations="${ph#EXACT_LOCATIONS=}" ;;
            DENY_SENSITIVE=*) deny_sensitive="${ph#DENY_SENSITIVE=}" ;;
            DENY_HIDDEN=*) deny_hidden="${ph#DENY_HIDDEN=}" ;;
            SERVER_TOKENS=*) server_tokens_mode="${ph#SERVER_TOKENS=}" ;;
            ERROR_PAGES=*) error_pages="${ph#ERROR_PAGES=}" ;;
            ERROR_ROOT=*) error_root="${ph#ERROR_ROOT=}" ;;
            ERROR_SNIPPET=*) error_snippet="${ph#ERROR_SNIPPET=}" ;;
            SSL_CERTIFICATE=*) ssl_cert="${ph#SSL_CERTIFICATE=}" ;;
            SSL_CERTIFICATE_KEY=*) ssl_key="${ph#SSL_CERTIFICATE_KEY=}" ;;
            ACCESS_LOG=*) access_log_val="${ph#ACCESS_LOG=}" ;;
            ERROR_LOG=*) error_log_val="${ph#ERROR_LOG=}" ;;
        esac
    done
    http_block="$(mktemp)" || return 1
    https_block="$(mktemp)" || return 1
    if [[ "$has_tls" == true ]]; then
        redirect_location="$(stub_render "$(vhost_https_redirect_location_path)" "${placeholders[@]}")" || {
            rm -f -- "$http_block" "$https_block"
            return 1
        }
        local canonical http_content
        canonical="$(vhost_canonical_name "$domain" "$www_mode")"
        redirect_location="${redirect_location/\$host/${canonical}}"
        http_content="$(stub_render "$(vhost_template_path "$type")" "${placeholders[@]}" "MAIN_LOCATION=${redirect_location}")" || {
            rm -f -- "$http_block" "$https_block"
            ui_error "Could not render the HTTP block from the stub."
            return 1
        }
        # HTTP redirect block: both names answer, canonical target.
        if [[ "$www_mode" != none ]]; then
            local bare="${domain#www.}"
            http_content="${http_content/server_name ${domain};/server_name ${bare} www.${bare};}"
        fi
        http_content="$(printf '%s\n' "$http_content" | grep -v -E '^    index ' | awk '/location ~ \/\\\./ {skip=1; next} skip && /^    }$/ {skip=0; next} !skip')"
        printf '%s\n' "$http_content" > "$http_block"

        main_location="$(stub_render "$(vhost_location_template_path "$type")" "${placeholders[@]}")" || {
            rm -f -- "$http_block" "$https_block"
            return 1
        }
        main_location="$(vhost_apply_proxy_options "$main_location" "$upstream" "$forwarded_for" "$websockets" "$intercept_errors" "$max_body_size" "$proxy_timeout" "$local_paths" "$allow_rules")"
        local https_content
        https_content="$(stub_render "$(vhost_https_template_path "$type")" "${placeholders[@]}" "MAIN_LOCATION=${main_location}")" || {
            rm -f -- "$http_block" "$https_block"
            ui_error "Could not render the HTTPS block from the stub."
            return 1
        }
        https_content="$(vhost_apply_server_options "$https_content" "$domain" "$type")"
        printf '%s\n' "$https_content" > "$https_block"
        vhost_www_redirect_block "$domain" "$www_mode" true "$ssl_cert" "$ssl_key" "$access_log_val" "$error_log_val" >> "$https_block"

        {
            printf '# NVM type: %s\n' "$type"
            [[ -z "$parent" ]] || printf '# NVM parent: %s\n' "$parent"
            vhost_print_option_markers "$access_log_mode" "$forwarded_for" "$local_paths" "$intercept_errors" "$allow_rules" "$max_body_size" "$websockets" "$proxy_timeout" "$error_log_mode"
            cat "$http_block"
            printf '\n# BEGIN NVM MANAGED HTTPS SERVER\n'
            cat "$https_block"
            printf '\n# END NVM MANAGED HTTPS SERVER\n'
        } > "$output" || {
            rm -f -- "$http_block" "$https_block"
            return 1
        }
    else
        main_location="$(stub_render "$(vhost_location_template_path "$type")" "${placeholders[@]}")" || {
            rm -f -- "$http_block" "$https_block"
            return 1
        }
        main_location="$(vhost_apply_proxy_options "$main_location" "$upstream" "$forwarded_for" "$websockets" "$intercept_errors" "$max_body_size" "$proxy_timeout" "$local_paths" "$allow_rules")"
        {
            printf '# NVM type: %s\n' "$type"
            [[ -z "$parent" ]] || printf '# NVM parent: %s\n' "$parent"
            vhost_print_option_markers "$access_log_mode" "$forwarded_for" "$local_paths" "$intercept_errors" "$allow_rules" "$max_body_size" "$websockets" "$proxy_timeout" "$error_log_mode"
            local http_serve
            http_serve="$(stub_render "$(vhost_template_path "$type")" "${placeholders[@]}" "MAIN_LOCATION=${main_location}")" || return 1
            http_serve="$(vhost_apply_server_options "$http_serve" "$domain" "$type")"
            printf '%s\n' "$http_serve"
            vhost_www_redirect_block "$domain" "$www_mode" false '' '' "$access_log_val" "$error_log_val"
        } > "$output" || {
            rm -f -- "$http_block" "$https_block"
            return 1
        }
    fi
    rm -f -- "$http_block" "$https_block"
}

# Validates a VHost config with nginx -t, temporarily enabling it when
# it is disabled (like --create does). Restores the disabled state.
# Usage: vhost_validate_config DOMAIN
vhost_validate_config() {
    local domain="$1"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${domain}.conf"
    if [[ -L "$enabled_link" && "$(readlink -f -- "$enabled_link")" == "$(readlink -f -- "$config_file")" ]]; then
        nginx_test
        return $?
    fi
    mkdir -p -- "$DEFAULT_NGINX_ENABLED" || {
        ui_error "Unable to create ${DEFAULT_NGINX_ENABLED}."
        return 1
    }
    ln -s -- "$config_file" "$enabled_link" || {
        ui_error "Unable to enable ${domain} for validation."
        return 1
    }
    if nginx_test; then
        rm -f -- "$enabled_link"
        return 0
    fi
    rm -f -- "$enabled_link"
    return 1
}

# Atomically replaces a VHost config with a rendered candidate,
# preserving mode/owner, validating with nginx -t and reloading when
# the VHost is enabled. On failure the BACKUP_FILE is restored.
# BACKUP_FILE must be a copy of the current config made by the caller.
# Usage: vhost_replace_config DOMAIN CANDIDATE BACKUP_FILE
vhost_replace_config() {
    local domain="$1" candidate="$2" backup_file="$3"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${domain}.conf"
    local config_mode config_owner config_group was_enabled=false
    config_mode="$(stat -c '%a' "$config_file")"
    config_owner="$(stat -c '%u' "$config_file")"
    config_group="$(stat -c '%g' "$config_file")"
    if [[ -L "$enabled_link" && "$(readlink -f -- "$enabled_link")" == "$(readlink -f -- "$config_file")" ]]; then
        was_enabled=true
    fi
    chown "$config_owner:$config_group" "$candidate"
    chmod "$config_mode" "$candidate"
    mv -- "$candidate" "$config_file" || {
        ui_error "Unable to replace ${config_file}."
        return 1
    }
    if [[ "$was_enabled" == false ]]; then
        if ! vhost_validate_config "$domain"; then
            cp -p -- "$backup_file" "$config_file"
            nginx_test >/dev/null 2>&1 || true
            ui_error "Nginx rejected the new configuration. The previous VHost was restored."
            return 1
        fi
    else
        if ! nginx_test; then
            cp -p -- "$backup_file" "$config_file"
            nginx_test >/dev/null 2>&1 || true
            ui_error "Nginx rejected the new configuration. The previous VHost was restored."
            return 1
        fi
        if ! nginx_reload; then
            cp -p -- "$backup_file" "$config_file"
            nginx_test >/dev/null 2>&1 && nginx_reload >/dev/null 2>&1 || true
            ui_error "Nginx reload failed. The previous VHost was restored."
            return 1
        fi
    fi
}

# Derives the site directory from a document root: strips a trailing
# /htmldocs or /htmldocs/public; anything else is the site directory
# itself (proxy-style configs use the site directory as document root).
vhost_site_dir_from_root() {
    local root="$1"
    if [[ "$root" == */htmldocs/public ]]; then
        printf '%s' "${root%/htmldocs/public}"
    elif [[ "$root" == */htmldocs ]]; then
        printf '%s' "${root%/htmldocs}"
    else
        printf '%s' "$root"
    fi
}

# Refuses site directories that must never be moved or deleted: system
# paths and the web root itself.
vhost_site_dir_is_safe() {
    local site_dir="$1"
    case "$site_dir" in
        /|/var|/var/www|/etc|/usr|/srv|/home|/root|/tmp|/var/log|/var/lib|"$DEFAULT_WEB_ROOT")
            return 1
            ;;
    esac
    [[ -n "$site_dir" ]]
}

# Creates the standard directory structure of a site directory for a
# type: logs/ always; htmldocs/ (+ public/ for Laravel) and files/ for
# serving types. Proxy-only VHosts keep logs/ only. Creates empty log
# files when missing and sets ownership like --create does.
vhost_ensure_site_structure() {
    local site_dir="$1" type="$2" based_on
    based_on="$(vhost_effective_type "$type")" || return 1
    local log_dir="${site_dir}/logs"
    mkdir -p -- "$log_dir" || {
        ui_error "Unable to create ${log_dir}."
        return 1
    }
    case "$based_on" in
        proxy|node|redirect) ;;
        laravel)
            ensure_web_readable_dir "$site_dir" || return 1
            ensure_web_readable_dir "${site_dir}/htmldocs" || return 1
            ensure_web_readable_dir "${site_dir}/htmldocs/public" || return 1
            mkdir -p -- "${site_dir}/files" || {
                ui_error "Unable to create the VHost directory structure."
                return 1
            }
            chmod 0750 "${site_dir}/files"
            ;;
        *)
            ensure_web_readable_dir "$site_dir" || return 1
            ensure_web_readable_dir "${site_dir}/htmldocs" || return 1
            mkdir -p -- "${site_dir}/files" || {
                ui_error "Unable to create the VHost directory structure."
                return 1
            }
            chmod 0750 "${site_dir}/files"
            ;;
    esac
    # Existing log files are kept (they may have moved here with the
    # site directory); only missing ones are created.
    [[ -f "${log_dir}/access.log" ]] || : > "${log_dir}/access.log" 2>/dev/null || true
    [[ -f "${log_dir}/error.log" ]] || : > "${log_dir}/error.log" 2>/dev/null || true
    chmod 0640 "${log_dir}/access.log" "${log_dir}/error.log" 2>/dev/null || true
    # Never chown -R existing content: adopt moves live apps whose
    # ownership/permissions (e.g. Laravel storage) must be preserved;
    # recursively resetting them caused HTTP 500 after a nested move.
    # Only the log directory/files created here get the web owner.
    if command_exists chown; then
        chown "${DEFAULT_WEB_OWNER}:${DEFAULT_WEB_GROUP}" "$log_dir" 2>/dev/null || true
        chown "${DEFAULT_WEB_OWNER}:${DEFAULT_WEB_GROUP}" "${log_dir}/access.log" "${log_dir}/error.log" 2>/dev/null || true
    fi
    vhost_clear_laravel_caches "$site_dir" "$type"

}

# After moving a Laravel app, cached config/routes/views in
# bootstrap/cache may embed absolute paths of the old location and
# cause HTTP 500. Removing the generated cache files is safe: they
# are rebuilt on the next request. Only known generated files, only
# inside a real Laravel tree (artisan + bootstrap/cache).
vhost_clear_laravel_caches() {
    local site_dir="$1" type="$2" app_dir cache_dir f based_on
    based_on="$(vhost_effective_type "$type" 2>/dev/null || printf '%s' "$type")"
    [[ "$based_on" == laravel ]] || return 0
    for app_dir in "${site_dir}/htmldocs" "$site_dir"; do
        cache_dir="${app_dir}/bootstrap/cache"
        [[ -f "${app_dir}/artisan" && -d "$cache_dir" && ! -L "$cache_dir" ]] || continue
        for f in config.php routes-v7.php routes.php events.php services.php packages.php; do
            [[ -f "${cache_dir}/${f}" && ! -L "${cache_dir}/${f}" ]] && rm -f -- "${cache_dir}/${f}"
        done
    done
    return 0
}
