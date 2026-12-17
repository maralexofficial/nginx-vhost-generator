#!/usr/bin/env bash
# Config replacement and site structure (split from vhost-adopt-render.sh).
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
    # Never create/chmod/chown through symlinks: a compromised app
    # could point logs/ or logs/access.log at system files and adopt
    # (running as root) would chmod/chown the target.
    refuse_symlink_components "$DEFAULT_WEB_ROOT" "$site_dir" "site directory" || return 1
    local _sub
    for _sub in logs htmldocs htmldocs/public files; do
        if [[ -L "${site_dir}/${_sub}" ]]; then
            ui_error "Refusing: site structure path is a symlink: ${site_dir}/${_sub}"
            return 1
        fi
    done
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
            [[ -d "${site_dir}/files" && ! -L "${site_dir}/files" ]] && chmod 0750 "${site_dir}/files"
            ;;
        *)
            ensure_web_readable_dir "$site_dir" || return 1
            ensure_web_readable_dir "${site_dir}/htmldocs" || return 1
            mkdir -p -- "${site_dir}/files" || {
                ui_error "Unable to create the VHost directory structure."
                return 1
            }
            [[ -d "${site_dir}/files" && ! -L "${site_dir}/files" ]] && chmod 0750 "${site_dir}/files"
            ;;
    esac
    # Existing log files are kept (they may have moved here with the
    # site directory); only missing ones are created.
    local _log
    for _log in access.log error.log; do
        if [[ -L "${log_dir}/${_log}" || ( -e "${log_dir}/${_log}" && ! -f "${log_dir}/${_log}" ) ]]; then
            ui_error "Refusing: log path is not a regular file: ${log_dir}/${_log}"
            return 1
        fi
        [[ -f "${log_dir}/${_log}" ]] || : > "${log_dir}/${_log}" 2>/dev/null || true
        [[ -f "${log_dir}/${_log}" && ! -L "${log_dir}/${_log}" ]] && chmod 0640 "${log_dir}/${_log}" 2>/dev/null || true
    done
    # Never chown -R existing content: adopt moves live apps whose
    # ownership/permissions (e.g. Laravel storage) must be preserved;
    # recursively resetting them caused HTTP 500 after a nested move.
    # Only the log directory/files created here get the web owner.
    if command_exists chown; then
        [[ -d "$log_dir" && ! -L "$log_dir" ]] && chown "${DEFAULT_WEB_OWNER}:${DEFAULT_WEB_GROUP}" "$log_dir" 2>/dev/null || true
        for _log in access.log error.log; do
            [[ -f "${log_dir}/${_log}" && ! -L "${log_dir}/${_log}" ]] && chown "${DEFAULT_WEB_OWNER}:${DEFAULT_WEB_GROUP}" "${log_dir}/${_log}" 2>/dev/null || true
        done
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
