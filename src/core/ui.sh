#!/usr/bin/env bash

UI_RESET=''
UI_BOLD=''
UI_BLUE=''
UI_CYAN=''
UI_GREEN=''
UI_YELLOW=''
UI_RED=''
UI_WHITE=''

ui_init() {
    if [[ -t 1 && "${TERM:-}" != "dumb" && -z "${NO_COLOR:-}" ]]; then
        UI_RESET=$'\033[0m'
        UI_BOLD=$'\033[1m'
        UI_BLUE=$'\033[34m'
        UI_CYAN=$'\033[36m'
        UI_GREEN=$'\033[32m'
        UI_YELLOW=$'\033[33m'
        UI_RED=$'\033[31m'
        UI_WHITE=$'\033[97m'
    fi
}

ui_rule() {
    printf '%s\n' '============================================================'
}

ui_header() {
    printf '\n%s%s%s\n' "$UI_BOLD$UI_CYAN" ' _   _       _                   __  __' "$UI_RESET"
    printf '%s%s%s\n' "$UI_BOLD$UI_CYAN" '| \\ | | __ _(_)_ __   __ _  ___  \\ \\/ /' "$UI_RESET"
    printf '%s%s%s\n' "$UI_BOLD$UI_CYAN" '|  \\| |/ _` | |  _ \\ / _` |/ _ \\  \\  / ' "$UI_RESET"
    printf '%s%s%s\n' "$UI_BOLD$UI_CYAN" '| |\\  | (_| | | | | | (_| |  __/  /  \\' "$UI_RESET"
    printf '%s%s%s\n' "$UI_BOLD$UI_CYAN" '|_| \\_|\\__, |_|_| |_|\\__, |\\___| /_/\\_\\' "$UI_RESET"
    printf '%s%s%s\n' "$UI_BOLD$UI_CYAN" '        |___/         |___/' "$UI_RESET"
    printf '\n%s%s%s\n' "$UI_BOLD$UI_WHITE" 'Nginx VHost Manager' "$UI_RESET"
    printf '%s\n' 'Debian Server Administration'
    ui_rule
}

ui_status() {
    local label="$1" state="$2" color
    case "$state" in
        OK) color="$UI_GREEN" ;;
        WARN) color="$UI_YELLOW" ;;
        FAIL) color="$UI_RED" ;;
        *) color="$UI_CYAN" ;;
    esac
    printf '  %-34s %s[%s]%s\n' "$label" "$color" "$state" "$UI_RESET"
}

ui_info() { printf '%s[INFO]%s %s\n' "$UI_BLUE" "$UI_RESET" "$*"; }
ui_success() { printf '%s[ OK ]%s %s\n' "$UI_GREEN" "$UI_RESET" "$*"; }
ui_warning() { printf '%s[WARN]%s %s\n' "$UI_YELLOW" "$UI_RESET" "$*"; }
ui_error() { printf '%s[FAIL]%s %s\n' "$UI_RED" "$UI_RESET" "$*" >&2; }

# Asks for explicit confirmation. Prints the prompt and reads one line
# from stdin; only an exact `yes` confirms. Returns 1 otherwise.
# Usage: ui_confirm "Delete VHost example.com?"
ui_confirm() {
    local answer
    read -r -p "$1 [type 'yes' to confirm]: " answer || return 1
    [[ "$answer" == yes ]]
}

ui_section() {
    printf '\n%s%s%s\n' "$UI_BOLD$UI_WHITE" "$1" "$UI_RESET"
    printf '%s\n' '------------------------------------------------------------'
}
