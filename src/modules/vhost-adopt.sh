#!/usr/bin/env bash

# Adopting existing VHosts and re-rendering managed VHosts from stubs.
#
# --adopt reads a live (hand-written or Certbot-touched) config, renders
# the equivalent config from the stubs, shows the diff and replaces the
# config only after explicit confirmation. --regenerate re-renders
# managed VHosts the same way. --delete removes a VHost after
# confirmation, with a backup of config and site directory first.
#
# Certbot markers are normalized by adopt, never carried over: a config
# Certbot edited is re-rendered from the stubs (plain `return 301`,
# certificate lines in standard position after the log lines, no
# `# managed by Certbot` comments, no duplicate redirect). The diff
# shows every such change before anything is replaced.
#
# Directives the stubs cannot represent are never silently dropped:
# adopt refuses when the existing config contains them, unless
# --force is given (then they are listed as a warning and dropped).

# Writes a comment-stripped copy of a config to a temp file and prints
# its path. Full-line comments and trailing ` #...` comments are
# removed so Certbot markers never leak into extracted values.
# Caller must remove the temp file.
vhost_clean_config_copy() {
    local config_file="$1" clean
    clean="$(mktemp)" || return 1
    sed -E -e 's/^[[:space:]]*#.*$//' -e 's/[[:space:]]+#.*$//' "$config_file" > "$clean" || {
        rm -f -- "$clean"
        return 1
    }
    printf '%s' "$clean"
}

# Detects the VHost type of a (comment-stripped) config: proxy_pass
# means proxy, fastcgi_pass means php (or laravel when the document
# root ends in /htmldocs/public), a `return 301` location that is not
# the HTTPS redirect means redirect, otherwise static. Proxy and node
# cannot be told apart from a config, so node is never detected here —
# pass the type explicitly to adopt a node VHost.
vhost_detect_type() {
    local clean="$1" root
    if grep -q -E '^[[:space:]]*proxy_pass[[:space:]]+http://' "$clean"; then
        printf '%s' 'proxy'
        return 0
    fi
    if grep -q -E '^[[:space:]]*fastcgi_pass[[:space:]]+unix:' "$clean"; then
        root="$(config_directive_value "$clean" root)" || root=''
        if [[ "$root" == */htmldocs/public ]]; then
            printf '%s' 'laravel'
        else
            printf '%s' 'php'
        fi
        return 0
    fi
    if vhost_redirect_target "$clean" >/dev/null 2>&1; then
        printf '%s' 'redirect'
        return 0
    fi
    printf '%s' 'static'
}

# Reads the placeholder values of an existing config into an associative
# array (nameref): TYPE, HAS_TLS (true/false), DOCROOT, ACCESS_LOG,
# ERROR_LOG, ACME_WEBROOT, PHP_FPM_SOCKET, UPSTREAM, REDIRECT_TARGET,
# SSL_CERTIFICATE, SSL_CERTIFICATE_KEY. Values that do not apply to the
# type are empty.
# Usage: vhost_read_placeholders VALUES CONFIG_FILE DOMAIN
vhost_read_placeholders() {
    local -n _values="$1"
    local config_file="$2" domain="$3"
    local clean type docroot access_log error_log acme_webroot
    local php_socket='' upstream='' redirect_target=''
    local ssl_cert='' ssl_key='' has_tls=false
    clean="$(vhost_clean_config_copy "$config_file")" || return 1
    type="$(vhost_detect_type "$clean")" || {
        rm -f -- "$clean"
        return 1
    }
    docroot="$(config_directive_value "$clean" root)" || docroot=''
    access_log="$(config_directive_value "$clean" access_log)" || access_log=''
    error_log="$(config_directive_value "$clean" error_log)" || error_log=''
    acme_webroot="$(config_acme_webroot "$clean")" || acme_webroot=''
    if grep -q -E '^[[:space:]]*listen 443 ssl' "$clean"; then
        has_tls=true
        ssl_cert="$(config_directive_value "$clean" ssl_certificate)" || ssl_cert=''
        ssl_key="$(config_directive_value "$clean" ssl_certificate_key)" || ssl_key=''
    fi
    if [[ "$type" == php || "$type" == laravel ]]; then
        php_socket="$(config_directive_value "$clean" fastcgi_pass)" || php_socket=''
        if [[ -n "$php_socket" ]]; then
            if [[ "$php_socket" != unix:* ]]; then
                rm -f -- "$clean"
                ui_error "Cannot determine the PHP-FPM socket from ${config_file}."
                return 1
            fi
            php_socket="${php_socket#unix:}"
        fi
    fi
    if [[ "$type" == proxy || "$type" == node ]]; then
        upstream="$(config_directive_value "$clean" proxy_pass)" || upstream=''
        if [[ -n "$upstream" ]]; then
            upstream="${upstream#http://}"
            if ! validate_upstream "$upstream"; then
                rm -f -- "$clean"
                ui_error "Cannot determine a valid upstream from ${config_file}."
                return 1
            fi
        fi
    fi
    if [[ "$type" == redirect ]]; then
        redirect_target="$(vhost_redirect_target "$clean")" || redirect_target=''
        if [[ -n "$redirect_target" ]] && ! validate_redirect_target "$redirect_target"; then
            rm -f -- "$clean"
            ui_error "Cannot determine a valid redirect target from ${config_file}."
            return 1
        fi
    fi
    rm -f -- "$clean"
    _values[TYPE]="$type"
    _values[HAS_TLS]="$has_tls"
    _values[DOCROOT]="$docroot"
    _values[ACCESS_LOG]="$access_log"
    _values[ERROR_LOG]="$error_log"
    _values[ACME_WEBROOT]="$acme_webroot"
    _values[PHP_FPM_SOCKET]="$php_socket"
    _values[UPSTREAM]="$upstream"
    _values[REDIRECT_TARGET]="$redirect_target"
    _values[SSL_CERTIFICATE]="$ssl_cert"
    _values[SSL_CERTIFICATE_KEY]="$ssl_key"
}

