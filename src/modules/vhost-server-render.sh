#!/usr/bin/env bash
# Server-option markers and rendering (split from vhost-server-options.sh).
vhost_print_server_markers() {
    local line
    [[ "${www_mode:-none}" != none ]] && printf '# NVM www-mode: %s\n' "$www_mode"
    [[ -n "${index_files:-}" ]] && printf '# NVM index: %s\n' "$index_files"
    [[ -n "${root_return:-}" ]] && printf '# NVM root-return: %s\n' "$root_return"
    [[ "${autoindex_mode:-off}" == on ]] && printf '# NVM autoindex: on\n'
    [[ -n "${charset_value:-}" ]] && printf '# NVM charset: %s\n' "$charset_value"
    while IFS= read -r line; do
        [[ -n "$line" ]] && printf '# NVM header: %s\n' "$line"
    done <<< "${custom_headers:-}"
    while IFS= read -r line; do
        [[ -n "$line" ]] && printf '# NVM exact-location: %s\n' "$line"
    done <<< "${exact_locations:-}"
    [[ "${deny_sensitive:-off}" == on ]] && printf '# NVM deny-sensitive: on\n'
    [[ -n "${deny_hidden:-}" ]] && printf '# NVM deny-hidden: %s\n' "$deny_hidden"
    [[ "${server_tokens_mode:-on}" == off ]] && printf '# NVM server-tokens: off\n'
    while IFS= read -r line; do
        [[ -n "$line" ]] && printf '# NVM error-page: %s\n' "$line"
    done <<< "${error_pages:-}"
    [[ -n "${error_root:-}" ]] && printf '# NVM error-root: %s\n' "$error_root"
    [[ "${error_snippet:-on}" == off ]] && printf '# NVM error-snippet: off\n'
    return 0
}

# Extra server-level directives/locations for the serving block.
# $1 is the VHost type; custom stubs follow their based-on builtin.
vhost_server_extras() {
    local line name value path mime based_on
    based_on="$(vhost_effective_type "$1" 2>/dev/null || printf '%s' "$1")"
    [[ -n "${charset_value:-}" && "$charset_value" != off ]] && printf '    charset %s;\n' "$charset_value"
    [[ "${autoindex_mode:-off}" == on ]] && printf '    autoindex on;\n'
    [[ "${server_tokens_mode:-on}" == off ]] && printf '    server_tokens off;\n'
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        name="${line%%:*}"; value="${line#*: }"
        printf '    add_header %s "%s" always;\n' "$name" "$value"
    done <<< "${custom_headers:-}"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        path="${line%% *}"; mime="${line#* }"
        printf '    location = %s {\n        default_type %s;\n        try_files $uri =404;\n    }\n' "$path" "$mime"
    done <<< "${exact_locations:-}"
    local -a seen_paths=()
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        local codes="${line% *}" epath="${line##* }"
        if [[ "$epath" == =* ]]; then
            epath="${epath#=}"
            printf '    error_page %s = %s;\n' "$codes" "$epath"
        else
            printf '    error_page %s %s;\n' "$codes" "$epath"
        fi
        case " ${seen_paths[*]} " in *" $epath "*) ;; *)
            seen_paths+=("$epath")
            printf '    location = %s {\n        internal;\n' "$epath"
            [[ -n "${error_root:-}" ]] && printf '        root %s;\n' "$error_root"
            printf '    }\n' ;;
        esac
    done <<< "${error_pages:-}"
    if [[ "${deny_sensitive:-off}" == on ]]; then
        printf '    location ~* \\.(env|ini|log|sql|sqlite|sqlite3|bak|conf|dist)$ {\n        deny all;\n    }\n'
    fi
    if [[ "${deny_hidden:-}" == on && "$based_on" != static && "$based_on" != php && "$based_on" != laravel ]]; then
        printf '    location ~ /\\.(?!well-known).* {\n        deny all;\n    }\n'
    fi
    return 0
}

# Applies server options to a rendered serving block (stdin->stdout
# via argument). Usage: vhost_apply_server_options BLOCK DOMAIN TYPE
vhost_apply_server_options() {
    local block="$1" domain="$2" type="$3" extras canonical
    canonical="$(vhost_canonical_name "$domain" "${www_mode:-none}")"
    if [[ "${www_mode:-none}" == alias ]]; then
        block="${block/server_name ${domain};/server_name ${domain} www.${domain};}"
    elif [[ "$canonical" != "$domain" ]]; then
        block="${block/server_name ${domain};/server_name ${canonical};}"
    fi
    if [[ -n "${index_files:-}" ]]; then
        if [[ "$block" == *"    index "* ]]; then
            block="$(printf '%s\n' "$block" | sed -E "s|^    index [^;]+;|    index ${index_files};|")"
        else
            local nl=$'\n'
            block="${block/    root /    index ${index_files};${nl}    root }"
        fi
    fi
    if [[ -n "${root_return:-}" ]]; then
        block="$(printf '%s\n' "$block" | sed -E "s|^        try_files [^;]+;|        return ${root_return};|")"
    fi
    if [[ "${deny_hidden:-}" == off ]]; then
        block="$(printf '%s\n' "$block" | awk '/location ~ \/\\\./ {skip=1; next} skip && /^    }$/ {skip=0; next} !skip')"
    fi
    if [[ "${error_snippet:-on}" == off ]]; then
        block="$(printf '%s\n' "$block" | grep -v -F 'include /etc/nginx/snippets/global-error-location.conf;')"
    fi
    extras="$(vhost_server_extras "$type")"
    if [[ -n "$extras" ]]; then
        block="$(printf '%s\n' "$block" | EXTRAS="$extras" awk '/location \^~ \/.well-known\// && !done {print ENVIRON["EXTRAS"]; done=1} {print}')"
    fi
    printf '%s' "$block"
}

# Redirect server block for the non-canonical www/apex name.
# Usage: vhost_www_redirect_block DOMAIN MODE HAS_TLS CERT KEY ACCESS ERROR
vhost_www_redirect_block() {
    local domain="$1" mode="$2" has_tls="$3" cert="$4" key="$5" access="$6" error="$7"
    local canonical alias
    canonical="$(vhost_canonical_name "$domain" "$mode")"
    alias="$(vhost_alias_name "$domain" "$mode")"
    [[ -n "$alias" ]] || return 0
    printf '\nserver {\n'
    if [[ "$has_tls" == true ]]; then
        printf '    listen 443 ssl;\n    listen [::]:443 ssl;\n    http2 on;\n'
    else
        printf '    listen 80;\n    listen [::]:80;\n'
    fi
    printf '    server_name %s;\n' "$alias"
    printf '    access_log %s;\n    error_log %s;\n' "$access" "$error"
    if [[ "$has_tls" == true ]]; then
        printf '    ssl_certificate %s;\n    ssl_certificate_key %s;\n' "$cert" "$key"
        [[ "${error_snippet:-on}" == off ]] || printf '    include /etc/nginx/snippets/global-error-location.conf;\n'
    fi
    printf '    return 301 https://%s$request_uri;\n}\n' "$canonical"
}
