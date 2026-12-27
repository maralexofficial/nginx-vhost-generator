#!/usr/bin/env bash

# Re-validation of values read back from markers/directives.

# Re-validates every value read back from markers/directives with the
# same validators the CLI uses. A hand-edited marker must never inject
# directives into a re-rendered config (e.g. '# NVM index:' carrying a
# server block). Empty means "not set" and is allowed where the CLI
# allows it; rendering defaults apply.
vhost_validate_read_values() {
    local -n _v="$1"
    local config_file="$2" item
    _bad() { ui_error "Invalid value in ${config_file}: $1"; return 1; }
    [[ -z "${_v[PARENT]}" ]] || validate_domain "${_v[PARENT]}" || { _bad parent; return 1; }
    for item in DOCROOT ACME_WEBROOT ERROR_ROOT; do
        [[ -z "${_v[$item]}" ]] || validate_absolute_path "${_v[$item]}" || { _bad "$item"; return 1; }
    done
    for item in ACCESS_LOG ERROR_LOG; do
        [[ -z "${_v[$item]}" || "${_v[$item]}" == off ]] || validate_absolute_path "${_v[$item]}" || { _bad "$item"; return 1; }
    done
    for item in SSL_CERTIFICATE SSL_CERTIFICATE_KEY PHP_FPM_SOCKET; do
        [[ -z "${_v[$item]}" ]] || validate_absolute_path "${_v[$item]}" || { _bad "$item"; return 1; }
    done
    [[ -z "${_v[UPSTREAM]}" ]] || validate_upstream "${_v[UPSTREAM]}" || { _bad upstream; return 1; }
    [[ -z "${_v[REDIRECT_TARGET]}" ]] || validate_redirect_target "${_v[REDIRECT_TARGET]}" || { _bad redirect-target; return 1; }
    [[ -z "${_v[INDEX_FILES]}" ]] || validate_index_files "${_v[INDEX_FILES]}" || { _bad index; return 1; }
    [[ -z "${_v[ROOT_RETURN]}" || "${_v[ROOT_RETURN]}" =~ ^[1-5][0-9][0-9]$ ]] || { _bad root-return; return 1; }
    [[ -z "${_v[CHARSET]}" || "${_v[CHARSET]}" =~ ^[A-Za-z0-9._-]+$ ]] || { _bad charset; return 1; }
    case "${_v[WWW_MODE]}" in none|alias|to-www|to-apex) ;; *) _bad www-mode; return 1 ;; esac
    validate_max_body_size "${_v[MAX_BODY_SIZE]:-0}" || { _bad max-body-size; return 1; }
    validate_proxy_timeout "${_v[PROXY_TIMEOUT]:-3600}" >/dev/null || { _bad proxy-timeout; return 1; }
    for item in ${_v[LOCAL_PATHS]:-}; do
        validate_local_path "$item" || { _bad local-path; return 1; }
    done
    local IFS=';'
    for item in ${_v[ALLOW_RULES]:-}; do
        [[ -z "$item" ]] || validate_allow_rule "$item" >/dev/null || { _bad allow; return 1; }
    done
    unset IFS
    while IFS= read -r item; do
        [[ -z "$item" ]] || validate_custom_header "$item" || { _bad header; return 1; }
    done <<< "${_v[CUSTOM_HEADERS]:-}"
    while IFS= read -r item; do
        [[ -z "$item" ]] || validate_exact_location "$item" || { _bad exact-location; return 1; }
    done <<< "${_v[EXACT_LOCATIONS]:-}"
    while IFS= read -r item; do
        [[ -z "$item" ]] || validate_error_page "$item" || { _bad error-page; return 1; }
    done <<< "${_v[ERROR_PAGES]:-}"
    for item in ACCESS_LOG_MODE ERROR_LOG_MODE INTERCEPT_ERRORS AUTOINDEX DENY_SENSITIVE SERVER_TOKENS ERROR_SNIPPET PROXY_CACHE; do
        case "${_v[$item]:-}" in ''|on|off) ;; *) _bad "$item"; return 1 ;; esac
    done
    case "${_v[FORWARDED_FOR]:-append}" in append|overwrite) ;; *) _bad forwarded-for; return 1 ;; esac
    case "${_v[WEBSOCKETS]:-yes}" in yes|no) ;; *) _bad websockets; return 1 ;; esac
    case "${_v[DENY_HIDDEN]:-}" in ''|on|off) ;; *) _bad deny-hidden; return 1 ;; esac
}
