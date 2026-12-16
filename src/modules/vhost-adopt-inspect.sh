#!/usr/bin/env bash

# Reading and classifying existing VHost configurations for --adopt,
# --regenerate and --delete. This module only inspects configs: it
# strips comments for value extraction, detects the VHost type, reads
# the placeholder values back out of a config and reports directives
# the stubs cannot represent. It never writes a VHost config.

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
# PARENT is read from the '# NVM parent:' marker when present.
# ACCESS_LOG_MODE (on|off) and FORWARDED_FOR (append|overwrite) are
# read from their '# NVM access-log:' / '# NVM forwarded-for:' markers
# when present (managed configs), otherwise detected from the
# directives themselves (`access_log off;`, X-Forwarded-For set to
# $remote_addr) so --adopt preserves them.
vhost_read_placeholders() {
    local -n _values="$1"
    local config_file="$2"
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
    local forwarded_detected=append
    if grep -q -E 'proxy_set_header[[:space:]]+X-Forwarded-For[[:space:]]+\$remote_addr;' "$clean"; then
        forwarded_detected=overwrite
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
    _values[PARENT]="$(grep -m1 -E '^# NVM parent: [A-Za-z0-9.-]+$' "$config_file" | sed -E 's/^# NVM parent: //' || true)"
    if grep -q -E '^# NVM access-log: off$' "$config_file" || [[ "$access_log" == off ]]; then
        _values[ACCESS_LOG_MODE]=off
    else
        _values[ACCESS_LOG_MODE]=on
    fi
    if grep -q -E '^# NVM forwarded-for: overwrite$' "$config_file" \
        || [[ "$forwarded_detected" == overwrite ]]; then
        _values[FORWARDED_FOR]=overwrite
    else
        _values[FORWARDED_FOR]=append
    fi
}

# Normalizes a config for line comparison: drops Certbot's
# `if ($host ...) { return 301 ...; }` redirect block, strips
# full-line comments and trailing ` #...` comments, collapses
# whitespace, drops empty lines, and drops plain `listen 443 ssl;`
# lines (the stub renders them with `http2 on;`, a known safe upgrade, not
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
    grep -v -F -e 'listen 443 ssl;' -e 'listen [::]:443 ssl;' -e 'listen 443 ssl http2;' -e 'listen [::]:443 ssl http2;' -e 'http2 on;' |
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

# Builds the adopt comparison copy: rewrites intended normalization
# changes (standard paths, access-log / X-Forwarded-For option modes)
# in the old config so they are not reported as lost directives.
# Option rewrites use full-line literals, never bare words.
# Usage: vhost_adopt_compare_config CONFIG OLD_ROOT STD_DOCROOT
#        ACME_OLD ACME_NEW ACCESS_OLD ACCESS_MODE(on|off) TARGET_DIR
#        ERROR_OLD FORWARDED_FOR(append|overwrite)
vhost_adopt_compare_config() {
    local config_file="$1" old_root="$2" std_docroot="$3"
    local acme_old="$4" acme_new="$5" access_old="$6" access_mode="$7"
    local target_dir="$8" error_old="$9" forwarded_for="${10}"
    local -a rewrites=(
        "$old_root" "$std_docroot"
        "$acme_old" "$acme_new"
        "$error_old" "${target_dir}/logs/error.log"
    )
    if [[ "$access_mode" == off ]]; then
        rewrites+=("$access_old" "off")
    elif [[ "$access_old" == off ]]; then
        rewrites+=("access_log off;" "access_log ${target_dir}/logs/access.log;")
    else
        rewrites+=("$access_old" "${target_dir}/logs/access.log")
    fi
    if [[ "$forwarded_for" == overwrite ]]; then
        rewrites+=('proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;' 'proxy_set_header X-Forwarded-For $remote_addr;')
    else
        rewrites+=('proxy_set_header X-Forwarded-For $remote_addr;' 'proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;')
    fi
    vhost_rewrite_paths "$config_file" "${rewrites[@]}"
}

# Prints the normalized lines of OLD_FILE that the rendered NEW_FILE
# does not contain — the directives the stubs cannot represent. Prints
# nothing when every line of the old config is represented.
# Usage: vhost_unrepresentable_lines OLD_FILE NEW_FILE
vhost_unrepresentable_lines() {
    local old_file="$1" new_file="$2"
    comm -23 <(vhost_normalize_config "$old_file") <(vhost_normalize_config "$new_file")
}

# Prints the sorted unique server_name entries of a config that do not
# belong to DOMAIN (the domain itself and its www alias belong; every
# other name means the file holds an additional VHost that adopt would
# silently drop). Prints nothing for a single-VHost file.
# Usage: vhost_foreign_server_names CONFIG_FILE DOMAIN
vhost_foreign_server_names() {
    local config_file="$1" domain="$2" clean
    clean="$(vhost_clean_config_copy "$config_file")" || return 1
    awk -v domain="$domain" '
        /^[[:space:]]*server_name[[:space:]]/ {
            sub(/^[[:space:]]*server_name[[:space:]]+/, "")
            sub(/;.*$/, "")
            for (i = 1; i <= NF; i++) {
                if ($i != domain && $i != "www." domain && "www." $i != domain) {
                    print $i
                }
            }
        }
    ' "$clean" | sort -u
    local rc=${PIPESTATUS[0]}
    rm -f -- "$clean"
    return "$rc"
}
