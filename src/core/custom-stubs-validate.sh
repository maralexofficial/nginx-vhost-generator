#!/usr/bin/env bash

# Custom stub validation: placeholder allowlist, placeholder/file
# checks and loading a validated custom stub definition.
# Split from custom-stubs.sh by responsibility; behavior unchanged.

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

