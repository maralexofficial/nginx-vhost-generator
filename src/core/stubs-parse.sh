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
    vhost_server_option_defaults
}

# Shared parser for the toggleable VHost options. Sets the caller's
# state variables (dynamic scope): access_log_mode, error_log_mode,
# forwarded_for, local_paths, allow_rules, intercept_errors,
# max_body_size, proxy_timeout, websockets, plus *_given flags.
# Usage: vhost_parse_common_option OPTION [VALUE]; rc 2 on bad value.
# shellcheck disable=SC2034
vhost_parse_common_option() {
    local opt="$1" value="${2:-}" normalized
    case "$opt" in
        --no-access-log) access_log_mode=off ;;
        --access-log) access_log_mode=on ;;
        --no-error-log) error_log_mode=off ;;
        --error-log) error_log_mode=on ;;
        --no-intercept-errors) intercept_errors=off ;;
        --intercept-errors) intercept_errors=on ;;
        --no-websockets) websockets=no ;;
        --proxy-cache)
            case "$value" in on|off) proxy_cache_mode="$value"; proxy_cache_given=true ;;
                *) ui_error "--proxy-cache must be on or off: $value"; return 2 ;; esac ;;
        --websockets) websockets=yes ;;
        --forwarded-for)
            vhost_validate_forwarded_for "$value" || return 2
            forwarded_for="$value" ;;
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
            max_body_size="$value" ;;
        --proxy-timeout)
            normalized="$(validate_proxy_timeout "$value")" || {
                ui_error "--proxy-timeout must be seconds (1-86400): $value"
                return 2
            }
            proxy_timeout="$normalized" ;;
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

# Applies all proxy options to a rendered location fragment and
# appends local-only and allow locations. With --allow rules the
# main location returns 404 and only the allowed method+path
# locations proxy to the upstream.
# Usage: vhost_apply_proxy_options LOCATION UPSTREAM FORWARDED_FOR
#        WEBSOCKETS INTERCEPT MAX_BODY TIMEOUT LOCAL_PATHS ALLOW_RULES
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
