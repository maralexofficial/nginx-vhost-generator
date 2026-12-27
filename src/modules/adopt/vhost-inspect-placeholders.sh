#!/usr/bin/env bash

# Reading placeholder values and option markers back out of an
# existing VHost config for --adopt/--regenerate. Read-only.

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
    # Custom stub types follow their based-on builtin. When the stub
    # is gone/invalid, values are still read from the directives so
    # --show/--delete keep working; --regenerate/--enable-ssl then
    # fail at render time with the stub error.
    local based_on='' extra_kind='' stub_custom=false
    if vhost_stub_resolve "$type" 2>/dev/null; then
        based_on="$STUB_BASED_ON"; extra_kind="$STUB_EXTRA"; stub_custom="$STUB_CUSTOM"
    fi
    docroot="$(config_directive_value "$clean" root)" || docroot=''
    access_log="$(config_directive_value "$clean" access_log)" || access_log=''
    error_log="$(config_directive_value "$clean" error_log)" || error_log=''
    acme_webroot="$(config_acme_webroot "$clean")" || acme_webroot=''
    if grep -q -E '^[[:space:]]*listen 443 ssl' "$clean"; then
        has_tls=true
        ssl_cert="$(config_directive_value "$clean" ssl_certificate)" || ssl_cert=''
        ssl_key="$(config_directive_value "$clean" ssl_certificate_key)" || ssl_key=''
    fi
    # Socket and upstream are read regardless of the detected type:
    # --adopt may re-type a config as a custom stub based on another
    # builtin and then needs the value from the existing config.
    php_socket="$(config_directive_value "$clean" fastcgi_pass)" || php_socket=''
    if [[ -n "$php_socket" ]]; then
        if [[ "$php_socket" != unix:* ]]; then
            if [[ "$based_on" == php || "$based_on" == laravel || -z "$based_on" ]]; then
                rm -f -- "$clean"
                ui_error "Cannot determine the PHP-FPM socket from ${config_file}."
                return 1
            fi
            php_socket=''
        else
            php_socket="${php_socket#unix:}"
        fi
    fi
    upstream="$(config_directive_value "$clean" proxy_pass)" || upstream=''
    if [[ -n "$upstream" ]]; then
        upstream="${upstream#http://}"
        if ! validate_upstream "$upstream"; then
            if [[ "$based_on" == proxy || "$based_on" == node || -z "$based_on" ]]; then
                rm -f -- "$clean"
                ui_error "Cannot determine a valid upstream from ${config_file}."
                return 1
            fi
            upstream=''
        fi
    fi
    if [[ "$based_on" == redirect ]]; then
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
    error_pages_detected="$(grep -E '^[[:space:]]*error_page[[:space:]]' "$clean" | sed -E 's/^[[:space:]]*error_page[[:space:]]+//; s/;$//; s# = /# =/#' | sort -u | paste -sd$'\n' -)"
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
    _values[BASED_ON]="$based_on"
    _values[EXTRA_KIND]="$extra_kind"
    _values[CUSTOM]="$stub_custom"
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
        || { [[ "$based_on" == proxy || "$based_on" == node ]] && ! grep -q 'proxy_set_header Upgrade' "$config_file"; }; then
        _values[WEBSOCKETS]=no
    else
        _values[WEBSOCKETS]=yes
    fi
    _values[WWW_MODE]="$www_detected"
    _values[INDEX_FILES]="$(grep -m1 -E '^# NVM index: ' "$config_file" | sed -E 's/^# NVM index: //' || true)"
    if [[ -z "${_values[INDEX_FILES]}" ]]; then
        case "$based_on:$index_detected" in
            static:'index.html'|php:'index.php index.html'|laravel:'index.php') _values[INDEX_FILES]='' ;;
            *) _values[INDEX_FILES]="$index_detected" ;;
        esac
        # A custom stub owns its index line; without a marker the
        # rendered index is the stub default, not an option.
        [[ "$stub_custom" == true ]] && _values[INDEX_FILES]=''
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
        case "$based_on" in static|php|laravel) _values[DENY_HIDDEN]='' ;; *) _values[DENY_HIDDEN]=on ;; esac
    elif [[ "$based_on" == static || "$based_on" == php || "$based_on" == laravel ]]; then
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
    vhost_validate_read_values _values "$config_file"
}

