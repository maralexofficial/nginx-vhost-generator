#!/usr/bin/env bash

# Wizard prompt primitives: tty handling, ask, yes/no.
# Split from vhost-wizard.sh by responsibility; behavior unchanged.

wizard_tty() { printf '%s' "${NVM_WIZARD_TTY:-/dev/tty}"; }
# Open the tty once on fd 3 so sequential reads advance (a plain
# file in tests, /dev/tty interactively).
wizard_open_tty() { exec 3< "$(wizard_tty)"; }
wizard_close_tty() { exec 3<&-; }
wizard_say() { printf '%s\n' "$*" >> "$(wizard_tty)"; }
# wizard_ask PROMPT DEFAULT -> WIZARD_ANSWER (EOF aborts)
wizard_ask() {
    local prompt="$1" default="${2:-}"
    if [[ -n "$default" ]]; then
        printf '%s [%s]: ' "$prompt" "$default" >> "$(wizard_tty)"
    else
        printf '%s: ' "$prompt" >> "$(wizard_tty)"
    fi
    IFS= read -r -u 3 WIZARD_ANSWER || return 1
    WIZARD_ANSWER="$(trim_whitespace "$WIZARD_ANSWER")"
    [[ -n "$WIZARD_ANSWER" ]] || WIZARD_ANSWER="$default"
}
# wizard_yes_no PROMPT DEFAULT(yes|no) -> 0 yes, 1 no, 2 abort
wizard_yes_no() {
    local hint='[y/N]'
    [[ "$2" == yes ]] && hint='[Y/n]'
    while true; do
        wizard_ask "$1 $hint" '' || return 2
        case "$WIZARD_ANSWER" in
            '') [[ "$2" == yes ]] && return 0 || return 1 ;;
            y|Y|yes|YES) return 0 ;;
            n|N|no|NO) return 1 ;;
            *) wizard_say "Please answer yes or no." ;;
        esac
    done
}

