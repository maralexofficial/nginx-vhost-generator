#!/usr/bin/env bash

# Generic server-level VHost options: www handling, index files,
# root return code, autoindex, custom add_header lines, charset,
# exact-match file locations, deny rules and server_tokens. Every
# option is toggleable, recorded in '# NVM ...:' markers and
# preserved by --regenerate/--enable-ssl; --adopt detects them from
# existing configs. State lives in caller variables (dynamic scope):
# www_mode, index_files, root_return, autoindex_mode, custom_headers
# (newline-separated 'Name: value'), charset_value, exact_locations
# (newline-separated '/path mime/type'), deny_sensitive, deny_hidden,
# server_tokens_mode, error_pages (newline-separated 'CODE... =/path'),
# error_root, error_snippet, plus headers_given/exact_given/error_pages_given flags.

vhost_server_option_defaults() {
    www_mode=none; index_files=''; root_return=''; autoindex_mode=off
    custom_headers=''; charset_value=''; exact_locations=''
    deny_sensitive=off; deny_hidden=''; server_tokens_mode=on
    error_pages=''; error_root=''; error_snippet=on
    headers_given=false; exact_given=false; error_pages_given=false
}

# Validates a --header 'Name: value' (value may contain semicolons
# inside the rendered quoted string, e.g. a CSP; quotes, backslashes,
# braces and variables are refused so rendering stays injection-safe).
validate_custom_header() {
    local name="${1%%:*}" value="${1#*:}"
    [[ "$1" == *": "* && "$name" =~ ^[A-Za-z][A-Za-z0-9-]*$ ]] || return 1
    value="${value# }"
    [[ -n "$value" && "$value" != *['"\\{}$']* && "$value" != *$'\n'* ]]
}

vhost_headers_add_validated() {
    validate_custom_header "$2" || {
        ui_error "--header must be 'Name: value' without quotes, braces or variables: $2"
        return 2
    }
    case $'\n'"$1"$'\n' in
        *$'\n'"$2"$'\n'*) printf '%s' "$1" ;;
        *) printf '%s' "${1:+$1$'\n'}$2" ;;
    esac
}

# Validates --exact-location '/path mime/type'.
validate_exact_location() {
    local path="${1%% *}" mime="${1#* }"
    [[ "$1" == *" "* ]] || return 1
    validate_local_path "$path" || return 1
    [[ "$mime" =~ ^[A-Za-z0-9.+-]+/[A-Za-z0-9.+-]+$ ]]
}

vhost_exact_add_validated() {
    validate_exact_location "$2" || {
        ui_error "--exact-location must be '/path mime/type': $2"
        return 2
    }
    case $'\n'"$1"$'\n' in
        *$'\n'"$2"$'\n'*) printf '%s' "$1" ;;
        *) printf '%s' "${1:+$1$'\n'}$2" ;;
    esac
}

