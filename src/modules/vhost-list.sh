#!/usr/bin/env bash

# Listing and inspecting managed VHosts. Read-only: nothing here changes
# any file, and listing does not require root. A VHost counts as managed
# when its config in sites-available is a regular file carrying the
# `# NVM type:` marker; configs without the marker are not listed as
# rows, only counted as unmanaged.

# True when the VHost has an enable symlink pointing at its config.
vhost_is_enabled() {
    local domain="$1"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local enabled_link="${DEFAULT_NGINX_ENABLED}/${domain}.conf"
    [[ -L "$enabled_link" && -f "$config_file" ]] || return 1
    [[ "$(readlink -f -- "$enabled_link")" == "$(readlink -f -- "$config_file")" ]]
}

# True when the VHost config contains the managed TLS block.
vhost_has_ssl() {
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${1}.conf"
    [[ -f "$config_file" && ! -L "$config_file" ]] || return 1
    grep -q 'BEGIN NVM MANAGED TLS' "$config_file"
}

# Reads the redirect target from a redirect VHost config. The HTTP block
# of a TLS-enabled redirect VHost redirects to HTTPS first, so the
# `https://$host$request_uri` redirect is skipped and the real target
# (from the HTTPS block) is returned.
vhost_redirect_target() {
    local config_file="$1" target
    target="$(grep -E '^[[:space:]]*(location / \{ )?return 301 [^;]+;( \})?$' "$config_file" | grep -v -F 'https://$host$request_uri' | tail -n1 | sed -E 's/^[[:space:]]*(location \/ \{ )?return 301 //; s/;( \})?$//')"
    [[ -n "$target" ]] || return 1
    printf '%s' "$target"
}

