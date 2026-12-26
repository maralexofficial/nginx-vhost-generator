#!/usr/bin/env bash

command_exists() { command -v -- "$1" >/dev/null 2>&1; }
is_root() { [[ "${EUID}" -eq 0 ]]; }

require_command() {
    local command_name="$1"
    if ! command_exists "$command_name"; then
        ui_error "Required command not found: ${command_name}"
        return 1
    fi
}

trim_whitespace() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    printf '%s' "$value"
}

validate_domain() {
    local domain="$1" label
    [[ ${#domain} -le 253 ]] || return 1
    [[ "$domain" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || return 1
    [[ "$domain" == *.* ]] || return 1
    [[ "$domain" != *..* ]] || return 1
    local -a labels
    IFS='.' read -r -a labels <<< "$domain"
    for label in "${labels[@]}"; do
        [[ ${#label} -ge 1 && ${#label} -le 63 ]] || return 1
        [[ "$label" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]] || return 1
    done
}

# Maps a domain to its per-VHost directory name: dots become underscores
# (example.com -> example_com), following the documented directory standard.
vhost_site_dir_name() {
    printf '%s' "${1//./_}"
}

# Site directory of a VHost. Without a parent it is the standard
# $WEB_ROOT/<domain_underscored>. With --parent PARENT, a subdomain
# lives nested under the parent site, outside its htmldocs:
vhost_site_dir_for() {
    local domain="$1" parent="${2:-}" label
    if [[ -z "$parent" ]]; then
        printf '%s/%s' "$DEFAULT_WEB_ROOT" "$(vhost_site_dir_name "$domain")"
        return 0
    fi
    validate_domain "$parent" || return 1
    [[ "$domain" == *."$parent" ]] || return 1
    label="${domain%."$parent"}"
    [[ -n "$label" && "$label" != *..* ]] || return 1
    printf '%s/%s/subdomains/%s' "$DEFAULT_WEB_ROOT" \
        "$(vhost_site_dir_name "$parent")" "${label//./_}"
}

# Resolves explicit layout choice to the parent domain (empty =
# domain layout). --parent stays compatible and implies subdomain.
vhost_resolve_layout_parent() {
    local domain="$1" layout="${2:-}" parent="${3:-}"
    case "$layout" in
        ''|domain|subdomain) ;;
        *) return 2 ;;
    esac
    if [[ "$layout" == domain && -n "$parent" ]]; then return 2; fi
    if [[ -n "$parent" ]]; then printf '%s' "$parent"; return 0; fi
    if [[ "$layout" == subdomain ]]; then
        parent="${domain#*.}"
        [[ "$parent" != "$domain" && "$parent" == *.* ]] || return 1
        printf '%s' "$parent"
    fi
}

# Validates a reverse-proxy upstream (host:port, port 1-65535).
validate_upstream() {
    local upstream="$1" host port
    [[ "$upstream" =~ ^([A-Za-z0-9._-]+):([0-9]{1,5})$ ]] || return 1
    host="${BASH_REMATCH[1]}"
    port="${BASH_REMATCH[2]}"
    [[ "$host" != *..* && "$host" != .* && "$host" != *. ]] || return 1
    [[ $((10#$port)) -ge 1 && $((10#$port)) -le 65535 ]] || return 1
}

# Validates a redirect target URL. Rejects anything that could break out
# of the generated `return 301 <target>;` directive (whitespace, `;`, `$`,
# braces, quotes, backticks) and out-of-range ports.
validate_redirect_target() {
    local target="$1" port
    case "$target" in
        *'`'*|*'"'*|*"'"*) return 1 ;;
    esac
    [[ "$target" =~ ^https?://[A-Za-z0-9.-]+(:([0-9]{1,5}))?(/[^[:space:]$;{}]*)?(\$request_uri)?$ ]] || return 1
    port="${BASH_REMATCH[2]}"
    if [[ -n "$port" ]]; then
        [[ $((10#$port)) -ge 1 && $((10#$port)) -le 65535 ]] || return 1
    fi
}

require_root() {
    if ! is_root; then
        ui_error "This operation requires root privileges. Run with sudo."
        return 1
    fi
}

nginx_test() {
    require_command nginx || return 1
    nginx -t
}

# Reads the value of a single-line "directive value;" from a generated
# Nginx config. Prints the value without the trailing semicolon.
# Fails when the directive is not found.
config_directive_value() {
    local config_file="$1" directive="$2" value
    [[ -f "$config_file" && ! -L "$config_file" ]] || return 1
    value="$(grep -m1 -E "^[[:space:]]*${directive}[[:space:]]+[^;]+;" "$config_file" | sed -E "s/^[[:space:]]*${directive}[[:space:]]+//; s/;[[:space:]]*$//")" || return 1
    [[ -n "$value" ]] || return 1
    printf '%s' "$value"
}

# Reads the document root of the ACME challenge location from a generated
# config (the `root` inside `location ^~ /.well-known/acme-challenge/`).
# Falls back to the server-level document root for configs rendered before
# the ACME webroot placeholder existed.
config_acme_webroot() {
    local config_file="$1" acme_root
    [[ -f "$config_file" && ! -L "$config_file" ]] || return 1
    acme_root="$(awk '/location \^~ \/\.well-known\/acme-challenge\/ \{/,/\}/ { if ($1 == "root") { sub(/;$/, "", $2); print $2; exit } }' "$config_file")"
    if [[ -n "$acme_root" ]]; then
        printf '%s' "$acme_root"
    else
        config_directive_value "$config_file" root
    fi
}

nginx_reload() {
    if command_exists systemctl; then
        systemctl reload nginx
    else
        service nginx reload
    fi
}

# Ensures a directory the web server must read/traverse exists with
# mode 0755 regardless of the caller's umask: a restrictive umask
# (e.g. 0007) would otherwise create it group-only and the web
ensure_web_readable_dir() {
    local dir="$1" parent
    local -a missing=()
    [[ -n "$dir" && "$dir" == /* ]] || return 1
    [[ ! -L "$dir" ]] || return 1
    # Existing ancestors below the web root must not redirect the
    # chmod/mkdir through a symlink either.
    if [[ "$dir" == "${DEFAULT_WEB_ROOT:-/var/www}"/* ]]; then
        path_has_symlink_component "${DEFAULT_WEB_ROOT:-/var/www}" "$dir" && return 1
    fi
    parent="$dir"
    while [[ ! -d "$parent" ]]; do
        missing+=("$parent")
        parent="$(dirname -- "$parent")"
        [[ "$parent" != "/" ]] || break
    done
    local i
    for ((i=${#missing[@]}-1; i>=0; i--)); do
        mkdir -m 0755 -- "${missing[i]}" || return 1
    done
    # 00755 also clears a setgid bit a restrictive parent may have
    # passed on (plain 0755 would leave 2755 behind).
    chmod 00755 -- "$dir"
}

# True when PATH itself or any existing component between BASE
# (exclusive) and PATH (inclusive) is a symlink. BASE components are
# operator-controlled (e.g. /var/www may legitimately be a mount
# symlink); everything below BASE is site-controlled and must never
path_has_symlink_component() {
    local base="${1%/}" path="${2%/}" rest current part
    [[ "$path" == "$base"/* ]] || { [[ -L "$path" ]]; return; }
    rest="${path#"$base"/}"
    current="$base"
    local IFS='/'
    for part in $rest; do
        current="${current}/${part}"
        [[ -L "$current" ]] && return 0
    done
    return 1
}

# Refuses (ui_error + rc 1) when PATH has a symlink component below
# BASE. Usage: refuse_symlink_components BASE PATH LABEL
refuse_symlink_components() {
    if path_has_symlink_component "$1" "$2"; then
        ui_error "Refusing: ${3:-path} contains a symlink component: $2"
        return 1
    fi
}

# Validates an absolute filesystem path rendered into a config or
# marker: safe charset, no dot segments, no trailing slash (except
# root itself, which callers reject separately when needed).
validate_absolute_path() {
    [[ "$1" =~ ^/[A-Za-z0-9._/-]*$ && "$1" != *'..'* && "$1" != *'//'* && "$1" != */. ]]
}

# Global operation lock: mutating commands serialize on one flock so
# create/adopt/regenerate/delete/enable-ssl/logrotate can never race
# each other (previously only --enable-ssl locked, after its reads).
# The fd stays open for the process lifetime; the kernel releases it
# on exit, including crashes. NVM_LOCK_FILE overrides for tests.
NVM_LOCK_HELD=false
acquire_global_lock() {
    [[ "$NVM_LOCK_HELD" == true ]] && return 0
    local lock_file="${NVM_LOCK_FILE:-/run/lock/nginx-vhost-generator.lock}"
    validate_absolute_path "$lock_file" || {
        ui_error "Invalid lock file path: ${lock_file}"
        return 1
    }
    require_command flock || return 1
    mkdir -p -- "$(dirname -- "$lock_file")" 2>/dev/null || true
    # Refuse a symlinked lock path: flock would lock the target file.
    [[ ! -L "$lock_file" ]] || {
        ui_error "Refusing symlinked lock file: ${lock_file}"
        return 1
    }
    exec 8>>"$lock_file" || {
        ui_error "Unable to open lock file: ${lock_file}"
        return 1
    }
    local lock_timeout="${NVM_LOCK_TIMEOUT:-30}"
    [[ "$lock_timeout" =~ ^[0-9]+$ ]] || lock_timeout=30
    if ! flock -w "$lock_timeout" 8; then
        ui_error "Another nginx-vhost-generator operation is running; try again later."
        return 1
    fi
    NVM_LOCK_HELD=true
}
