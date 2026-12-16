#!/usr/bin/env bash

# Custom VHost stubs (variant 3): operator-defined types discovered in
# the configuration directory, never in the program tree, so updates
# cannot overwrite them:
#
#   /etc/nginx-vhost-generator/stubs/<name>.http.stub    (required)
#   /etc/nginx-vhost-generator/stubs/<name>.https.stub   (required)
#   /etc/nginx-vhost-generator/stubs/locations/<name>.stub (optional;
#       the based-on builtin location fragment is used otherwise)
#
# The HTTP stub carries a metadata header in its leading comment block:
#   # NVM stub: <name>
#   # NVM description: <one line>
#   # NVM extra: none|upstream|socket|redirect
#   # NVM based-on: static|php|laravel|proxy|node|redirect
# based-on selects every generic behaviour of the builtin type (site
# layout, document root, option applicability, wizard prompts, adopt
# detection); extra must match it (static=none, php/laravel=socket,
# proxy/node=upstream, redirect=redirect). The generated config keeps
# the custom name in its '# NVM type:' marker.
#
# Stub content is data: it is never executed, only placeholder
# substitution happens (stub_render). Names, symlinks, metadata and
# placeholders are validated at load time, before anything is written.

stub_builtin_types() { printf '%s\n' static php laravel proxy node redirect; }

stub_is_builtin() {
    case "$1" in static|php|laravel|proxy|node|redirect) return 0 ;; *) return 1 ;; esac
}

stub_name_valid() { [[ "$1" =~ ^[a-z][a-z0-9-]*$ && ${#1} -le 32 ]]; }

# EXTRA kind a based-on builtin type requires.
stub_expected_extra() {
    case "$1" in
        static) printf 'none' ;;
        php|laravel) printf 'socket' ;;
        proxy|node) printf 'upstream' ;;
        redirect) printf 'redirect' ;;
        *) return 1 ;;
    esac
}

stub_builtin_description() {
    case "$1" in
        static) printf 'Static files' ;;
        php) printf 'PHP-FPM application' ;;
        laravel) printf 'Laravel application' ;;
        proxy) printf 'Reverse proxy' ;;
        node) printf 'Node.js reverse proxy' ;;
        redirect) printf 'Redirect' ;;
        *) return 1 ;;
    esac
}

custom_stubs_dir() { printf '%s' "$DEFAULT_CUSTOM_STUBS_DIR"; }

# Sets CUSTOM_STUB_ERROR and returns 1. Load failures are reported by
# the caller so --list-stubs can collect them instead of aborting.
custom_stub_fail() { CUSTOM_STUB_ERROR="$1"; return 1; }

# Parses the metadata header of FILE. Sets META_STUB, META_DESCRIPTION,
# META_EXTRA, META_BASED_ON and META_COUNT. Only the leading comment
# block is read; unknown '# NVM ...:' keys there are refused so typos
# cannot silently change meaning.
custom_stub_parse_metadata() {
    local file="$1" line key value
    META_STUB=''; META_DESCRIPTION=''; META_EXTRA=''; META_BASED_ON=''; META_COUNT=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in
            ''|'#'*) ;;
            *) break ;;
        esac
        [[ "$line" =~ ^#[[:space:]]NVM[[:space:]]([a-z-]+):[[:space:]](.*)$ ]] || continue
        key="${BASH_REMATCH[1]}"; value="${BASH_REMATCH[2]}"
        META_COUNT=$((META_COUNT + 1))
        case "$key" in
            stub) [[ -z "$META_STUB" ]] || { custom_stub_fail "duplicate '# NVM stub:' in ${file}"; return 1; }; META_STUB="$value" ;;
            description) [[ -z "$META_DESCRIPTION" ]] || { custom_stub_fail "duplicate '# NVM description:' in ${file}"; return 1; }; META_DESCRIPTION="$value" ;;
            extra) [[ -z "$META_EXTRA" ]] || { custom_stub_fail "duplicate '# NVM extra:' in ${file}"; return 1; }; META_EXTRA="$value" ;;
            based-on) [[ -z "$META_BASED_ON" ]] || { custom_stub_fail "duplicate '# NVM based-on:' in ${file}"; return 1; }; META_BASED_ON="$value" ;;
            *) custom_stub_fail "unknown metadata '# NVM ${key}:' in ${file}"; return 1 ;;
        esac
    done < "$file"
}

