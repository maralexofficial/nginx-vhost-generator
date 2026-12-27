#!/usr/bin/env bash

# Generic VHost option state: defaults, shared flag parsing,
# applying proxy options and reading markers back.
# Split from stubs.sh by responsibility; behavior unchanged.

# Sets the caller's option state variables to their defaults
# (dynamic scope; ShellCheck cannot see the callers).
# shellcheck disable=SC2034
vhost_option_defaults() {
    access_log_mode=on; error_log_mode=on; forwarded_for=append
    local_paths=''; allow_rules=''; intercept_errors=on
    max_body_size=0; proxy_timeout=3600; websockets=yes; proxy_cache_mode=on; proxy_cache_given=false
    local_paths_given=false; allow_rules_given=false
    access_log_given=false; error_log_given=false; forwarded_for_given=false
    intercept_errors_given=false; max_body_size_given=false
    proxy_timeout_given=false; websockets_given=false
    vhost_server_option_defaults
}

# Shared parser for the toggleable VHost options. Sets the caller's
# state variables (dynamic scope): access_log_mode, error_log_mode,
# forwarded_for, local_paths, allow_rules, intercept_errors,
vhost_parse_common_option() {
    local opt="$1" value="${2:-}" normalized
    case "$opt" in
        --no-access-log) access_log_mode=off; access_log_given=true ;;
        --access-log) access_log_mode=on; access_log_given=true ;;
        --no-error-log) error_log_mode=off; error_log_given=true ;;
        --error-log) error_log_mode=on; error_log_given=true ;;
        --no-intercept-errors) intercept_errors=off; intercept_errors_given=true ;;
        --intercept-errors) intercept_errors=on; intercept_errors_given=true ;;
        --no-websockets) websockets=no; websockets_given=true ;;
        --proxy-cache)
            case "$value" in on|off) proxy_cache_mode="$value"; proxy_cache_given=true ;;
                *) ui_error "--proxy-cache must be on or off: $value"; return 2 ;; esac ;;
        --websockets) websockets=yes; websockets_given=true ;;
        --forwarded-for)
            vhost_validate_forwarded_for "$value" || return 2
            forwarded_for="$value"; forwarded_for_given=true ;;
        --local-path)
            local_paths="$(vhost_local_paths_add_validated "$local_paths" "$value")" || return 2
            local_paths_given=true ;;
        --no-local-paths) local_paths=''; local_paths_given=true ;;
        --allow)
            allow_rules="$(vhost_allow_rules_add_validated "$allow_rules" "$value")" || return 2
            allow_rules_given=true ;;
        --no-allow) allow_rules=''; allow_rules_given=true ;;
        --max-body-size)
            validate_max_body_size "$value" || {
                ui_error "--max-body-size must be 0 or a size like 512k, 10m, 1g: $value"
                return 2
            }
            max_body_size="$value"; max_body_size_given=true ;;
        --proxy-timeout)
            normalized="$(validate_proxy_timeout "$value")" || {
                ui_error "--proxy-timeout must be seconds (1-86400): $value"
                return 2
            }
            proxy_timeout="$normalized"; proxy_timeout_given=true ;;
        *) vhost_parse_server_option "$opt" "$value" ;;
    esac
}

# True when OPTION is a common toggle option taking no value.
vhost_option_is_flag() {
    case "$1" in
        --no-access-log|--access-log|--no-error-log|--error-log|\
        --no-intercept-errors|--intercept-errors|--no-websockets|\
        --websockets|--no-local-paths|--no-allow) return 0 ;;
        *) vhost_server_option_is_flag "$1" ;;
    esac
}

# True when OPTION is a common toggle option taking a value.
vhost_option_takes_value() {
    case "$1" in
        --forwarded-for|--local-path|--allow|--max-body-size|--proxy-timeout|--proxy-cache) return 0 ;;
        *) vhost_server_option_takes_value "$1" ;;
    esac
}


