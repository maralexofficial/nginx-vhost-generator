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
        if [[ "$root" == */htmldocs/public || "$root" == */public ]]; then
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
# $remote_addr) so --adopt preserves them. LOCAL_PATHS (space-separated)
# likewise comes from '# NVM local-path:' markers or from detected
# exact-match loopback-only location blocks.
vhost_read_placeholders() {
    local -n _values="$1"
    local config_file="$2"
    local clean type docroot access_log error_log acme_webroot
    local php_socket='' upstream='' redirect_target=''
    local ssl_cert='' ssl_key='' has_tls=false
    clean="$(vhost_clean_config_copy "$config_file")" || return 1
    type="$(vhost_type_from_config "$config_file" 2>/dev/null || vhost_detect_type "$clean")" || {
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
    local local_detected='' allow_detected='' max_body_detected=0 timeout_detected=3600
    local_detected="$(vhost_detect_local_paths "$clean")"
    allow_detected="$(vhost_detect_allow_rules "$clean")"
    max_body_detected="$(config_directive_value "$clean" client_max_body_size)" || max_body_detected=0
    validate_max_body_size "$max_body_detected" || max_body_detected=0
    timeout_detected="$(config_directive_value "$clean" proxy_read_timeout)" || timeout_detected=3600
    timeout_detected="$(validate_proxy_timeout "$timeout_detected")" || timeout_detected=3600
    local forwarded_detected=append
    if grep -q -E 'proxy_set_header[[:space:]]+X-Forwarded-For[[:space:]]+\$remote_addr;' "$clean"; then
        forwarded_detected=overwrite
    fi
    local www_detected=none index_detected='' charset_detected='' root_return_detected=''
    local headers_detected='' exact_detected='' server_names_all canonical_guess=''
    server_names_all="$(grep -E '^[[:space:]]*server_name[[:space:]]' "$clean" | sed -E 's/^[[:space:]]*server_name[[:space:]]+//; s/;.*$//' | tr ' ' '\n' | sort -u | paste -sd' ' -)"
    if grep -q -E "^# NVM www-mode: (alias|to-www|to-apex)$" "$config_file"; then
        www_detected="$(grep -m1 -E '^# NVM www-mode:' "$config_file" | sed -E 's/^# NVM www-mode: //')"
    elif [[ " $server_names_all " == *" $3 "* && " $server_names_all " == *" www.$3 "* ]]; then
        # Both names present: redirect block decides canonical.
        if grep -q -E "return 301 https://www\.$3" "$clean" && grep -q -E "server_name www\.$3;" "$clean"; then
            www_detected=to-www
        elif grep -q -E "return 301 https://$3" "$clean" && grep -q -E "server_name $3;" "$clean" && grep -q -E "server_name www\.$3;" "$clean"; then
            www_detected=to-apex
        else
            www_detected=alias
        fi
    elif [[ " $server_names_all " == *" www.$3 "* ]]; then
        www_detected=to-www
    fi
    index_detected="$(config_directive_value "$clean" index)" || index_detected=''
    charset_detected="$(config_directive_value "$clean" charset)" || charset_detected=''
    root_return_detected="$(awk '/^[[:space:]]*location \/ \{$/{inb=1;next} inb && /return [0-9]{3};/{match($0,/[0-9]{3}/); print substr($0,RSTART,3); exit} inb && /^    }$/{inb=0}' "$clean")"
    headers_detected="$(grep -E '^[[:space:]]*add_header[[:space:]]' "$clean" | sed -E 's/^[[:space:]]*add_header[[:space:]]+//; s/[[:space:]]+always;$//; s/;$//' | sed -E -e 's/^([^ ]+) "(.*)"$/\1: \2/' -e 't' -e 's/^([^ ]+) (.*)$/\1: \2/' | sort -u | paste -sd$'\n' -)"
    local error_pages_detected='' error_root_detected=''
    error_pages_detected="$(grep -E '^[[:space:]]*error_page[[:space:]]' "$clean" | sed -E 's/^[[:space:]]*error_page[[:space:]]+//; s/;$//; s# /# =/#' | sort -u | paste -sd$'\n' -)"
    error_root_detected="$(awk '
        /^[[:space:]]*location[[:space:]]+=[[:space:]]+\/[^[:space:]{]+[[:space:]]*\{/ { inb=1; internal=0; r=""; next }
        inb && /internal;/ { internal=1 }
        inb && /^[[:space:]]*root[[:space:]]/ { r=$2; sub(/;$/,"",r) }
        inb && /^[[:space:]]*\}/ { if (internal && r != "") { print r; exit } inb=0 }
    ' "$clean")"
    exact_detected="$(awk '
        /^[[:space:]]*location[[:space:]]+=[[:space:]]+\/[^[:space:]{]+[[:space:]]*\{/ { path=$3; inb=1; mime=""; next }
        inb && /default_type[[:space:]]/ { mime=$2; sub(/;$/,"",mime) }
        inb && /^[[:space:]]*\}/ { if (mime != "") print path " " mime; inb=0 }
    ' "$clean" | sort -u | paste -sd$'\n' -)"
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
    _values[LOCAL_PATHS]="$(vhost_local_paths_from_markers "$config_file")"
    [[ -n "${_values[LOCAL_PATHS]}" ]] || _values[LOCAL_PATHS]="$local_detected"
    if grep -q -E '^# NVM error-log: off$' "$config_file" || [[ "$error_log" == off ]]; then
        _values[ERROR_LOG_MODE]=off
    else
        _values[ERROR_LOG_MODE]=on
    fi
    if grep -q -E '^# NVM intercept-errors: off$' "$config_file" \
        || grep -q -E '^[[:space:]]*proxy_intercept_errors[[:space:]]+off;' "$config_file"; then
        _values[INTERCEPT_ERRORS]=off
    else
        _values[INTERCEPT_ERRORS]=on
    fi
    _values[ALLOW_RULES]="$(grep -E '^# NVM allow: [A-Z]+ (=/[^[:space:]]+|/[^[:space:]]+/)$' "$config_file" | sed -E 's/^# NVM allow: //' | paste -sd';' - || true)"
    [[ -n "${_values[ALLOW_RULES]}" ]] || _values[ALLOW_RULES]="$allow_detected"
    _values[MAX_BODY_SIZE]="$(grep -m1 -E '^# NVM max-body-size: [0-9]+[kKmMgG]?$' "$config_file" | sed -E 's/^# NVM max-body-size: //' || true)"
    [[ -n "${_values[MAX_BODY_SIZE]}" ]] || _values[MAX_BODY_SIZE]="$max_body_detected"
    _values[PROXY_TIMEOUT]="$(grep -m1 -E '^# NVM proxy-timeout: [0-9]+$' "$config_file" | sed -E 's/^# NVM proxy-timeout: //' || true)"
    [[ -n "${_values[PROXY_TIMEOUT]}" ]] || _values[PROXY_TIMEOUT]="$timeout_detected"
    if grep -q -E '^# NVM websockets: off$' "$config_file" \
        || { [[ "$type" == proxy || "$type" == node ]] && ! grep -q 'proxy_set_header Upgrade' "$config_file"; }; then
        _values[WEBSOCKETS]=no
    else
        _values[WEBSOCKETS]=yes
    fi
    _values[WWW_MODE]="$www_detected"
    _values[INDEX_FILES]="$(grep -m1 -E '^# NVM index: ' "$config_file" | sed -E 's/^# NVM index: //' || true)"
    if [[ -z "${_values[INDEX_FILES]}" ]]; then
        case "$type:$index_detected" in
            static:'index.html'|php:'index.php index.html'|laravel:'index.php') _values[INDEX_FILES]='' ;;
            *) _values[INDEX_FILES]="$index_detected" ;;
        esac
    fi
    _values[ROOT_RETURN]="$(grep -m1 -E '^# NVM root-return: ' "$config_file" | sed -E 's/^# NVM root-return: //' || true)"
    [[ -n "${_values[ROOT_RETURN]}" ]] || _values[ROOT_RETURN]="$root_return_detected"
    if grep -q -E '^# NVM autoindex: on$' "$config_file" || grep -q -E '^[[:space:]]*autoindex[[:space:]]+on;' "$config_file"; then
        _values[AUTOINDEX]=on
    else
        _values[AUTOINDEX]=off
    fi
    _values[CUSTOM_HEADERS]="$(grep -E '^# NVM header: ' "$config_file" | sed -E 's/^# NVM header: //' | paste -sd$'\n' - || true)"
    [[ -n "${_values[CUSTOM_HEADERS]}" ]] || _values[CUSTOM_HEADERS]="$headers_detected"
    _values[CHARSET]="$(grep -m1 -E '^# NVM charset: ' "$config_file" | sed -E 's/^# NVM charset: //' || true)"
    [[ -n "${_values[CHARSET]}" ]] || _values[CHARSET]="$charset_detected"
    _values[EXACT_LOCATIONS]="$(grep -E '^# NVM exact-location: ' "$config_file" | sed -E 's/^# NVM exact-location: //' | paste -sd$'\n' - || true)"
    [[ -n "${_values[EXACT_LOCATIONS]}" ]] || _values[EXACT_LOCATIONS]="$exact_detected"
    if grep -q -E '^# NVM deny-sensitive: on$' "$config_file" || grep -q -F 'sqlite3|bak|conf|dist' "$config_file"; then
        _values[DENY_SENSITIVE]=on
    else
        _values[DENY_SENSITIVE]=off
    fi
    if grep -q -E '^# NVM deny-hidden: (on|off)$' "$config_file"; then
        _values[DENY_HIDDEN]="$(grep -m1 -E '^# NVM deny-hidden:' "$config_file" | sed -E 's/^# NVM deny-hidden: //')"
    elif grep -q -F 'location ~ /\.' "$config_file"; then
        case "$type" in static|php|laravel) _values[DENY_HIDDEN]='' ;; *) _values[DENY_HIDDEN]=on ;; esac
    elif [[ "$type" == static || "$type" == php || "$type" == laravel ]]; then
        _values[DENY_HIDDEN]=off
    else
        _values[DENY_HIDDEN]=''
    fi
    if grep -q -E '^# NVM server-tokens: off$' "$config_file" || grep -q -E '^[[:space:]]*server_tokens[[:space:]]+off;' "$config_file"; then
        _values[SERVER_TOKENS]=off
    else
        _values[SERVER_TOKENS]=on
    fi
    _values[ERROR_PAGES]="$(grep -E '^# NVM error-page: ' "$config_file" | sed -E 's/^# NVM error-page: //' | paste -sd$'\n' - || true)"
    [[ -n "${_values[ERROR_PAGES]}" ]] || _values[ERROR_PAGES]="$error_pages_detected"
    _values[ERROR_ROOT]="$(grep -m1 -E '^# NVM error-root: ' "$config_file" | sed -E 's/^# NVM error-root: //' || true)"
    [[ -n "${_values[ERROR_ROOT]}" ]] || _values[ERROR_ROOT]="$error_root_detected"
    if grep -q -E '^# NVM error-snippet: off$' "$config_file"; then
        _values[ERROR_SNIPPET]=off
    elif [[ "$has_tls" == true ]] && ! grep -q -F 'include /etc/nginx/snippets/global-error-location.conf;' "$config_file"; then
        _values[ERROR_SNIPPET]=off
    else
        _values[ERROR_SNIPPET]=on
    fi
    if grep -q -E '^# NVM proxy-cache: off$' "$config_file" || grep -q -E '^[[:space:]]*proxy_cache[[:space:]]+off;' "$config_file"; then
        _values[PROXY_CACHE]=off
    else
        _values[PROXY_CACHE]=on
    fi
}