# Validates one metadata set against the file name. Usage:
# custom_stub_check_metadata NAME FILE
custom_stub_check_metadata() {
    local name="$1" file="$2" expected
    [[ "$META_STUB" == "$name" ]] || { custom_stub_fail "'# NVM stub:' in ${file} must be '${name}'"; return 1; }
    [[ -n "$META_DESCRIPTION" && ${#META_DESCRIPTION} -le 120 \
        && "$META_DESCRIPTION" != *@@* && "$META_DESCRIPTION" != *[[:cntrl:]]* ]] \
        || { custom_stub_fail "'# NVM description:' in ${file} must be one printable line of at most 120 characters"; return 1; }
    case "$META_EXTRA" in none|upstream|socket|redirect) ;; *)
        custom_stub_fail "'# NVM extra:' in ${file} must be none, upstream, socket or redirect"; return 1 ;; esac
    stub_is_builtin "$META_BASED_ON" || {
        custom_stub_fail "'# NVM based-on:' in ${file} must be a builtin type (static, php, laravel, proxy, node, redirect)"; return 1; }
    expected="$(stub_expected_extra "$META_BASED_ON")"
    [[ "$META_EXTRA" == "$expected" ]] || {
        custom_stub_fail "'# NVM extra: ${META_EXTRA}' does not match based-on ${META_BASED_ON} (expected ${expected}) in ${file}"; return 1; }
}

# Placeholder allowlist per stub kind. Internal option placeholders
# (WWW_MODE, LOCAL_PATHS, ...) are deliberately not available: generic
# options are applied by the renderer, not by stub authors.
custom_stub_placeholder_allowed() {
    case "$2" in
        DOMAIN|WEB_ROOT|ACCESS_LOG|ERROR_LOG|ACME_WEBROOT|PHP_FPM_SOCKET|UPSTREAM|REDIRECT_TARGET) return 0 ;;
        MAIN_LOCATION) [[ "$1" == http || "$1" == https ]] ;;
        SSL_CERTIFICATE|SSL_CERTIFICATE_KEY) [[ "$1" == https ]] ;;
        *) return 1 ;;
    esac
}

# Validates the placeholders of FILE (kind http|https|location) and
# records them space-separated in CUSTOM_STUB_PLACEHOLDERS.
custom_stub_validate_placeholders() {
    local file="$1" kind="$2" content rest token
    content="$(<"$file")"
    [[ "$content" != *$'\r'* ]] || { custom_stub_fail "${file} must use Unix line endings"; return 1; }
    CUSTOM_STUB_PLACEHOLDERS=''
    rest="$content"
    while [[ "$rest" =~ @@([A-Z][A-Z0-9_]*)@@ ]]; do
        token="${BASH_REMATCH[1]}"
        custom_stub_placeholder_allowed "$kind" "$token" || {
            custom_stub_fail "placeholder @@${token}@@ is not allowed in ${file}"; return 1; }
        case " $CUSTOM_STUB_PLACEHOLDERS " in
            *" $token "*) ;;
            *) CUSTOM_STUB_PLACEHOLDERS="${CUSTOM_STUB_PLACEHOLDERS:+$CUSTOM_STUB_PLACEHOLDERS }$token" ;;
        esac
        rest="${rest#*@@${token}@@}"
    done
    [[ "$rest" != *@@* ]] || { custom_stub_fail "malformed placeholder in ${file}"; return 1; }
    if [[ "$kind" == http || "$kind" == https ]]; then
        local required
        for required in DOMAIN WEB_ROOT ACCESS_LOG ERROR_LOG ACME_WEBROOT MAIN_LOCATION; do
            case " $CUSTOM_STUB_PLACEHOLDERS " in
                *" $required "*) ;;
                *) custom_stub_fail "${file} must contain @@${required}@@"; return 1 ;;
            esac
        done
    fi
    if [[ "$kind" == http && "$content" != *'listen 80;'* ]]; then
        custom_stub_fail "${file} must contain 'listen 80;'"; return 1
    fi
    if [[ "$kind" == https ]]; then
        [[ "$content" == *'listen 443 ssl;'* ]] || { custom_stub_fail "${file} must contain 'listen 443 ssl;'"; return 1; }
        case " $CUSTOM_STUB_PLACEHOLDERS " in
            *' SSL_CERTIFICATE '*)
                case " $CUSTOM_STUB_PLACEHOLDERS " in
                    *' SSL_CERTIFICATE_KEY '*) ;;
                    *) custom_stub_fail "${file} must contain @@SSL_CERTIFICATE_KEY@@"; return 1 ;;
                esac ;;
            *) custom_stub_fail "${file} must contain @@SSL_CERTIFICATE@@"; return 1 ;;
        esac
    fi
}

