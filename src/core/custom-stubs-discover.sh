#!/usr/bin/env bash

# Custom stub type resolution, discovery in the configuration
# directory and --list-stubs output.
# Split from custom-stubs.sh by responsibility; behavior unchanged.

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
