#!/usr/bin/env bash

# Existing-config detection for --adopt/--regenerate/--delete:
# comment stripping, VHost type detection and loopback/allow location
# detection. Read-only; never writes a VHost config.

# Writes a comment-stripped copy of a config to a temp file and prints
# its path. Full-line comments and trailing ` #...` comments are
# removed so Certbot markers never leak into extracted values.
# Caller must remove the temp file.
vhost_clean_config_copy() {
    local config_file="$1" clean
    clean="$(mktemp)" || return 1
    sed -E -e 's/^[[:space:]]*#.*$//' -e 's/[[:space:]]+#.*$//' "$config_file" > "$clean" || {
        rm -f -- "$clean"
        return 1
    }
    printf '%s' "$clean"
}

# Detects the VHost type of a (comment-stripped) config: proxy_pass
# means proxy, fastcgi_pass means php (or laravel when the document
# root ends in /htmldocs/public), a `return 301` location that is not
# the HTTPS redirect means redirect, otherwise static. Proxy and node
# cannot be told apart from a config, so node is never detected here —
# pass the type explicitly to adopt a node VHost.
vhost_detect_type() {
    local clean="$1" root
    if grep -q -E '^[[:space:]]*proxy_pass[[:space:]]+http://' "$clean"; then
        printf '%s' 'proxy'
        return 0
    fi
    if grep -q -E '^[[:space:]]*fastcgi_pass[[:space:]]+unix:' "$clean"; then
        root="$(config_directive_value "$clean" root)" || root=''
        if [[ "$root" == */htmldocs/public || "$root" == */public ]]; then
            printf '%s' 'laravel'
        else
            printf '%s' 'php'
        fi
        return 0
    fi
    if vhost_redirect_target "$clean" >/dev/null 2>&1; then
        printf '%s' 'redirect'
        return 0
    fi
    printf '%s' 'static'
}

# Reads the placeholder values of an existing config into an associative
# array (nameref): TYPE, HAS_TLS (true/false), DOCROOT, ACCESS_LOG,
# ERROR_LOG, ACME_WEBROOT, PHP_FPM_SOCKET, UPSTREAM, REDIRECT_TARGET,
# SSL_CERTIFICATE, SSL_CERTIFICATE_KEY. Values that do not apply to the
# type are empty.
# Usage: vhost_read_placeholders VALUES CONFIG_FILE DOMAIN
# PARENT is read from the '# NVM parent:' marker when present.
# ACCESS_LOG_MODE (on|off) and FORWARDED_FOR (append|overwrite) are
# read from their '# NVM access-log:' / '# NVM forwarded-for:' markers
# when present (managed configs), otherwise detected from the
# directives themselves (`access_log off;`, X-Forwarded-For set to
# $remote_addr) so --adopt preserves them. LOCAL_PATHS (space-separated)
# likewise comes from '# NVM local-path:' markers or from detected
# exact-match loopback-only location blocks.


# Detects exact-match loopback-only location blocks
# (location = /path { allow 127.0.0.1; ... deny all; proxy_pass ...; })
# in a comment-stripped config and prints their paths space-separated,
# deduplicated in first-seen order.
vhost_detect_local_paths() {
    awk '
        /^[[:space:]]*location[[:space:]]+=[[:space:]]+\/[^[:space:]{]+[[:space:]]*\{/ {
            path = $3; in_block = 1; allow = 0; deny = 0; proxy = 0; next
        }
        in_block && /allow[[:space:]]+127\.0\.0\.1;/ { allow = 1 }
        in_block && /deny[[:space:]]+all;/ { deny = 1 }
        in_block && /proxy_pass[[:space:]]+http:\/\// { proxy = 1 }
        in_block && /^[[:space:]]*\}/ {
            if (allow && deny && proxy && !(path in seen)) {
                seen[path] = 1; out = out (out ? " " : "") path
            }
            in_block = 0
        }
        END { print out }
    ' "$1"
}

# Detects --allow locations (exact or prefix location with
# limit_except METHOD { deny all; } and proxy_pass) and prints the
# rules semicolon-separated, deduplicated in first-seen order.
vhost_detect_allow_rules() {
    awk '
        /^[[:space:]]*location[[:space:]]+(=[[:space:]]+)?\/[^[:space:]{]*[[:space:]]*\{/ {
            if ($2 == "=") path = "=" $3; else path = $2
            in_block = 1; method = ""; proxy = 0; next
        }
        in_block && /limit_except[[:space:]]+[A-Z]+[[:space:]]*\{[[:space:]]*deny all;/ {
            match($0, /limit_except[[:space:]]+[A-Z]+/)
            method = substr($0, RSTART, RLENGTH); sub(/limit_except[[:space:]]+/, "", method)
        }
        in_block && /proxy_pass[[:space:]]+http:\/\// { proxy = 1 }
        in_block && /^[[:space:]]*\}/ {
            if (method != "" && proxy && path != "/") {
                rule = method " " path
                if (!(rule in seen)) { seen[rule] = 1; out = out (out ? ";" : "") rule }
            }
            in_block = 0
        }
        END { print out }
    ' "$1"
}

# Removes the standard lines of loopback-only location blocks from a
# config copy (keeping any extra directives inside them, so they are
# still reported as unrepresentable) and prints the temp file path.
# Adopt comparison uses it: local paths are represented via markers,
# and explicitly adding/removing them is an intended change.