# Checks one stub file: regular file, no symlink, readable, sane size.
custom_stub_check_file() {
    local file="$1" size
    [[ ! -L "$file" ]] || { custom_stub_fail "custom stub must not be a symlink: ${file}"; return 1; }
    [[ -f "$file" ]] || { custom_stub_fail "custom stub is missing: ${file}"; return 1; }
    [[ -r "$file" ]] || { custom_stub_fail "custom stub is not readable: ${file}"; return 1; }
    size="$(stat -c '%s' -- "$file")" || { custom_stub_fail "cannot stat custom stub: ${file}"; return 1; }
    [[ "$size" -gt 0 && "$size" -le 262144 ]] || {
        custom_stub_fail "custom stub must be 1..262144 bytes: ${file}"; return 1; }
}

# Loads and validates custom stub NAME. On success sets STUB_NAME,
# STUB_DESCRIPTION, STUB_EXTRA, STUB_BASED_ON, STUB_HTTP, STUB_HTTPS,
# STUB_LOCATION, STUB_CUSTOM=true. On failure sets CUSTOM_STUB_ERROR.
# The STUB_* globals are consumed by the callers (dynamic scope).
# shellcheck disable=SC2034
custom_stub_load() {
    local name="$1" dir locations http https location
    local http_placeholders https_placeholders location_placeholders='' all_placeholders
    CUSTOM_STUB_ERROR=''
    stub_name_valid "$name" || { custom_stub_fail "invalid stub name '${name}' (must match ^[a-z][a-z0-9-]*\$)"; return 1; }
    stub_is_builtin "$name" && { custom_stub_fail "custom stub '${name}' collides with a builtin type"; return 1; }
    dir="$(custom_stubs_dir)"; locations="${dir}/locations"
    http="${dir}/${name}.http.stub"; https="${dir}/${name}.https.stub"
    location="${locations}/${name}.stub"
    [[ ! -L "$dir" ]] || { custom_stub_fail "custom stubs directory must not be a symlink: ${dir}"; return 1; }
    [[ -d "$dir" ]] || { custom_stub_fail "custom stub '${name}' not found in ${dir}"; return 1; }
    if [[ -e "$locations" || -L "$locations" ]]; then
        [[ ! -L "$locations" && -d "$locations" ]] || {
            custom_stub_fail "custom stub locations must be a real directory: ${locations}"; return 1; }
    fi
    custom_stub_check_file "$http" || return 1
    custom_stub_check_file "$https" || return 1
    custom_stub_parse_metadata "$http" || return 1
    [[ "$META_COUNT" -eq 4 ]] || {
        custom_stub_fail "${http} must carry exactly the metadata header (# NVM stub/description/extra/based-on)"; return 1; }
    custom_stub_check_metadata "$name" "$http" || return 1
    local description="$META_DESCRIPTION" extra="$META_EXTRA" based_on="$META_BASED_ON"
    custom_stub_parse_metadata "$https" || return 1
    if [[ "$META_COUNT" -ne 0 ]]; then
        [[ "$META_COUNT" -eq 4 ]] || {
            custom_stub_fail "${https} metadata header is incomplete (copy the full header or omit it)"; return 1; }
        custom_stub_check_metadata "$name" "$https" || return 1
        [[ "$META_DESCRIPTION" == "$description" && "$META_EXTRA" == "$extra" && "$META_BASED_ON" == "$based_on" ]] || {
            custom_stub_fail "metadata in ${https} differs from ${http}"; return 1; }
    fi
    custom_stub_validate_placeholders "$http" http || return 1
    http_placeholders="$CUSTOM_STUB_PLACEHOLDERS"
    custom_stub_validate_placeholders "$https" https || return 1
    https_placeholders="$CUSTOM_STUB_PLACEHOLDERS"
    if [[ -e "$location" || -L "$location" ]]; then
        custom_stub_check_file "$location" || return 1
        custom_stub_parse_metadata "$location" || return 1
        [[ "$META_COUNT" -eq 0 ]] || {
            custom_stub_fail "location stub ${location} must not carry a metadata header"; return 1; }
        custom_stub_validate_placeholders "$location" location || return 1
        location_placeholders="$CUSTOM_STUB_PLACEHOLDERS"
    else
        location="${APP_ROOT}/src/templates/locations/${based_on}.stub"
        custom_stub_validate_placeholders "$location" location || return 1
        location_placeholders="$CUSTOM_STUB_PLACEHOLDERS"
    fi
    all_placeholders=" ${http_placeholders} ${https_placeholders} ${location_placeholders} "
    case "$extra" in
        upstream) [[ "$all_placeholders" == *' UPSTREAM '* ]] || { custom_stub_fail "custom stub '${name}' (extra: upstream) never uses @@UPSTREAM@@"; return 1; } ;;
        socket) [[ "$all_placeholders" == *' PHP_FPM_SOCKET '* ]] || { custom_stub_fail "custom stub '${name}' (extra: socket) never uses @@PHP_FPM_SOCKET@@"; return 1; } ;;
        redirect) [[ "$all_placeholders" == *' REDIRECT_TARGET '* ]] || { custom_stub_fail "custom stub '${name}' (extra: redirect) never uses @@REDIRECT_TARGET@@"; return 1; } ;;
    esac
    STUB_NAME="$name"; STUB_DESCRIPTION="$description"; STUB_EXTRA="$extra"
    STUB_BASED_ON="$based_on"; STUB_HTTP="$http"; STUB_HTTPS="$https"
    STUB_LOCATION="$location"; STUB_CUSTOM=true
}

