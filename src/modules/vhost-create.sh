#!/usr/bin/env bash

# Creates the document root path for a VHost type. Laravel serves from the
# public directory, static/PHP from htmldocs directly; proxy, node and
# redirect VHosts serve nothing, so their document root is the site
# directory itself (it only holds logs/).
vhost_docroot_for_type() {
    local site_dir="$1" type="$2" based_on
    based_on="$(vhost_effective_type "$type")" || return 1
    case "$based_on" in
        laravel) printf '%s/htmldocs/public' "$site_dir" ;;
        static|php) printf '%s/htmldocs' "$site_dir" ;;
        proxy|node|redirect) printf '%s' "$site_dir" ;;
    esac
}

# Reads the document root from a generated VHost configuration.
vhost_document_root() {
    local rc=0 domain="$1"
    config_directive_value "${DEFAULT_NGINX_AVAILABLE}/${domain}.conf" root
}

# Removes the directories and log files created for a failed VHost.
# Only empty directories are removed, so unrelated content is never deleted.
vhost_cleanup_new_site() {
    local site_dir="$1"
    rm -f -- "${site_dir}/logs/access.log" "${site_dir}/logs/error.log"
    rmdir -- "${site_dir}/htmldocs/public" "${site_dir}/htmldocs" "${site_dir}/logs" "${site_dir}/files" "$site_dir" 2>/dev/null || true
}