# Merges explicit flags over marker values (caller's `values` array
# and option state, dynamic scope): given wins, otherwise marker.
# shellcheck disable=SC2034
vhost_merge_options() {
    [[ "${access_log_given:-false}" == true ]] || access_log_mode="${values[ACCESS_LOG_MODE]:-on}"
    [[ "${error_log_given:-false}" == true ]] || error_log_mode="${values[ERROR_LOG_MODE]:-on}"
    [[ "${forwarded_for_given:-false}" == true ]] || forwarded_for="${values[FORWARDED_FOR]:-append}"
    [[ "${local_paths_given:-false}" == true ]] || local_paths="${values[LOCAL_PATHS]:-}"
    [[ "${allow_rules_given:-false}" == true ]] || allow_rules="${values[ALLOW_RULES]:-}"
    [[ "${intercept_errors_given:-false}" == true ]] || intercept_errors="${values[INTERCEPT_ERRORS]:-on}"
    [[ "${max_body_size_given:-false}" == true ]] || max_body_size="${values[MAX_BODY_SIZE]:-0}"
    [[ "${proxy_timeout_given:-false}" == true ]] || proxy_timeout="${values[PROXY_TIMEOUT]:-3600}"
    [[ "${websockets_given:-false}" == true ]] || websockets="${values[WEBSOCKETS]:-yes}"
    [[ "${proxy_cache_given:-false}" == true ]] || proxy_cache_mode="${values[PROXY_CACHE]:-on}"
    [[ "${www_mode_given:-false}" == true ]] || www_mode="${values[WWW_MODE]:-none}"
    [[ "${index_given:-false}" == true ]] || index_files="${values[INDEX_FILES]:-}"
    [[ "${root_return_given:-false}" == true ]] || root_return="${values[ROOT_RETURN]:-}"
    [[ "${autoindex_given:-false}" == true ]] || autoindex_mode="${values[AUTOINDEX]:-off}"
    [[ "${headers_given:-false}" == true ]] || custom_headers="${values[CUSTOM_HEADERS]:-}"
    [[ "${charset_given:-false}" == true ]] || charset_value="${values[CHARSET]:-}"
    [[ "${exact_given:-false}" == true ]] || exact_locations="${values[EXACT_LOCATIONS]:-}"
    [[ "${deny_sensitive_given:-false}" == true ]] || deny_sensitive="${values[DENY_SENSITIVE]:-off}"
    [[ "${deny_hidden_given:-false}" == true ]] || deny_hidden="${values[DENY_HIDDEN]:-}"
    [[ "${server_tokens_given:-false}" == true ]] || server_tokens_mode="${values[SERVER_TOKENS]:-on}"
    [[ "${error_pages_given:-false}" == true ]] || error_pages="${values[ERROR_PAGES]:-}"
    [[ "${error_root_given:-false}" == true ]] || error_root="${values[ERROR_ROOT]:-}"
    [[ "${error_snippet_given:-false}" == true ]] || error_snippet="${values[ERROR_SNIPPET]:-on}"
}

# Refuses explicitly given options that do not apply to BASED_ON.
vhost_validate_given_option_types() {
    local based_on="$1"
    if [[ "$based_on" != proxy && "$based_on" != node ]] && {
        [[ "${forwarded_for_given:-false}" == true ]] ||
        [[ "${local_paths_given:-false}" == true ]] ||
        [[ "${allow_rules_given:-false}" == true ]] ||
        [[ "${intercept_errors_given:-false}" == true ]] ||
        [[ "${max_body_size_given:-false}" == true ]] ||
        [[ "${proxy_timeout_given:-false}" == true ]] ||
        [[ "${websockets_given:-false}" == true ]] ||
        [[ "${proxy_cache_given:-false}" == true ]]; }; then
        ui_error "Proxy options (--forwarded-for/--local-path/--allow/--intercept-errors/--max-body-size/--proxy-timeout/--websockets/--proxy-cache) only apply to proxy/node VHosts."
        return 2
    fi
    if [[ "$based_on" != static && "$based_on" != php && "$based_on" != laravel ]] && {
        [[ "${index_given:-false}" == true ]] ||
        [[ "${root_return_given:-false}" == true ]]; }; then
        ui_error "--index/--root-return only apply to static/php/laravel VHosts."
        return 2
    fi
}


