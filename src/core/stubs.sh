#!/usr/bin/env bash

# Stub engine: render user-editable VHost stubs by replacing placeholders.
# A stub is a template file; the generator only substitutes placeholders and
# never executes stub content. `$` variables pass through byte-identical.

# Renders a stub file to stdout.
# Usage: stub_render TEMPLATE "NAME=value" ...
# Fails if any @@PLACEHOLDER@@ remains after substitution.
stub_render() {
    local template="$1"
    shift
    local content pair name value
    [[ -f "$template" && ! -L "$template" ]] || { ui_error "Stub not found: ${template}"; return 1; }
    content="$(<"$template")"
    for pair in "$@"; do
        name="${pair%%=*}"
        value="${pair#*=}"
        [[ -n "$name" ]] || { ui_error "Invalid placeholder assignment for stub ${template}."; return 1; }
        content="${content//@@${name}@@/${value}}"
    done
    if [[ "$content" =~ @@[^@]+@@ ]]; then
        ui_error "Unresolved placeholder in stub ${template}: ${BASH_REMATCH[0]}"
        return 1
    fi
    printf '%s\n' "$content"
}

# Resolves the HTTP stub for a VHost type.
vhost_template_path() {
    case "$1" in
        static|php|laravel|proxy|node|redirect) printf '%s/src/templates/%s.http.stub' "$APP_ROOT" "$1" ;;
        *) ui_error "Unsupported VHost type: $1"; return 1 ;;
    esac
}

# Resolves the HTTPS stub for a VHost type.
vhost_https_template_path() {
    case "$1" in
        static|php|laravel|proxy|node|redirect) printf '%s/src/templates/%s.https.stub' "$APP_ROOT" "$1" ;;
        *) ui_error "Unsupported VHost type: $1"; return 1 ;;
    esac
}

# Resolves the `location /` fragment for a VHost type.
vhost_location_template_path() {
    case "$1" in
        static|php|laravel|proxy|node|redirect) printf '%s/src/templates/locations/%s.stub' "$APP_ROOT" "$1" ;;
        *) ui_error "Unsupported VHost type: $1"; return 1 ;;
    esac
}

# Shared fragment: the `location /` block that redirects HTTP to HTTPS.
vhost_https_redirect_location_path() {
    printf '%s/src/templates/locations/https-redirect.stub' "$APP_ROOT"
}

# Applies the --forwarded-for overwrite mode to a rendered proxy/node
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
    type="$(grep -m1 -E '^# NVM type: [a-z]+$' "$config_file" | sed -E 's/^# NVM type: //')" || return 1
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
