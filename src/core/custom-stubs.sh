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