# Detects exact-match loopback-only location blocks
# (location = /path { allow 127.0.0.1; ... deny all; proxy_pass ...; })
# in a comment-stripped config and prints their paths space-separated,
# deduplicated in first-seen order.
vhost_detect_local_paths() {
    awk '
        /^[[:space:]]*location[[:space:]]+=[[:space:]]+\/[^[:space:]{]+[[:space:]]*\{/ {
            path = $3; in_block = 1; allow = 0; deny = 0; proxy = 0; next
        }
        in_block && /allow[[:space:]]+127\.0\.0\.1;/ { allow = 1 }
        in_block && /deny[[:space:]]+all;/ { deny = 1 }
        in_block && /proxy_pass[[:space:]]+http:\/\// { proxy = 1 }
        in_block && /^[[:space:]]*\}/ {
            if (allow && deny && proxy && !(path in seen)) {
                seen[path] = 1; out = out (out ? " " : "") path
            }
            in_block = 0
        }
        END { print out }
    ' "$1"
}

# Detects --allow locations (exact or prefix location with
# limit_except METHOD { deny all; } and proxy_pass) and prints the
# rules semicolon-separated, deduplicated in first-seen order.
vhost_detect_allow_rules() {
    awk '
        /^[[:space:]]*location[[:space:]]+(=[[:space:]]+)?\/[^[:space:]{]*[[:space:]]*\{/ {
            if ($2 == "=") path = "=" $3; else path = $2
            in_block = 1; method = ""; proxy = 0; next
        }
        in_block && /limit_except[[:space:]]+[A-Z]+[[:space:]]*\{[[:space:]]*deny all;/ {
            match($0, /limit_except[[:space:]]+[A-Z]+/)
            method = substr($0, RSTART, RLENGTH); sub(/limit_except[[:space:]]+/, "", method)
        }
        in_block && /proxy_pass[[:space:]]+http:\/\// { proxy = 1 }
        in_block && /^[[:space:]]*\}/ {
            if (method != "" && proxy && path != "/") {
                rule = method " " path
                if (!(rule in seen)) { seen[rule] = 1; out = out (out ? ";" : "") rule }
            }
            in_block = 0
        }
        END { print out }
    ' "$1"
}

# Removes the standard lines of loopback-only location blocks from a
# config copy (keeping any extra directives inside them, so they are
# still reported as unrepresentable) and prints the temp file path.
# Adopt comparison uses it: local paths are represented via markers,
# and explicitly adding/removing them is an intended change.
vhost_strip_local_path_blocks() {
    local temp
    temp="$(mktemp)" || return 1
    awk '
        /^[[:space:]]*location[[:space:]]+\/[[:space:]]*\{[[:space:]]*return 404;[[:space:]]*\}/ { next }
        /^[[:space:]]*location[[:space:]]+(=[[:space:]]+)?\/[^[:space:]{]*[[:space:]]*\{/ {
            if ($2 == "=" || $2 ~ /\/$/) {
                in_block = 1; loc = $0; all = ""; extra = ""
                allow = 0; deny = 0; proxy = 0; limit = 0; internal = 0; next
            }
            print; next
        }
        in_block {
            all = all $0 "\n"
            if (/internal;/) { internal = 1; next }
            if (internal && /^[[:space:]]*root[[:space:]]/) next
            if (/allow[[:space:]]+127\.0\.0\.1;/) { allow = 1; next }
            if (/allow[[:space:]]+::1;/) next
            if (/deny[[:space:]]+all;/) { deny = 1; next }
            if (/limit_except[[:space:]]+[A-Z]+[[:space:]]*\{[[:space:]]*deny all;/) { limit = 1; next }
            if (/proxy_pass[[:space:]]+http:\/\//) { proxy = 1; next }
            if (/^[[:space:]]*\}/) {
                if (internal || ((allow && deny) || limit) && proxy) {
                    printf "%s", extra
                } else {
                    print loc; printf "%s", all
                }
                in_block = 0; next
            }
            if ($0 ~ /proxy_http_version|proxy_set_header (Upgrade|Connection|Host|X-Real-IP|X-Forwarded-For|X-Forwarded-Proto|X-Forwarded-Host)|proxy_cache_bypass|proxy_(read|send|connect)_timeout|proxy_buffering|client_max_body_size|proxy_intercept_errors/) next
            extra = extra $0 "\n"; next
        }
        { print }
    ' "$1" > "$temp" || { rm -f -- "$temp"; return 1; }
    printf '%s' "$temp"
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
    sed -E -e 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]+/ /g' -e 's|^location / \{ (.*); \}$|location / {\n\1;\n}|' |
    grep -v -E '^$' |
    grep -v -F -e 'include /etc/nginx/snippets/global-error-location.conf;' -e 'listen 443 ssl;' -e 'listen [::]:443 ssl;' -e 'listen 443 ssl http2;' -e 'listen [::]:443 ssl http2;' -e 'http2 on;' -e 'include /etc/letsencrypt/options-ssl-nginx.conf;' -e 'ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem;' |
    grep -v -E '^listen \[::\]:443 ssl ipv6only=on;$' |
    sed -E -e 's#^(error_page [0-9 ]+) /#\1 =/#' -e 's/proxy_set_header Host \$http_host;/proxy_set_header Host $host;/' -e 's/proxy_set_header Connection "upgrade";/proxy_set_header Connection '\''upgrade'\'';/' -e 's|^location /\.well-known/acme-challenge/ \{$|location ^~ /.well-known/acme-challenge/ {|' -e 's#location ~\* \^/[(]files[|]uploads[)]/.*\\.php\$ [{]#location ~* ^/(?:files|uploads)/.*\\.php(?:/|$) {#' |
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
#        ERROR_OLD FORWARDED_FOR [INTERCEPT] [MAX_BODY] [TIMEOUT]
#        [WEBSOCKETS] [ERROR_MODE]
vhost_adopt_compare_config() {
    local config_file="$1" old_root="$2" std_docroot="$3"
    local acme_old="$4" acme_new="$5" access_old="$6" access_mode="$7"
    local target_dir="$8" error_old="$9" forwarded_for="${10}"
    local intercept="${11:-on}" max_body="${12:-0}" timeout="${13:-3600}"
    local websockets="${14:-yes}" error_mode="${15:-on}"
    local cmp_domain="${16:-}" cmp_www="${17:-none}" canonical=''
    local -a rewrites=(
        "$old_root" "$std_docroot"
        "$acme_old" "$acme_new"
    )
    if [[ "$error_mode" == off ]]; then
        rewrites+=("$error_old" "off")
    elif [[ "$error_old" == off ]]; then
        rewrites+=("error_log off;" "error_log ${target_dir}/logs/error.log;")
    else
        rewrites+=("$error_old" "${target_dir}/logs/error.log")
    fi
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
    local rewritten stripped normalized
    if [[ -n "$cmp_domain" ]]; then
        canonical="$(vhost_canonical_name "$cmp_domain" "$cmp_www")"
        rewrites+=('return 301 https://$host$request_uri;' "return 301 https://${canonical}\$request_uri;")
        rewrites+=("return 301 https://${cmp_domain}\$request_uri;" "return 301 https://${canonical}\$request_uri;")
        rewrites+=("return 301 https://www.${cmp_domain}\$request_uri;" "return 301 https://${canonical}\$request_uri;")
    fi
    rewritten="$(vhost_rewrite_paths "$config_file" "${rewrites[@]}")" || return 1
    normalized="$(mktemp)" || { rm -f -- "$rewritten"; return 1; }
    sed -E \
        -e "s/proxy_intercept_errors[[:space:]]+(on|off);/proxy_intercept_errors ${intercept};/" \
        -e "s/client_max_body_size[[:space:]]+[^;]+;/client_max_body_size ${max_body};/" \
        -e "s/(proxy_(read|send|connect)_timeout)[[:space:]]+[^;]+;/\1 ${timeout}s;/" \
        -e 's/proxy_set_header X-Forwarded-Host [^;]+;/proxy_set_header X-Forwarded-Host $host;/' \
        "$rewritten" > "$normalized" || { rm -f -- "$rewritten" "$normalized"; return 1; }
    rm -f -- "$rewritten"; rewritten="$normalized"
    if [[ "$websockets" == no ]]; then
        normalized="$(mktemp)" || { rm -f -- "$rewritten"; return 1; }
        grep -v -e 'proxy_set_header Upgrade' -e "proxy_set_header Connection 'upgrade';" -e 'proxy_cache_bypass' "$rewritten" > "$normalized" || true
        rm -f -- "$rewritten"; rewritten="$normalized"
    fi
    stripped="$(vhost_strip_local_path_blocks "$rewritten")" || {
        rm -f -- "$rewritten"; return 1
    }
    rm -f -- "$rewritten"
    printf '%s' "$stripped"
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