# Normalizes a config for line comparison: drops Certbot's
# `if ($host ...) { return 301 ...; }` redirect block, strips
# full-line comments and trailing ` #...` comments, collapses
# whitespace, drops empty lines, and drops plain `listen 443 ssl;`
# lines (the stub renders them with http2, a known safe upgrade, not
# a lost directive). The result is a sorted list of unique lines.
vhost_normalize_config() {
    local config_file="$1"
    awk '
        /if[[:space:]]*\(\$host/ { skip=1; next }
        skip && /^[[:space:]]*\}/ { skip=0; next }
        !skip { print }
    ' "$config_file" |
    sed -E \
        -e 's/^[[:space:]]*#.*$//' \
        -e 's/[[:space:]]+#.*$//' |
    sed -E -e 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]+/ /g' |
    grep -v -E '^$' |
    grep -v -F -e 'listen 443 ssl;' -e 'listen [::]:443 ssl;' |
    sort -u
}

# Writes a copy of a config with literal string replacements applied
# (OLD1 -> NEW1, OLD2 -> NEW2, ...) and prints the temp file path.
# Adopt uses it to rewrite the old document root, ACME webroot and log
# paths to the new standard paths before comparing, so intended
# normalization changes are not reported as lost directives.
# Usage: vhost_rewrite_paths CONFIG_FILE OLD1 NEW1 [OLD2 NEW2 ...]
vhost_rewrite_paths() {
    local config_file="$1"
    shift
    local content old new result rest temp
    content="$(<"$config_file")"
    while [[ $# -ge 2 ]]; do
        old="$1"; new="$2"; shift 2
        if [[ -n "$old" && "$old" != "$new" ]]; then
            result=''; rest="$content"
            while [[ "$rest" == *"$old"* ]]; do
                result+="${rest%%"$old"*}${new}"
                rest="${rest#*"$old"}"
            done
            content="${result}${rest}"
        fi
    done
    temp="$(mktemp)" || return 1
    printf '%s' "$content" > "$temp" || {
        rm -f -- "$temp"
        return 1
    }
    printf '%s' "$temp"
}

# Prints the normalized lines of OLD_FILE that the rendered NEW_FILE
# does not contain — the directives the stubs cannot represent. Prints
# nothing when every line of the old config is represented.
# Usage: vhost_unrepresentable_lines OLD_FILE NEW_FILE
vhost_unrepresentable_lines() {
    local old_file="$1" new_file="$2"
    comm -23 <(vhost_normalize_config "$old_file") <(vhost_normalize_config "$new_file")
}

# Renders a full config (HTTP block + optional HTTPS block) from the
# stubs into OUTPUT, byte-identical to what --create followed by
# --enable-ssl produces. Arguments: DOMAIN TYPE HAS_TLS(true/false)
# OUTPUT, then placeholder assignments as KEY=value pairs.
vhost_render_full_config() {
    local domain="$1" type="$2" has_tls="$3" output="$4"
    shift 4
    local http_block https_block main_location redirect_location
    local -a placeholders=("$@")
    http_block="$(mktemp)" || return 1
    https_block="$(mktemp)" || return 1
    if [[ "$has_tls" == true ]]; then
        redirect_location="$(stub_render "$(vhost_https_redirect_location_path)" "${placeholders[@]}")" || {
            rm -f -- "$http_block" "$https_block"
            return 1
        }
        if ! stub_render "$(vhost_template_path "$type")" "${placeholders[@]}" "MAIN_LOCATION=${redirect_location}" > "$http_block"; then
            rm -f -- "$http_block" "$https_block"
            ui_error "Could not render the HTTP block from the stub."
            return 1
        fi
        main_location="$(stub_render "$(vhost_location_template_path "$type")" "${placeholders[@]}")" || {
            rm -f -- "$http_block" "$https_block"
            return 1
        }
        if ! stub_render "$(vhost_https_template_path "$type")" "${placeholders[@]}" "MAIN_LOCATION=${main_location}" > "$https_block"; then
            rm -f -- "$http_block" "$https_block"
            ui_error "Could not render the HTTPS block from the stub."
            return 1
        fi
        {
            printf '# NVM type: %s\n' "$type"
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
        {
            printf '# NVM type: %s\n' "$type"
            stub_render "$(vhost_template_path "$type")" "${placeholders[@]}" "MAIN_LOCATION=${main_location}"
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
    local site_dir="$1" type="$2"
    local log_dir="${site_dir}/logs"
    mkdir -p -- "$log_dir" || {
        ui_error "Unable to create ${log_dir}."
        return 1
    }
    case "$type" in
        proxy|node|redirect) ;;
        laravel)
            mkdir -p -- "${site_dir}/htmldocs/public" "${site_dir}/files" || {
                ui_error "Unable to create the VHost directory structure."
                return 1
            }
            chmod 0750 "${site_dir}/files"
            ;;
        *)
            mkdir -p -- "${site_dir}/htmldocs" "${site_dir}/files" || {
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
    if command_exists chown; then
        chown -R "${DEFAULT_WEB_OWNER}:${DEFAULT_WEB_GROUP}" "$site_dir" 2>/dev/null || true
    fi
}

# Takes over an existing VHost: reads the live config, re-renders it
# from the stubs, shows the plan and the diff, and replaces the config
# only after explicit confirmation.
# Usage: vhost_adopt DOMAIN [TYPE [EXTRA]] [--force] [--yes]
vhost_adopt() {
    local domain='' type_arg='' extra='' force=false yes=false arg
    local -a positionals=()
    for arg in "$@"; do
        case "$arg" in
            --force) force=true ;;
            --yes) yes=true ;;
            --*) ui_error "Unknown option for --adopt: ${arg}"; return 2 ;;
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
    local candidate backup_dir unrepresentable diff_output moved_dir=false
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
    if [[ -n "$type_arg" ]]; then
        case "$type_arg" in
            static|php|laravel|proxy|node|redirect) type="$type_arg" ;;
            *) ui_error "Unsupported VHost type: ${type_arg}"; return 1 ;;
        esac
        case "$type" in
            php|laravel)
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
            proxy|node)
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
        php_socket="${values[PHP_FPM_SOCKET]}"
        upstream="${values[UPSTREAM]}"
        redirect_target="${values[REDIRECT_TARGET]}"
    fi
    case "$type" in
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
                ui_error "Cannot determine the redirect target for ${domain}. Pass it explicitly: --adopt ${domain} redirect https://target/"
                return 1
            }
            ;;
    esac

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
    if [[ -z "$old_root" ]]; then
        if [[ -d "${DEFAULT_WEB_ROOT}/$(vhost_site_dir_name "$domain")" ]]; then
            site_dir="${DEFAULT_WEB_ROOT}/$(vhost_site_dir_name "$domain")"
        elif [[ -d "${DEFAULT_WEB_ROOT}/${domain}" ]]; then
            site_dir="${DEFAULT_WEB_ROOT}/${domain}"
        else
            site_dir="${DEFAULT_WEB_ROOT}/$(vhost_site_dir_name "$domain")"
        fi
    else
        site_dir="$(vhost_site_dir_from_root "$old_root")"
    fi
    target_dir="${DEFAULT_WEB_ROOT}/$(vhost_site_dir_name "$domain")"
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
        "ACCESS_LOG=${target_dir}/logs/access.log" \
        "ERROR_LOG=${target_dir}/logs/error.log" \
        "ACME_WEBROOT=${acme_webroot}" \
        "PHP_FPM_SOCKET=${php_socket}" \
        "UPSTREAM=${upstream}" \
        "REDIRECT_TARGET=${redirect_target}" \
        "SSL_CERTIFICATE=${ssl_cert}" \
        "SSL_CERTIFICATE_KEY=${ssl_key}"; then
        rm -f -- "$candidate"
        return 1
    fi

    # Directives the stubs cannot represent are never silently dropped.
    # Intended normalization changes (underscored directory, standard
    # log and ACME paths) are rewritten in the comparison copy first so
    # they are not reported as lost.
    local compare_config=''
    compare_config="$(vhost_rewrite_paths "$config_file" \
        "$old_root" "$std_docroot" \
        "${values[ACME_WEBROOT]}" "$acme_webroot" \
        "${values[ACCESS_LOG]}" "${target_dir}/logs/access.log" \
        "${values[ERROR_LOG]}" "${target_dir}/logs/error.log")" || {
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
    ui_info "  Type: ${type}${type_note}"
    ui_info "  TLS: $has_tls"
    ui_info "  State: $([[ "$was_enabled" == true ]] && printf 'enabled' || printf 'disabled')"
    if [[ "$site_dir" == "$target_dir" ]]; then
        ui_info "  Site directory: ${site_dir} (already standard)"
    elif [[ -d "$site_dir" ]]; then
        ui_info "  Site directory: ${site_dir} -> ${target_dir} (moved, content preserved)"
    else
        ui_info "  Site directory: ${target_dir} (created fresh; ${site_dir} does not exist)"
    fi
    if [[ -n "${values[ACCESS_LOG]}" && "${values[ACCESS_LOG]}" != "${target_dir}/logs/access.log" ]]; then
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
    if ! vhost_validate_config "$domain"; then
        cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
        nginx_test >/dev/null 2>&1 || true
        ui_error "Nginx rejected the adopted configuration. The previous VHost was restored."
        return 1
    fi
    if [[ "$site_dir" != "$target_dir" ]]; then
        if [[ -d "$site_dir" ]]; then
            mv -- "$site_dir" "$target_dir" || {
                cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
                nginx_test >/dev/null 2>&1 || true
                ui_error "Unable to move the site directory. The previous VHost was restored."
                return 1
            }
            moved_dir=true
        fi
    fi
    if ! vhost_ensure_site_structure "$target_dir" "$type"; then
        cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
        if [[ "$moved_dir" == true ]]; then
            mv -- "$target_dir" "$site_dir" 2>/dev/null || true
        fi
        nginx_test >/dev/null 2>&1 || true
        ui_error "Unable to create the site directory structure. The previous VHost was restored."
        return 1
    fi
    if [[ "$was_enabled" == true ]] && ! nginx_reload; then
        cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
        if [[ "$moved_dir" == true ]]; then
            mv -- "$target_dir" "$site_dir" 2>/dev/null || true
        fi
        nginx_test >/dev/null 2>&1 && nginx_reload >/dev/null 2>&1 || true
        ui_error "Nginx reload failed. The previous VHost was restored."
        return 1
    fi
    ui_success "Adopted VHost ${domain} (type ${type}). Backup: ${backup_dir}"
}

