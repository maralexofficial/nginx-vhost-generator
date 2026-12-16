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

# Prints the marker lines recording the independently toggleable
# --no-access-log and --forwarded-for overwrite settings, so
# --regenerate and --enable-ssl preserve each one. Defaults (access
# log on, forwarded-for append) need no marker.
# Usage: vhost_print_option_markers ACCESS_LOG(on|off) FORWARDED_FOR(append|overwrite)
vhost_print_option_markers() {
    [[ "$1" == off ]] && printf '# NVM access-log: off\n'
    [[ "$2" == overwrite ]] && printf '# NVM forwarded-for: overwrite\n'
    return 0
}

# Reads the VHost type from the `# NVM type:` marker of a generated config.
vhost_type_from_config() {
    local config_file="$1" type
    type="$(grep -m1 -E '^# NVM type: [a-z]+$' "$config_file" | sed -E 's/^# NVM type: //')" || return 1
    [[ -n "$type" ]] || return 1
    printf '%s' "$type"
}
