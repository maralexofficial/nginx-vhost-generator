#!/usr/bin/env bash

# Site directory preparation for --create: document-root derivation,
# cleanup of a failed creation, and creating the directory structure
# (web-readable parents, logs/, files/, ownership). The create flow
# itself lives in vhost-create.sh; vhost_create_site_dirs uses the
# caller's locals (domain, parent, based_on, site_dir, docroot,
# log_dir, private_dir) through Bash dynamic scoping, exactly as the
# inline code did before the split.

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

# Creates the web/nginx directories and the site structure.
vhost_create_site_dirs() {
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

}