# Re-renders one managed VHost from the stubs. Shows the diff first;
# replaces only after confirmation (unless YES is true). Reports
# "already up to date" when nothing changed.
# Usage: vhost_regenerate_one DOMAIN YES(true/false)
vhost_regenerate_one() {
    local domain="$1" yes="$2"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local -A values
    local candidate backup_dir
    [[ -f "$config_file" && ! -L "$config_file" ]] || {
        ui_error "Managed VHost configuration not found: ${config_file}"
        return 1
    }
    vhost_type_from_config "$config_file" >/dev/null 2>&1 || {
        ui_error "Configuration ${config_file} was not created by this tool (no '# NVM type:' marker). Use --adopt to take it over."
        return 1
    }
    vhost_read_placeholders values "$config_file" "$domain" || {
        ui_error "Cannot read ${config_file}."
        return 1
    }
    candidate="$(mktemp "${DEFAULT_NGINX_AVAILABLE}/.${domain}.regen.XXXXXX")" || return 1
    if ! vhost_render_full_config "$domain" "${values[TYPE]}" "${values[HAS_TLS]}" "$candidate" \
        "DOMAIN=${domain}" \
        "WEB_ROOT=${values[DOCROOT]}" \
        "ACCESS_LOG=${values[ACCESS_LOG]}" \
        "ERROR_LOG=${values[ERROR_LOG]}" \
        "ACME_WEBROOT=${values[ACME_WEBROOT]}" \
        "PHP_FPM_SOCKET=${values[PHP_FPM_SOCKET]}" \
        "UPSTREAM=${values[UPSTREAM]}" \
        "REDIRECT_TARGET=${values[REDIRECT_TARGET]}" \
        "SSL_CERTIFICATE=${values[SSL_CERTIFICATE]}" \
        "SSL_CERTIFICATE_KEY=${values[SSL_CERTIFICATE_KEY]}"; then
        rm -f -- "$candidate"
        return 1
    fi
    if diff -q -- "$config_file" "$candidate" >/dev/null 2>&1; then
        rm -f -- "$candidate"
        ui_info "VHost ${domain} is already up to date."
        return 0
    fi
    ui_info "Changes for ${domain}:"
    diff -u --label "${config_file} (current)" --label "${config_file} (re-rendered)" -- "$config_file" "$candidate" || true
    if [[ "$yes" != true ]]; then
        ui_confirm "Replace the configuration of ${domain} with the re-rendered version?" || {
            rm -f -- "$candidate"
            ui_info "Regeneration of ${domain} cancelled."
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
    ui_info "Backup: ${backup_dir}/${domain}.conf"
    if ! vhost_replace_config "$domain" "$candidate" "${backup_dir}/${domain}.conf"; then
        return 1
    fi
    ui_success "Regenerated VHost ${domain}."
}

# Re-renders managed VHosts from the stubs; diff first, replace only
# after confirmation per VHost (or once with --yes).
# Usage: vhost_regenerate [DOMAIN|--all] [--yes]
vhost_regenerate() {
    local target='' yes=false arg
    local -a positionals=()
    for arg in "$@"; do
        case "$arg" in
            --yes) yes=true ;;
            --all) positionals+=(--all) ;;
            --*) ui_error "Unknown option for --regenerate: ${arg}"; return 2 ;;
            *) positionals+=("$arg") ;;
        esac
    done
    [[ "${#positionals[@]}" -le 1 ]] || { ui_error "Only one VHost or --all for --regenerate."; return 2; }
    target="${positionals[0]:-}"
    [[ -n "$target" ]] || { ui_error "--regenerate requires a domain or --all."; return 2; }
    require_root || return 1
    if [[ "$target" == --all ]]; then
        local config_file domain status=0 found=false
        for config_file in "${DEFAULT_NGINX_AVAILABLE}"/*.conf; do
            [[ -e "$config_file" ]] || continue
            domain="$(basename -- "$config_file" .conf)"
            vhost_type_from_config "$config_file" >/dev/null 2>&1 || continue
            found=true
            vhost_regenerate_one "$domain" "$yes" || status=1
        done
        [[ "$found" == true ]] || ui_info "No managed VHosts found."
        return "$status"
    fi
    validate_domain "$target" || { ui_error "Invalid domain name: ${target}"; return 1; }
    vhost_regenerate_one "$target" "$yes"
}

# Deletes a managed VHost after confirmation: disables it, backs up
# the config and the site directory, then removes both. The site
# directory must live under the web root and must not be a symlink.
# Unmanaged configurations are refused — remove them manually.
# Usage: vhost_delete DOMAIN [--yes]
vhost_delete() {
    local domain='' yes=false arg
    local -a positionals=()
    for arg in "$@"; do
        case "$arg" in
            --yes) yes=true ;;
            --*) ui_error "Unknown option for --delete: ${arg}"; return 2 ;;
            *) positionals+=("$arg") ;;
        esac
    done
    [[ "${#positionals[@]}" -le 1 ]] || { ui_error "Only one domain for --delete."; return 2; }
    domain="${positionals[0]:-}"
    [[ -n "$domain" ]] || { ui_error "--delete requires a domain."; return 2; }

    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${domain}.conf"
    local -A values
    local site_dir backup_dir was_enabled=false
    require_root || return 1
    validate_domain "$domain" || { ui_error "Invalid domain name: ${domain}"; return 1; }
    [[ -f "$config_file" && ! -L "$config_file" ]] || {
        ui_error "VHost configuration not found: ${config_file}"
        return 1
    }
    vhost_type_from_config "$config_file" >/dev/null 2>&1 || {
        ui_error "Configuration ${config_file} was not created by this tool (no '# NVM type:' marker). Refusing to delete an unmanaged VHost; remove it manually."
        return 1
    }
    vhost_read_placeholders values "$config_file" "$domain" || {
        ui_error "Cannot read ${config_file}."
        return 1
    }
    if [[ -n "${values[DOCROOT]}" ]]; then
        site_dir="$(vhost_site_dir_from_root "${values[DOCROOT]}")"
    else
        site_dir="${DEFAULT_WEB_ROOT}/$(vhost_site_dir_name "$domain")"
    fi
    case "$site_dir" in
        "${DEFAULT_WEB_ROOT}"/*) ;;
        *) ui_error "Refusing to delete: the site directory ${site_dir} is outside the web root."; return 1 ;;
    esac
    [[ "$site_dir" != "$DEFAULT_WEB_ROOT" ]] || {
        ui_error "Refusing to delete the web root itself."
        return 1
    }
    if [[ -e "$site_dir" && -L "$site_dir" ]]; then
        ui_error "Refusing to delete: the site directory is a symlink: ${site_dir}"
        return 1
    fi
    if [[ -L "$enabled_link" && "$(readlink -f -- "$enabled_link")" == "$(readlink -f -- "$config_file")" ]]; then
        was_enabled=true
    fi

    ui_info "Delete plan for ${domain} (type ${values[TYPE]}):"
    ui_info "  Configuration: ${config_file}"
    ui_info "  Site directory: ${site_dir}"
    ui_info "  State: $([[ "$was_enabled" == true ]] && printf 'enabled' || printf 'disabled')"
    ui_info "  A backup of the config and the site directory is created first."
    if [[ "$yes" != true ]]; then
        ui_confirm "Delete VHost ${domain} (configuration and site directory)?" || {
            ui_info "Delete of ${domain} cancelled."
            return 1
        }
    fi

    backup_dir="$(vhost_backup_dir "$domain")" || return 1
    vhost_backup_config "$domain" "$backup_dir" || return 1
    vhost_backup_site "$site_dir" "$backup_dir" || return 1
    ui_info "Backup: ${backup_dir}"

    if [[ "$was_enabled" == true ]] && ! vhost_disable "$domain"; then
        ui_error "Could not disable ${domain}; nothing was deleted."
        return 1
    fi
    rm -f -- "$config_file" || {
        ui_error "Unable to remove ${config_file}."
        return 1
    }
    if [[ -d "$site_dir" ]]; then
        rm -rf -- "$site_dir" || {
            ui_error "Unable to remove ${site_dir}. The configuration was already removed; restore it from ${backup_dir} if needed."
            return 1
        }
    fi
    if ! nginx_test; then
        ui_error "Nginx rejected the configuration after deletion. Restoring from ${backup_dir}."
        cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
        if [[ -f "${backup_dir}/site.tar.gz" ]]; then
            tar -xzf "${backup_dir}/site.tar.gz" -C "$(dirname -- "$site_dir")" || true
        fi
        if [[ "$was_enabled" == true ]]; then
            ln -sf -- "$config_file" "$enabled_link"
        fi
        nginx_test >/dev/null 2>&1 && nginx_reload >/dev/null 2>&1 || true
        return 1
    fi
    if [[ "$was_enabled" == true ]] && ! nginx_reload; then
        ui_error "Nginx reload failed after deletion. Restoring from ${backup_dir}."
        cp -p -- "${backup_dir}/${domain}.conf" "$config_file"
        if [[ -f "${backup_dir}/site.tar.gz" ]]; then
            tar -xzf "${backup_dir}/site.tar.gz" -C "$(dirname -- "$site_dir")" || true
        fi
        ln -sf -- "$config_file" "$enabled_link"
        nginx_test >/dev/null 2>&1 && nginx_reload >/dev/null 2>&1 || true
        return 1
    fi
    ui_success "Deleted VHost ${domain}. Backup: ${backup_dir}"
}
