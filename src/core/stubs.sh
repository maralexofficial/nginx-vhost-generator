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

# Resolves the HTTP stub for a VHost type (builtin or custom stub;
# custom stubs are validated at load, see custom-stubs.sh).
vhost_template_path() {
    vhost_stub_resolve "$1" || return 1
    printf '%s' "$STUB_HTTP"
}

# Resolves the HTTPS stub for a VHost type.
vhost_https_template_path() {
    vhost_stub_resolve "$1" || return 1
    printf '%s' "$STUB_HTTPS"
}

# Resolves the `location /` fragment for a VHost type. A custom stub
# without its own location fragment uses the based-on builtin one.
vhost_location_template_path() {
    vhost_stub_resolve "$1" || return 1
    printf '%s' "$STUB_LOCATION"
}

# Shared fragment: the `location /` block that redirects HTTP to HTTPS.
vhost_https_redirect_location_path() {
    printf '%s/src/templates/locations/https-redirect.stub' "$APP_ROOT"
}

# Applies the --forwarded-for overwrite mode to a rendered proxy/node