# Validates --error-page 'CODE [CODE...] =/path' (also plain /path).
validate_error_page() {
    local -a parts=($1)
    local last="${parts[$((${#parts[@]}-1))]}" code
    [[ ${#parts[@]} -ge 2 ]] || return 1
    validate_local_path "${last#=}" || return 1
    for code in "${parts[@]:0:$((${#parts[@]}-1))}"; do
        [[ "$code" =~ ^[1-5][0-9][0-9]$ ]] || return 1
    done
}

vhost_error_page_add_validated() {
    validate_error_page "$2" || {
        ui_error "--error-page must be 'CODE [CODE...] =/path': $2"
        return 2
    }
    local normalized="${2% *} =${2##* }"
    normalized="${normalized% =*} =/${normalized##*=/}"
    case $'\n'"$1"$'\n' in
        *$'\n'"$normalized"$'\n'*) printf '%s' "$1" ;;
        *) printf '%s' "${1:+$1$'\n'}$normalized" ;;
    esac
}

validate_index_files() {
    local f
    [[ -n "$1" ]] || return 1
    for f in $1; do
        [[ "$f" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
    done
}

# shellcheck disable=SC2034
vhost_parse_server_option() {
    local opt="$1" value="${2:-}"
    case "$opt" in
        --www-mode)
            case "$value" in none|alias|to-www|to-apex) www_mode="$value" ;;
                *) ui_error "--www-mode must be none, alias, to-www or to-apex: $value"; return 2 ;; esac ;;
        --index)
            validate_index_files "$value" || { ui_error "--index must be space-separated file names: $value"; return 2; }
            index_files="$value" ;;
        --root-return)
            [[ "$value" =~ ^[1-5][0-9][0-9]$ ]] || { ui_error "--root-return must be an HTTP status code: $value"; return 2; }
            root_return="$value" ;;
        --no-root-return) root_return='' ;;
        --autoindex) autoindex_mode=on ;;
        --no-autoindex) autoindex_mode=off ;;
        --header)
            custom_headers="$(vhost_headers_add_validated "$custom_headers" "$value")" || return 2
            headers_given=true ;;
        --no-headers) custom_headers=''; headers_given=true ;;
        --charset)
            [[ "$value" =~ ^[A-Za-z0-9._-]+$ ]] || { ui_error "--charset must be a charset name or off: $value"; return 2; }
            charset_value="$value" ;;
        --exact-location)
            exact_locations="$(vhost_exact_add_validated "$exact_locations" "$value")" || return 2
            exact_given=true ;;
        --no-exact-locations) exact_locations=''; exact_given=true ;;
        --deny-sensitive) deny_sensitive=on ;;
        --no-deny-sensitive) deny_sensitive=off ;;
        --deny-hidden) deny_hidden=on ;;
        --no-deny-hidden) deny_hidden=off ;;
        --server-tokens) server_tokens_mode=on ;;
        --no-server-tokens) server_tokens_mode=off ;;
        --error-page)
            error_pages="$(vhost_error_page_add_validated "$error_pages" "$value")" || return 2
            error_pages_given=true ;;
        --no-error-pages) error_pages=''; error_pages_given=true ;;
        --error-root)
            [[ "$value" =~ ^/[A-Za-z0-9._/-]*$ && "$value" != *'..'* ]] || { ui_error "--error-root must be an absolute path: $value"; return 2; }
            error_root="${value%/}" ;;
        --no-error-root) error_root='' ;;
        --error-snippet)
            case "$value" in on|off) error_snippet="$value" ;;
                *) ui_error "--error-snippet must be on or off: $value"; return 2 ;; esac ;;
        --no-error-snippet) error_snippet=off ;;
        *) return 1 ;;
    esac
}

vhost_server_option_is_flag() {
    case "$1" in
        --no-root-return|--autoindex|--no-autoindex|--no-headers|\
        --no-exact-locations|--deny-sensitive|--no-deny-sensitive|\
        --deny-hidden|--no-deny-hidden|--server-tokens|--no-server-tokens|\
        --no-error-pages|--no-error-root|--no-error-snippet) return 0 ;;
        *) return 1 ;;
    esac
}

vhost_server_option_takes_value() {
    case "$1" in
        --www-mode|--index|--root-return|--header|--charset|--exact-location|\
        --error-page|--error-root|--error-snippet) return 0 ;;
        *) return 1 ;;
    esac
}

# Canonical (serving) host name for a www mode.
vhost_canonical_name() {
    if [[ "$2" == to-www && "$1" != www.* ]]; then
        printf 'www.%s' "$1"
    elif [[ "$2" == to-apex && "$1" == www.* ]]; then
        printf '%s' "${1#www.}"
    else
        printf '%s' "$1"
    fi
}

# Non-canonical host name, empty for none/alias.
vhost_alias_name() {
    case "$2" in
        to-www) [[ "$1" == www.* ]] && printf '%s' "${1#www.}" || printf '%s' "$1" ;;
        to-apex) [[ "$1" == www.* ]] && printf '%s' "$1" || printf 'www.%s' "$1" ;;
        *) printf '' ;;
    esac
}

# Prints markers for non-default server options (globals, dynamic).
