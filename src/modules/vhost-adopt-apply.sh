#!/usr/bin/env bash

# Adopt apply phase, split from vhost-adopt.sh by responsibility:
# renders the candidate config from the stubs, refuses (or with
# --force warns about) directives the stubs cannot represent, shows
# the plan and diff, and only after confirmation backs up, replaces
# the config, moves/creates the site directory, validates with
# nginx -t and reloads, restoring the previous VHost on failure.
#
# Called only from vhost_adopt(); reads and writes that function's
# locals through Bash dynamic scoping, exactly as the inline code
# did before the split. Return codes are vhost_adopt's return codes.

vhost_adopt_apply() {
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
        if [[ "$site_dir" == "$DEFAULT_WEB_ROOT"/* ]]; then
            refuse_symlink_components "$DEFAULT_WEB_ROOT" "$site_dir" "site directory" || return 1
        fi
        if [[ "$move_dest" == "$DEFAULT_WEB_ROOT"/* ]]; then
            refuse_symlink_components "$DEFAULT_WEB_ROOT" "$(dirname -- "$move_dest")" "target directory" || return 1
        fi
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
