#!/usr/bin/env bash

# Backups for VHost operations. Every destructive VHost operation
# (adopt, regenerate, delete) backs up first. Backups live under
# DEFAULT_BACKUP_ROOT (default /var/backups/nginx-vhost-generator) and
# are never deleted by the tool — restore them manually if needed.

# Creates a backup directory for a domain and prints its path.
# Usage: vhost_backup_dir DOMAIN
vhost_backup_dir() {
    local domain="$1" timestamp backup_dir
    timestamp="$(date +%Y%m%d-%H%M%S)"
    backup_dir="${DEFAULT_BACKUP_ROOT}/${domain}-${timestamp}"
    mkdir -p -- "$backup_dir" || {
        ui_error "Unable to create backup directory: ${backup_dir}"
        return 1
    }
    chmod 0700 "$backup_dir" || return 1
    printf '%s' "$backup_dir"
}

# Copies a VHost config file into a backup directory.
# Usage: vhost_backup_config DOMAIN BACKUP_DIR
vhost_backup_config() {
    local domain="$1" backup_dir="$2"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    [[ -f "$config_file" && ! -L "$config_file" ]] || {
        ui_error "Cannot back up missing configuration: ${config_file}"
        return 1
    }
    cp -p -- "$config_file" "${backup_dir}/${domain}.conf" || {
        ui_error "Unable to back up ${config_file}."
        return 1
    }
}

# Archives a site directory into a backup directory (tar.gz) and
# verifies the archive. Returns 0 when there is nothing to back up
# (no directory); refuses symlinked directories — backing up through
# a symlink could archive unrelated data.
# Usage: vhost_backup_site SITE_DIR BACKUP_DIR
vhost_backup_site() {
    local site_dir="$1" backup_dir="$2" archive
    [[ -e "$site_dir" || -L "$site_dir" ]] || return 0
    [[ -d "$site_dir" && ! -L "$site_dir" ]] || {
        ui_error "Refusing to back up a site path that is not a real directory: ${site_dir}"
        return 1
    }
    if [[ "$site_dir" == "$DEFAULT_WEB_ROOT"/* ]]; then
        refuse_symlink_components "$DEFAULT_WEB_ROOT" "$site_dir" "site directory" || return 1
    fi
    archive="${backup_dir}/site.tar.gz"
    tar -czf "$archive" -C "$(dirname -- "$site_dir")" "$(basename -- "$site_dir")" || {
        ui_error "Unable to back up site directory: ${site_dir}"
        return 1
    }
    tar -tzf "$archive" >/dev/null || {
        ui_error "Backup archive verification failed: ${archive}"
        return 1
    }
    chmod 0600 "$archive"
}
