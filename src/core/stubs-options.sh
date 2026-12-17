#!/usr/bin/env bash

# Generic VHost option fragments and validators (forwarded-for,
# local paths, allow rules, body size, proxy timeout, markers).
# Split from stubs.sh by responsibility; behavior unchanged.

# location fragment: X-Forwarded-For is set to the immediate client
# address instead of appending to a client-supplied chain, so an
# upstream that trusts the first entry cannot be spoofed. Prints the
# fragment unchanged in append mode (the default).
# Usage: vhost_forwarded_for_location LOCATION MODE(append|overwrite)
vhost_forwarded_for_location() {
    if [[ "$2" == overwrite ]]; then
        printf '%s' "${1//\$proxy_add_x_forwarded_for/\$remote_addr}"
    else
        printf '%s' "$1"
    fi
}

# Validates a --forwarded-for mode value (append|overwrite).
vhost_validate_forwarded_for() {
    [[ "$1" == append || "$1" == overwrite ]] || {
        ui_error "--forwarded-for must be append or overwrite: $1"
        return 2
    }
}

# Validates a --local-path value: an absolute exact path with safe
# characters only. No query string, wildcards, regex, variables,
# duplicate slashes or dot segments; "/" itself is the main location
# and cannot be local-only.
validate_local_path() {
    local path="$1"
    [[ "$path" =~ ^/[A-Za-z0-9._~-]+(/[A-Za-z0-9._~-]+)*$ ]] || return 1
    [[ "$path" != *"/."* && "$path" != *"/.."* ]]
}

# Adds PATH to a space-separated local-path list (deduplicated, order
# preserved) and prints the result.
# Usage: vhost_local_paths_add LIST PATH
vhost_local_paths_add() {
    case " $1 " in
        *" $2 "*) printf '%s' "$1" ;;
        *) printf '%s' "${1:+$1 }$2" ;;
    esac
}

# Validates PATH and prints LIST with it added; error + rc 2 when
# invalid. Shared by every --local-path flag parser.
# Usage: list="$(vhost_local_paths_add_validated "$list" "$path")" || return 2
vhost_local_paths_add_validated() {
    validate_local_path "$2" || {
        ui_error "--local-path must be an absolute exact path without query or wildcards: $2"
        return 2
    }
    vhost_local_paths_add "$1" "$2"
}

# Renders exact-match location blocks that only answer loopback
# clients (e.g. a health endpoint that must stay local) and proxy to
# the same upstream as the main location.
# Usage: vhost_local_path_locations UPSTREAM LOCAL_PATHS(space-separated)
vhost_local_path_locations() {
    local upstream="$1" path
    for path in $2; do
        printf '\n    location = %s {\n' "$path"
        printf '        allow 127.0.0.1;\n        allow ::1;\n        deny all;\n'
        printf '        proxy_pass http://%s;\n    }\n' "$upstream"
    done
}

# Prints the marker lines recording the independently toggleable
# --no-access-log and --forwarded-for overwrite settings plus every
# --local-path, so --regenerate and --enable-ssl preserve each one.
# Defaults (access log on, forwarded-for append, no local paths)
# need no marker.
# Usage: vhost_print_option_markers ACCESS_LOG FORWARDED_FOR [LOCAL_PATHS]
#        [INTERCEPT_ERRORS] [ALLOW_RULES] [MAX_BODY_SIZE] [WEBSOCKETS]
#        [PROXY_TIMEOUT] [ERROR_LOG]
# Only non-default settings get a marker.
vhost_print_option_markers() {
    local path rule
    [[ "$1" == off ]] && printf '# NVM access-log: off\n'
    [[ "${9:-on}" == off ]] && printf '# NVM error-log: off\n'
    [[ "$2" == overwrite ]] && printf '# NVM forwarded-for: overwrite\n'
    for path in ${3:-}; do printf '# NVM local-path: %s\n' "$path"; done
    [[ "${4:-on}" == off ]] && printf '# NVM intercept-errors: off\n'
    local IFS=';'
    for rule in ${5:-}; do printf '# NVM allow: %s\n' "$rule"; done
    unset IFS
    [[ -n "${6:-}" && "$6" != 0 ]] && printf '# NVM max-body-size: %s\n' "$6"
    [[ "${7:-yes}" == no ]] && printf '# NVM websockets: off\n'
    [[ -n "${8:-}" && "$8" != 3600 ]] && printf '# NVM proxy-timeout: %s\n' "$8"
    [[ "${proxy_cache_mode:-on}" == off ]] && printf '# NVM proxy-cache: off\n'
    vhost_print_server_markers
    return 0
}

# Validates an --allow rule: 'METHOD =/exact/path' or
# 'METHOD /prefix/' and prints it normalized.
validate_allow_rule() {
    local method path
    method="${1%% *}"; path="${1#* }"
    [[ "$1" == *" "* && "$path" != *" "* ]] || return 1
    case "$method" in GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS) ;; *) return 1 ;; esac
    if [[ "$path" == =* ]]; then
        validate_local_path "${path#=}" || return 1
    else
        [[ "$path" == */ ]] || return 1
        validate_local_path "${path%/}" || return 1
    fi
    printf '%s %s' "$method" "$path"
}

# Adds a validated --allow rule to a semicolon-separated list.
vhost_allow_rules_add_validated() {
    local rule
    rule="$(validate_allow_rule "$2")" || {
        ui_error "--allow must be 'METHOD =/exact/path' or 'METHOD /prefix/': $2"
        return 2
    }
    case ";$1;" in
        *";$rule;"*) printf '%s' "$1" ;;
        *) printf '%s' "${1:+$1;}$rule" ;;
    esac
}

validate_max_body_size() {
    [[ "$1" =~ ^(0|[1-9][0-9]*[kKmMgG]?)$ ]]
}

# Prints proxy timeout in whole seconds (accepts 60 or 60s).
validate_proxy_timeout() {
    local value="${1%s}"
    [[ "$value" =~ ^[1-9][0-9]*$ ]] || return 1
    (( value <= 86400 )) || return 1
    printf '%s' "$value"
}