# Resolves a VHost type (builtin or custom) into the STUB_* globals.
# shellcheck disable=SC2034
vhost_stub_resolve() {
    local type="$1"
    CUSTOM_STUB_ERROR=''
    if stub_is_builtin "$type"; then
        STUB_NAME="$type"; STUB_BASED_ON="$type"; STUB_CUSTOM=false
        STUB_DESCRIPTION="$(stub_builtin_description "$type")"
        STUB_EXTRA="$(stub_expected_extra "$type")"
        STUB_HTTP="${APP_ROOT}/src/templates/${type}.http.stub"
        STUB_HTTPS="${APP_ROOT}/src/templates/${type}.https.stub"
        STUB_LOCATION="${APP_ROOT}/src/templates/locations/${type}.stub"
        return 0
    fi
    if ! stub_name_valid "$type"; then
        ui_error "Unsupported VHost type: ${type}"
        return 1
    fi
    if custom_stub_load "$type"; then
        return 0
    fi
    ui_error "Invalid or missing custom stub '${type}': ${CUSTOM_STUB_ERROR} (see --list-stubs)"
    return 1
}

# Prints the builtin type whose generic behaviour TYPE follows.
vhost_effective_type() {
    vhost_stub_resolve "$1" || return 1
    printf '%s' "$STUB_BASED_ON"
}