# Appends option placeholders from caller state to array $1.
vhost_option_placeholders() {
    local -n _placeholders="$1"
    _placeholders+=(
        "ACCESS_LOG_MODE=${access_log_mode}" "FORWARDED_FOR=${forwarded_for}"
        "LOCAL_PATHS=${local_paths}" "ERROR_LOG_MODE=${error_log_mode}"
        "ALLOW_RULES=${allow_rules}" "INTERCEPT_ERRORS=${intercept_errors}"
        "MAX_BODY_SIZE=${max_body_size}" "PROXY_TIMEOUT=${proxy_timeout}"
        "PROXY_CACHE=${proxy_cache_mode}" "WEBSOCKETS=${websockets}"
        "WWW_MODE=${www_mode}" "INDEX_FILES=${index_files}"
        "ROOT_RETURN=${root_return}" "AUTOINDEX=${autoindex_mode}"
        "CUSTOM_HEADERS=${custom_headers}" "CHARSET=${charset_value}"
        "EXACT_LOCATIONS=${exact_locations}" "DENY_SENSITIVE=${deny_sensitive}"
        "DENY_HIDDEN=${deny_hidden}" "SERVER_TOKENS=${server_tokens_mode}"
        "ERROR_PAGES=${error_pages}" "ERROR_ROOT=${error_root}"
        "ERROR_SNIPPET=${error_snippet}"
    )
}

# Applies all proxy options to a rendered location fragment and
# appends local-only and allow locations. With --allow rules the
# main location returns 404 and only the allowed method+path
vhost_apply_proxy_options() {
    local location="$1" upstream="$2" forwarded="$3" websockets="$4"
    local intercept="$5" max_body="$6" timeout="$7" local_paths="$8" allow_rules="$9"
    location="$(vhost_forwarded_for_location "$location" "$forwarded")"
    [[ "$intercept" == off ]] && location="${location//proxy_intercept_errors on;/proxy_intercept_errors off;}"
    [[ "${proxy_cache_mode:-on}" == off ]] && location="${location//proxy_buffering off;/proxy_buffering off;$'\n'        proxy_cache off;}"
    [[ -n "$max_body" && "$max_body" != 0 ]] && location="${location//client_max_body_size 0;/client_max_body_size ${max_body};}"
    if [[ -n "$timeout" && "$timeout" != 3600 ]]; then
        location="${location//proxy_read_timeout 3600s;/proxy_read_timeout ${timeout}s;}"
        location="${location//proxy_send_timeout 3600s;/proxy_send_timeout ${timeout}s;}"
        location="${location//proxy_connect_timeout 3600s;/proxy_connect_timeout ${timeout}s;}"
    fi
    if [[ "$websockets" == no ]]; then
        location="$(printf '%s\n' "$location" | grep -v -e 'proxy_set_header Upgrade' -e "proxy_set_header Connection 'upgrade';" -e 'proxy_cache_bypass')"
    fi
    if [[ -n "$allow_rules" ]]; then
        local rule method path block result='' IFS=';'
        for rule in $allow_rules; do
            method="${rule%% *}"; path="${rule#* }"
            [[ "$path" == =* ]] && path="= ${path#=}"
            block="    location ${path} {"$'\n'"        limit_except ${method} { deny all; }"
            block+="${location#*location / \{}"
            result+="${result:+$'\n'}${block}"
        done
        unset IFS
        location="${result}"$'\n    location / { return 404; }'
    fi
    location+="$(vhost_local_path_locations "$upstream" "$local_paths")"
    printf '%s' "$location"
}

# Prints the space-separated --local-path list recorded in a managed
# config's '# NVM local-path:' markers (empty when none).
vhost_local_paths_from_markers() {
    grep -E '^# NVM local-path: /[A-Za-z0-9._~/-]+$' "$1" \
        | sed -E 's/^# NVM local-path: //' | paste -sd' ' - || true
}

# Reads the VHost type from the `# NVM type:` marker of a generated config.
vhost_type_from_config() {
    local config_file="$1" type
    type="$(grep -m1 -E '^# NVM type: [a-z][a-z0-9-]*$' "$config_file" | sed -E 's/^# NVM type: //')" || return 1
    [[ -n "$type" ]] || return 1
    printf '%s' "$type"
}

# Parses one common/server option argument. Returns 0 when ARG is a
# flag, 3 when it consumed VALUE, 2 on a bad value, 1 when unknown.
vhost_parse_option_arg() {
    if vhost_option_is_flag "$1"; then
        vhost_parse_common_option "$1" || return 2
        return 0
    elif vhost_option_takes_value "$1"; then
        vhost_parse_common_option "$1" "${2:-}" || return 2
        return 3
    fi
    return 1
}
