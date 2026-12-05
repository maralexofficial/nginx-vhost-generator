#!/usr/bin/env bash

command_exists() {
    command -v -- "$1" >/dev/null 2>&1
}

is_root() {
    [[ "${EUID}" -eq 0 ]]
}

require_command() {
    local command_name="$1"
    if ! command_exists "$command_name"; then
        printf 'Required command not found: %s\n' "$command_name" >&2
        return 1
    fi
}

trim_whitespace() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    printf '%s' "$value"
}