# Usage: vhost_create DOMAIN TYPE [EXTRA] [--parent PARENT_DOMAIN] [options]
# Options: --no-access-log|--access-log --no-error-log|--error-log and,
# proxy/node only: --forwarded-for, --local-path, --allow,
# --intercept-errors, --max-body-size, --proxy-timeout, --websockets.
vhost_create() {
    local domain="${1:-}" type="${2:-}" type_arg='' parent='' arg websockets=yes
    local access_log_mode error_log_mode forwarded_for local_paths allow_rules
    # shellcheck disable=SC2034
    local intercept_errors max_body_size proxy_timeout local_paths_given allow_rules_given proxy_cache_mode proxy_cache_given
    # shellcheck disable=SC2034
    local www_mode index_files root_return autoindex_mode custom_headers charset_value exact_locations deny_sensitive deny_hidden server_tokens_mode headers_given exact_given error_pages error_root error_snippet error_pages_given
    # shellcheck disable=SC2034
    vhost_option_defaults
    shift 2 2>/dev/null || true
    while [[ $# -gt 0 ]]; do
        arg="$1"; shift
        case "$arg" in
            --parent) parent="${1:-}"; shift 2>/dev/null || true ;;
            --*) rc=0; vhost_parse_option_arg "$arg" "${1:-}" || rc=$?
                if [[ $rc -eq 3 ]]; then shift 2>/dev/null || true
                elif [[ $rc -eq 2 ]]; then return 2
                elif [[ $rc -ne 0 ]]; then ui_error "Unknown option for --create: ${arg}"; return 2; fi ;;
            *) [[ -z "$type_arg" ]] && type_arg="$arg" || { ui_error "Too many arguments for --create."; return 2; } ;;
        esac
    done
    # Custom stub types follow their based-on builtin for every
    # generic behaviour; the marker keeps the custom name.
    local based_on extra_kind stub_custom
    vhost_stub_resolve "$type" || return 1
    based_on="$STUB_BASED_ON"; extra_kind="$STUB_EXTRA"; stub_custom="$STUB_CUSTOM"
    if [[ "$forwarded_for" == overwrite && "$based_on" != proxy && "$based_on" != node ]]; then
        ui_error "--forwarded-for overwrite only applies to proxy/node VHosts."
        return 2
    fi
    if [[ -n "$local_paths" && "$based_on" != proxy && "$based_on" != node ]]; then
        ui_error "--local-path only applies to proxy/node VHosts."
        return 2
    fi
    if [[ "$based_on" != proxy && "$based_on" != node ]] && { [[ -n "$allow_rules" ]] || [[ "$intercept_errors" == off ]] || [[ "$max_body_size" != 0 ]] || [[ "$proxy_timeout" != 3600 ]] || [[ "$websockets" == no ]] || [[ "$proxy_cache_mode" == off ]]; }; then
        ui_error "--allow/--intercept-errors/--max-body-size/--proxy-timeout/--websockets only apply to proxy/node VHosts."
        return 2
    fi
    if [[ -n "$root_return" && "$based_on" != static && "$based_on" != php && "$based_on" != laravel ]]; then
        ui_error "--root-return only applies to static/php/laravel VHosts."
        return 2
    fi
    if [[ -n "$index_files" && "$based_on" != static && "$based_on" != php && "$based_on" != laravel ]]; then
        ui_error "--index only applies to static/php/laravel VHosts."
        return 2
    fi
    local site_dir
    site_dir="$(vhost_site_dir_for "$domain" "$parent")" || {
        ui_error "--parent must be a parent domain of ${domain}: ${parent}"
        return 1
    }
    local docroot log_dir="${site_dir}/logs" private_dir="${site_dir}/files"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${domain}.conf"
    local template location_template temp_config
    local main_location php_socket='' upstream='' redirect_target='' acme_webroot=''
    local -a placeholders

    require_root || return 1
    validate_domain "$domain" || { ui_error "Invalid domain name: ${domain}"; return 1; }
    template="$(vhost_template_path "$type")" || return 1
    location_template="$(vhost_location_template_path "$type")" || return 1
    case "$extra_kind" in
        none)
            if [[ "$stub_custom" == true && -n "$type_arg" ]]; then
                ui_error "Custom stub '${type}' takes no EXTRA argument (extra: none)."
                return 2
            fi
            ;;
        socket) php_socket="$type_arg" ;;
        upstream)
            upstream="$type_arg"
            [[ -n "$upstream" ]] || { ui_error "Upstream host:port is required for ${type} VHosts."; return 1; }
            validate_upstream "$upstream" || { ui_error "Upstream must be host:port (port 1-65535): ${upstream}"; return 1; }
            ;;
        redirect)
            redirect_target="$type_arg"
            [[ -n "$redirect_target" ]] || { ui_error "Redirect target URL is required for redirect VHosts."; return 1; }
            validate_redirect_target "$redirect_target" || { ui_error "Redirect target must be an http(s) URL: ${redirect_target}"; return 1; }
            ;;
    esac
    [[ -f "$template" ]] || { ui_error "Template not found: ${template}"; return 1; }
    [[ -f "$location_template" ]] || { ui_error "Template not found: ${location_template}"; return 1; }
    [[ ! -e "$site_dir" && ! -L "$site_dir" ]] || { ui_error "Web directory already exists: ${site_dir}"; return 1; }
    [[ ! -e "$config_file" && ! -L "$config_file" ]] || { ui_error "Nginx configuration already exists: ${config_file}"; return 1; }
    [[ ! -e "$enabled_link" && ! -L "$enabled_link" ]] || { ui_error "Enabled configuration already exists: ${enabled_link}"; return 1; }

    if [[ "$extra_kind" == socket ]]; then
        if [[ -z "$php_socket" ]]; then
            if [[ -n "$DEFAULT_PHP_FPM_SOCKET" ]]; then
                php_socket="$DEFAULT_PHP_FPM_SOCKET"
            else
                ui_error "PHP-FPM socket is required for ${type} VHosts."
                return 1
            fi
        fi
        [[ "$php_socket" =~ ^/[A-Za-z0-9_./-]+$ ]] || {
            ui_error "PHP-FPM socket must be an absolute path containing only safe path characters."
            return 1
        }
    fi

    docroot="$(vhost_docroot_for_type "$site_dir" "$type")" || return 1

    # The ACME challenge location serves from the shared Certbot
    # webroot by default (node1 standard: /var/www/letsencrypt/);
    # CERTBOT_WEBROOT overrides it per invocation. Existing VHosts are
    # unaffected: --adopt and --regenerate keep the webroot read from
    # the existing config, so only newly created VHosts get the new
    # default.
    if [[ -n "${CERTBOT_WEBROOT:-}" ]]; then
        acme_webroot="$CERTBOT_WEBROOT"
    else
        acme_webroot="$DEFAULT_CERTBOT_WEBROOT"
    fi
    certbot_ensure_shared_webroot || true

    # The web root must stay traversable by the web server user even
    # under a restrictive umask; the Nginx config directories are
    # only read by the root master process and keep default modes.
    ensure_web_readable_dir "$DEFAULT_WEB_ROOT" || return 1
    mkdir -p -- "$DEFAULT_NGINX_AVAILABLE" "$DEFAULT_NGINX_ENABLED" || return 1
    [[ -d "$DEFAULT_WEB_ROOT" && ! -L "$DEFAULT_WEB_ROOT" ]] || { ui_error "Web root must be a real directory, not a symlink."; return 1; }
    [[ -d "$DEFAULT_NGINX_AVAILABLE" && ! -L "$DEFAULT_NGINX_AVAILABLE" ]] || { ui_error "Nginx sites-available must be a real directory, not a symlink."; return 1; }
    [[ -d "$DEFAULT_NGINX_ENABLED" && ! -L "$DEFAULT_NGINX_ENABLED" ]] || { ui_error "Nginx sites-enabled must be a real directory, not a symlink."; return 1; }

    # Nested subdomain layout: create the parent chain (parent site
    # dir + subdomains/) web-readable; never touch parent content.
    if [[ -n "$parent" ]]; then
        ensure_web_readable_dir "$(dirname -- "$site_dir")" || return 1
    fi
    if ! mkdir -m 0755 -- "$site_dir"; then
        ui_error "Unable to create web directory: ${site_dir}"
        return 1
    fi
    case "$based_on" in
        proxy|node|redirect)
            # Proxy-only VHosts have logs/ only (node1 standard).
            if ! mkdir -m 0755 -- "$log_dir"; then
                ui_error "Unable to create the VHost directory structure."
                vhost_cleanup_new_site "$site_dir"
                return 1
            fi
            ;;
        *)
            # Laravel serves from htmldocs/public, so htmldocs itself is created first.
            if [[ "$docroot" != "${site_dir}/htmldocs" ]] && ! mkdir -m 0755 -- "${site_dir}/htmldocs"; then
                ui_error "Unable to create the VHost directory structure."
                vhost_cleanup_new_site "$site_dir"
                return 1
            fi
            if ! mkdir -m 0755 -- "$docroot" "$log_dir" "$private_dir"; then
                ui_error "Unable to create the VHost directory structure."
                vhost_cleanup_new_site "$site_dir"
                return 1
            fi
            chmod 0750 "$private_dir"
            ;;
    esac

    : > "${log_dir}/access.log"
    : > "${log_dir}/error.log"
    chmod 0640 "${log_dir}/access.log" "${log_dir}/error.log"

    if command_exists chown; then
        chown -R "${DEFAULT_WEB_OWNER}:${DEFAULT_WEB_GROUP}" "$site_dir" || {
            ui_error "Unable to set ownership on ${site_dir}"
            vhost_cleanup_new_site "$site_dir"
            return 1
        }
    fi

    placeholders=(
        "PARENT_DOMAIN=${parent}"
        "DOMAIN=${domain}"
        "WEB_ROOT=${docroot}"
        "ACCESS_LOG=$([[ "$access_log_mode" == off ]] && printf off || printf '%s/access.log' "$log_dir")"
        "ERROR_LOG=$([[ "$error_log_mode" == off ]] && printf off || printf '%s/error.log' "$log_dir")"
        "ACME_WEBROOT=${acme_webroot}"
        "PHP_FPM_SOCKET=${php_socket}"
        "UPSTREAM=${upstream}"
        "REDIRECT_TARGET=${redirect_target}"
    )
    if ! temp_config="$(mktemp "${DEFAULT_NGINX_AVAILABLE}/.${domain}.XXXXXX")"; then
        vhost_cleanup_new_site "$site_dir"
        return 1
    fi
    placeholders+=(
        "ACCESS_LOG_MODE=${access_log_mode}" "FORWARDED_FOR=${forwarded_for}"
        "LOCAL_PATHS=${local_paths}" "ERROR_LOG_MODE=${error_log_mode}"
        "ALLOW_RULES=${allow_rules}" "INTERCEPT_ERRORS=${intercept_errors}"
        "MAX_BODY_SIZE=${max_body_size}" "PROXY_TIMEOUT=${proxy_timeout}" "PROXY_CACHE=${proxy_cache_mode}"
        "WEBSOCKETS=${websockets}" "SSL_CERTIFICATE=" "SSL_CERTIFICATE_KEY="
        "WWW_MODE=${www_mode}" "INDEX_FILES=${index_files}"
        "ROOT_RETURN=${root_return}" "AUTOINDEX=${autoindex_mode}"
        "CUSTOM_HEADERS=${custom_headers}" "CHARSET=${charset_value}"
        "EXACT_LOCATIONS=${exact_locations}" "DENY_SENSITIVE=${deny_sensitive}"
        "DENY_HIDDEN=${deny_hidden}" "SERVER_TOKENS=${server_tokens_mode}" \
        "ERROR_PAGES=${error_pages}" "ERROR_ROOT=${error_root}" "ERROR_SNIPPET=${error_snippet}"
    )
    if ! vhost_render_full_config "$domain" "$type" false "$temp_config" "${placeholders[@]}"; then
        rm -f -- "$temp_config"
        vhost_cleanup_new_site "$site_dir"
        return 1
    fi
    chmod 0644 "$temp_config"

    # A hard link makes the final config creation atomic and refuses to overwrite.
    if ! ln -- "$temp_config" "$config_file"; then
        rm -f -- "$temp_config"
        vhost_cleanup_new_site "$site_dir"
        ui_error "Configuration path appeared during creation; refusing to overwrite it."
        return 1
    fi
    rm -f -- "$temp_config"

    # Validate the new configuration while temporarily including it in Nginx.
    if ! ln -s -- "$config_file" "$enabled_link"; then
        rm -f -- "$config_file"
        vhost_cleanup_new_site "$site_dir"
        return 1
    fi
    if ! nginx_test; then
        rm -f -- "$enabled_link" "$config_file"
        vhost_cleanup_new_site "$site_dir"
        ui_error "Nginx rejected the generated configuration. Changes were rolled back."
        return 1
    fi
    rm -f -- "$enabled_link"

    # Log rotation for the new VHost's logs. Best effort only: creating
    # the VHost must not fail because rotation is not (yet) configured
    # (e.g. logrotate is not installed on this host).
    if logrotate_write_rule; then
        logrotate_binary_available || ui_warning "logrotate is not installed: logs for ${domain} will not be rotated until logrotate is installed."
    else
        ui_warning "Could not configure log rotation for ${domain}; the VHost was still created."
    fi

    if [[ "$stub_custom" == true ]]; then
        ui_success "Created ${type} VHost for ${domain} (custom stub, based on ${based_on})."
    else
        ui_success "Created ${type} VHost for ${domain}."
    fi
    ui_info "Document root: ${docroot}"
    case "$based_on" in
        static|php|laravel) ui_info "Private files: ${private_dir} (not exposed by the generated configuration)" ;;
    esac
    ui_info "Configuration: ${config_file} (created disabled)"
}