# Discovery for --list-stubs and the wizard. Sets the arrays
# CUSTOM_STUB_VALID (names) and CUSTOM_STUB_ERRORS (one line each).
# A missing stubs directory simply means: no custom stubs.
custom_stub_discover() {
    local dir locations file base name
    local -A seen=()
    CUSTOM_STUB_VALID=(); CUSTOM_STUB_ERRORS=()
    dir="$(custom_stubs_dir)"; locations="${dir}/locations"
    if [[ -L "$dir" ]]; then
        CUSTOM_STUB_ERRORS+=("${dir}: custom stubs directory must not be a symlink")
        return 0
    fi
    [[ -d "$dir" ]] || return 0
    if [[ -e "$locations" || -L "$locations" ]] && { [[ -L "$locations" ]] || [[ ! -d "$locations" ]]; }; then
        CUSTOM_STUB_ERRORS+=("${locations}: must be a real directory, not a symlink or file")
    fi
    for file in "$dir"/*.stub; do
        [[ -e "$file" || -L "$file" ]] || continue
        base="$(basename -- "$file")"
        case "$base" in
            *.http.stub) name="${base%.http.stub}" ;;
            *.https.stub) name="${base%.https.stub}" ;;
            *) CUSTOM_STUB_ERRORS+=("${base}: expected <name>.http.stub or <name>.https.stub"); continue ;;
        esac
        [[ -n "${seen[$name]:-}" ]] || seen["$name"]=1
    done
    for file in "$locations"/*.stub; do
        [[ -e "$file" || -L "$file" ]] || continue
        base="$(basename -- "$file")"
        name="${base%.stub}"
        case "$name" in
            *.http|*.https) CUSTOM_STUB_ERRORS+=("locations/${base}: expected <name>.stub"); continue ;;
        esac
        [[ -n "${seen[$name]:-}" ]] || seen["$name"]=1
    done
    local -a names=()
    for name in "${!seen[@]}"; do names+=("$name"); done
    if [[ "${#names[@]}" -gt 0 ]]; then
        local sorted
        sorted="$(printf '%s\n' "${names[@]}" | sort)"
        while IFS= read -r name; do
            [[ -n "$name" ]] || continue
            if ! stub_name_valid "$name"; then
                CUSTOM_STUB_ERRORS+=("${name}: invalid stub name (must match ^[a-z][a-z0-9-]*\$)")
            elif stub_is_builtin "$name"; then
                CUSTOM_STUB_ERRORS+=("${name}: collides with a builtin type")
            elif custom_stub_load "$name"; then
                CUSTOM_STUB_VALID+=("$name")
            else
                CUSTOM_STUB_ERRORS+=("${name}: ${CUSTOM_STUB_ERROR}")
            fi
        done <<< "$sorted"
    fi
    return 0
}

# --list-stubs: builtin + custom types, invalid custom stubs listed
# with their error. Returns 1 when any custom stub is invalid.
vhost_list_stubs() {
    local type name error status=0
    printf '%-16s %-8s %-10s %-9s %s\n' 'NAME' 'SOURCE' 'BASED-ON' 'EXTRA' 'DESCRIPTION'
    while IFS= read -r type; do
        printf '%-16s %-8s %-10s %-9s %s\n' "$type" builtin "$type" \
            "$(stub_expected_extra "$type")" "$(stub_builtin_description "$type")"
    done < <(stub_builtin_types)
    custom_stub_discover
    for name in "${CUSTOM_STUB_VALID[@]}"; do
        if custom_stub_load "$name"; then
            printf '%-16s %-8s %-10s %-9s %s\n' "$STUB_NAME" custom \
                "$STUB_BASED_ON" "$STUB_EXTRA" "$STUB_DESCRIPTION"
        fi
    done
    if [[ "${#CUSTOM_STUB_ERRORS[@]}" -gt 0 ]]; then
        status=1
        printf '\nInvalid custom stubs in %s:\n' "$(custom_stubs_dir)"
        for error in "${CUSTOM_STUB_ERRORS[@]}"; do
            printf '  %s\n' "$error"
        done
    fi
    printf '\nCustom stubs directory: %s\n' "$(custom_stubs_dir)"
    return "$status"
}