# Lists managed VHosts: domain, type, enabled state, SSL state.
# Unmanaged configs in sites-available are counted and noted, not listed.
vhost_list() {
    local config_file domain type enabled ssl
    local managed_count=0 unmanaged_count=0
    printf '%-32s %-10s %-9s %-5s\n' 'DOMAIN' 'TYPE' 'ENABLED' 'SSL'
    for config_file in "${DEFAULT_NGINX_AVAILABLE}"/*.conf; do
        [[ -e "$config_file" ]] || continue
        domain="$(basename -- "$config_file" .conf)"
        if [[ -f "$config_file" && ! -L "$config_file" ]] && type="$(vhost_type_from_config "$config_file" 2>/dev/null)"; then
            if vhost_is_enabled "$domain"; then
                enabled='yes'
            else
                enabled='no'
            fi
            if vhost_has_ssl "$domain"; then
                ssl='yes'
            else
                ssl='no'
            fi
            printf '%-32s %-10s %-9s %-5s\n' "$domain" "$type" "$enabled" "$ssl"
            managed_count=$((managed_count + 1))
        else
            unmanaged_count=$((unmanaged_count + 1))
        fi
    done
    if [[ "$managed_count" -eq 0 ]]; then
        printf '%s\n' 'No managed VHosts found.'
    fi
    if [[ "$unmanaged_count" -gt 0 ]]; then
        ui_info "${unmanaged_count} configuration(s) in ${DEFAULT_NGINX_AVAILABLE} are not managed by this tool (no '# NVM type:' marker)."
    fi
}

# Shows the details of one managed VHost: config path, type, document
# root / upstream / redirect target / PHP-FPM socket, log paths, the
# marker-persisted server options (www mode, index, root return,
# autoindex, charset, custom headers, exact locations, deny rules,
# server tokens), SSL certificate state, enabled state. Read-only,
# changes nothing.
vhost_show() {
    local domain="$1"
    local config_file="${DEFAULT_NGINX_AVAILABLE}/${domain}.conf"
    local type docroot access_log error_log value certificate key_file certificate_dir
    validate_domain "$domain" || { ui_error "Invalid domain name: ${domain}"; return 1; }
    [[ -f "$config_file" && ! -L "$config_file" ]] || {
        ui_error "Managed VHost configuration not found: ${config_file}"
        return 1
    }
    type="$(vhost_type_from_config "$config_file")" || {
        ui_error "Configuration ${config_file} was not created by this tool (no '# NVM type:' marker). Only managed VHosts can be shown."
        return 1
    }

    local based_on="$type"
    printf '%-17s %s\n' 'Domain:' "$domain"
    printf '%-17s %s\n' 'Type:' "$type"
    if stub_is_builtin "$type"; then
        printf '%-17s %s\n' 'Stub:' 'builtin'
    elif vhost_stub_resolve "$type" 2>/dev/null; then
        based_on="$STUB_BASED_ON"
        printf '%-17s %s\n' 'Stub:' "custom (based on ${based_on}, extra: ${STUB_EXTRA})"
        printf '%-17s %s\n' 'Description:' "$STUB_DESCRIPTION"
    else
        printf '%-17s %s\n' 'Stub:' "custom (missing or invalid in $(custom_stubs_dir); see --list-stubs)"
    fi
    printf '%-17s %s\n' 'Configuration:' "$config_file"
    if vhost_is_enabled "$domain"; then
        printf '%-17s %s\n' 'State:' 'enabled'
    else
        printf '%-17s %s\n' 'State:' 'disabled'
    fi
    docroot="$(config_directive_value "$config_file" root)" || docroot='-'
    printf '%-17s %s\n' 'Document root:' "$docroot"
    access_log="$(config_directive_value "$config_file" access_log)" || access_log='-'
    printf '%-17s %s\n' 'Access log:' "$access_log"
    if [[ "$based_on" == proxy || "$based_on" == node ]]; then
        if grep -q -E '^# NVM forwarded-for: overwrite$' "$config_file"; then
            printf '%-17s %s\n' 'X-Forwarded-For:' 'overwrite'
        else
            printf '%-17s %s\n' 'X-Forwarded-For:' 'append'
        fi
        value="$(vhost_local_paths_from_markers "$config_file")"
        printf '%-17s %s\n' 'Local paths:' "${value:-none}"
        value="$(grep -E '^# NVM allow: ' "$config_file" | sed -E 's/^# NVM allow: //' | paste -sd';' - || true)"
        printf '%-17s %s\n' 'Allow rules:' "${value:-none}"
        printf '%-17s %s\n' 'Websockets:' "$(grep -q '^# NVM websockets: off$' "$config_file" && printf no || printf yes)"
        printf '%-17s %s\n' 'Proxy cache:' "$(grep -q '^# NVM proxy-cache: off$' "$config_file" && printf off || printf on)"
        printf '%-17s %s\n' 'Intercept errors:' "$(grep -q '^# NVM intercept-errors: off$' "$config_file" && printf off || printf on)"
        value="$(config_directive_value "$config_file" client_max_body_size)" || value=0
        printf '%-17s %s\n' 'Max body size:' "$value"
        value="$(config_directive_value "$config_file" proxy_read_timeout)" || value=3600s
        printf '%-17s %s\n' 'Proxy timeout:' "$value"
    fi
    error_log="$(config_directive_value "$config_file" error_log)" || error_log='-'
    printf '%-17s %s\n' 'Error log:' "$error_log"
    value="$(grep -m1 -E '^# NVM www-mode: ' "$config_file" | sed -E 's/^# NVM www-mode: //' || true)"
    printf '%-17s %s\n' 'WWW mode:' "${value:-none}"
    value="$(grep -m1 -E '^# NVM index: ' "$config_file" | sed -E 's/^# NVM index: //' || true)"
    [[ -n "$value" ]] || value="$(config_directive_value "$config_file" index)" || value='none'
    printf '%-17s %s\n' 'Index:' "$value"
    value="$(grep -m1 -E '^# NVM root-return: ' "$config_file" | sed -E 's/^# NVM root-return: //' || true)"
    printf '%-17s %s\n' 'Root return:' "${value:-none}"
    printf '%-17s %s\n' 'Autoindex:' "$(grep -q -E '^# NVM autoindex: on$|^[[:space:]]*autoindex[[:space:]]+on;' "$config_file" && printf on || printf off)"
    value="$(grep -m1 -E '^# NVM charset: ' "$config_file" | sed -E 's/^# NVM charset: //' || true)"
    [[ -n "$value" ]] || value="$(config_directive_value "$config_file" charset)" || value='none'
    printf '%-17s %s\n' 'Charset:' "$value"
    value="$(grep -E '^# NVM header: ' "$config_file" | sed -E 's/^# NVM header: //' | paste -sd';' - || true)"
    printf '%-17s %s\n' 'Custom headers:' "${value:-none}"
    value="$(grep -E '^# NVM exact-location: ' "$config_file" | sed -E 's/^# NVM exact-location: //' | paste -sd';' - || true)"
    printf '%-17s %s\n' 'Exact locations:' "${value:-none}"
    printf '%-17s %s\n' 'Deny sensitive:' "$(grep -q '^# NVM deny-sensitive: on$' "$config_file" && printf on || printf off)"
    value="$(grep -m1 -E '^# NVM deny-hidden: ' "$config_file" | sed -E 's/^# NVM deny-hidden: //' || true)"
    if [[ -z "$value" ]]; then
        case "$based_on" in
            static|php|laravel) value='on (stub default)' ;;
            *) value='off' ;;
        esac
    fi
    printf '%-17s %s\n' 'Deny hidden:' "$value"
    printf '%-17s %s\n' 'Server tokens:' "$(grep -q '^# NVM server-tokens: off$' "$config_file" && printf off || printf on)"
    value="$(grep -E '^# NVM error-page: ' "$config_file" | sed -E 's/^# NVM error-page: //' | paste -sd';' - || true)"
    printf '%-17s %s\n' 'Error pages:' "${value:-none}"
    value="$(grep -m1 -E '^# NVM error-root: ' "$config_file" | sed -E 's/^# NVM error-root: //' || true)"
    printf '%-17s %s\n' 'Error root:' "${value:-site root}"
    printf '%-17s %s\n' 'Error snippet:' "$(grep -q '^# NVM error-snippet: off$' "$config_file" && printf off || printf on)"
    value="$(logrotate_compress_setting 2>/dev/null)" || value='invalid (see --ensure-logrotate)'
    printf '%-17s %s\n' 'Logrotate compress:' "$value"
    case "$based_on" in
        proxy|node)
            value="$(config_directive_value "$config_file" proxy_pass)" || value='-'
            value="${value#http://}"
            printf '%-17s %s\n' 'Upstream:' "$value"
            ;;
        redirect)
            value="$(vhost_redirect_target "$config_file")" || value='-'
            printf '%-17s %s\n' 'Redirect target:' "$value"
            ;;
        php|laravel)
            value="$(config_directive_value "$config_file" fastcgi_pass)" || value='-'
            value="${value#unix:}"
            printf '%-17s %s\n' 'PHP-FPM socket:' "$value"
            ;;
    esac
    if vhost_has_ssl "$domain"; then
        printf '%-17s %s\n' 'SSL:' 'yes'
        certificate="$(config_directive_value "$config_file" ssl_certificate)" || certificate='-'
        if [[ "$certificate" != '-' ]]; then
            if [[ -s "$certificate" ]]; then
                printf '%-17s %s (present)\n' 'Certificate:' "$certificate"
            else
                printf '%-17s %s (missing)\n' 'Certificate:' "$certificate"
            fi
        else
            printf '%-17s %s\n' 'Certificate:' '-'
        fi
        key_file="$(config_directive_value "$config_file" ssl_certificate_key)" || key_file='-'
        if [[ "$key_file" != '-' ]]; then
            if [[ -s "$key_file" ]]; then
                printf '%-17s %s (present)\n' 'Private key:' "$key_file"
            else
                printf '%-17s %s (missing)\n' 'Private key:' "$key_file"
            fi
        else
            printf '%-17s %s\n' 'Private key:' '-'
        fi
    else
        printf '%-17s %s\n' 'SSL:' 'no (HTTP only)'
        # A certificate may already exist without being enabled: report
        # the directory --enable-ssl would use (exact name preferred,
        # highest -NNNN suffix otherwise) so the operator sees it.
        if certificate_dir="$(certbot_certificate_dir "$domain" 2>/dev/null)"; then
            printf '%-17s %s (not enabled)\n' 'Certificate:' "${certificate_dir}/fullchain.pem"
        fi
    fi
}
