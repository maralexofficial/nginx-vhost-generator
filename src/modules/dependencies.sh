#!/usr/bin/env bash

# Interactive dependency handling for install.sh, update.sh and
# migrate.sh.
#
# nginx is a HARD requirement: without it this tool cannot do
# anything (--create, --adopt, --enable-ssl and --list all need
# nginx), so `dependencies_require_nginx()` runs in all three
# scripts BEFORE their first write. When nginx is missing it asks
# once whether to install it from APT; declining, or no terminal,
# aborts the script with a clear error and nothing written, so the
# script can simply be re-run after nginx is installed manually.
#
# certbot and logrotate are OPTIONAL: for each missing one the
# installer asks first and installs the package from APT only on an
# explicit yes (default answer: No). Declining only warns — the run
# continues either way; the warning states what will not work.
# No dependency is ever installed silently.
#
# The prompt reads from /dev/tty, never from stdin: the installer is
# commonly run as `curl ... | sudo bash`, where stdin is the download
# pipe. The prompt is printed to stderr (the terminal) and is never
# redirected away — an invisible prompt is worse than a skipped
# install. When no terminal is available (non-interactive run, CI,
# piped without a TTY) the installer does not hang and does not
# prompt: the optional prompts warn and continue, the nginx gate
# aborts with guidance instead.
#
# Automation and tests can opt into unattended installation with
# NVM_AUTO_INSTALL_DEPS=true (also accepts 1/yes). There is no CLI
# flag for this: a flag cannot compose with the `curl ... | sudo bash`
# one-liner, an environment variable can.
#
# Requires: helpers.sh (command_exists, require_root, require_command)
# and ui.sh (ui_info, ui_success, ui_warning, ui_error).

DEPENDENCIES_APT_UPDATED=false

# True when unattended dependency installation was requested.
dependencies_auto_install_enabled() {
    local value="${NVM_AUTO_INSTALL_DEPS:-}"
    value="${value,,}"
    case "$value" in
        1|true|yes) return 0 ;;
        *) return 1 ;;
    esac
}

# True when a terminal is available for an interactive prompt.
# This must actually open /dev/tty: a permission test such as
# `[[ -r /dev/tty ]]` is not enough, because /dev/tty is
# world-readable and the test succeeds even when the process has no
# controlling terminal (open would fail with ENXIO).
dependencies_has_tty() {
    { : < /dev/tty; } 2>/dev/null
}

# Installs one APT package (Debian only). Runs `apt-get update` at
# most once per process. Returns 0 when `apt-get install` succeeded.
dependencies_apt_install() {
    local package="$1"
    require_root || return 1
    require_command apt-get || return 1
    if [[ "$DEPENDENCIES_APT_UPDATED" != "true" ]]; then
        ui_info "Refreshing APT package metadata..."
        apt-get update || {
            ui_error "APT package index update failed. ${package} was not installed."
            return 1
        }
        DEPENDENCIES_APT_UPDATED=true
    fi
    ui_info "Installing ${package} from the configured Debian package repositories..."
    apt-get install --yes "$package" || {
        ui_error "${package} installation failed."
        return 1
    }
}

# Reads one yes/no answer from /dev/tty (never from stdin: under
# `curl|bash` stdin is the download pipe). The caller must have
# checked dependencies_has_tty() first and must have printed the
# question context to stderr already; the prompt itself is printed
# by `read -p` to stderr. Never redirect stderr away from this
# read: a prompt the user cannot see cannot be answered. Returns 0
# only on an explicit yes (y/yes, any case); anything else,
# including an empty answer or EOF, counts as no.
dependencies_ask_yes_no() {
    local prompt="$1" answer=""
    if ! read -r -p "$prompt" answer < /dev/tty; then
        answer=""
    fi
    case "$answer" in
        y|Y|yes|YES|Yes) return 0 ;;
        *) return 1 ;;
    esac
}

# Asks about one missing dependency and installs it from APT only on
# an explicit yes.
#
# Usage: dependencies_prompt_install BINARY PACKAGE PURPOSE CONSEQUENCE
#   BINARY      command to check (nginx, certbot, logrotate)
#   PACKAGE     APT package to install (same name here)
#   PURPOSE     what the dependency is needed for
#   CONSEQUENCE what will not work without it (shown when declined)
#
# The nginx prompt additionally warns that installing nginx from APT
# starts the nginx service immediately and binds ports 80/443: on a
# host where nginx is deliberately absent or another web server runs,
# that changes the running system — it is not just a package install.
# Certbot and logrotate carry no such note (no service, no ports).
#
# Returns 0 when the binary is available afterwards, 1 otherwise
# (missing and declined, no terminal, or installation failed).
dependencies_prompt_install() {
    local binary="$1" package="$2" purpose="$3" consequence="$4"
    if command_exists "$binary"; then
        return 0
    fi
    if dependencies_auto_install_enabled; then
        ui_info "${binary} is missing; installing ${package} from APT (NVM_AUTO_INSTALL_DEPS is set)..."
        if dependencies_apt_install "$package" && command_exists "$binary"; then
            ui_success "${package} is installed."
            return 0
        fi
        ui_warning "${consequence}"
        return 1
    fi
    if ! dependencies_has_tty; then
        ui_warning "${binary} is not installed (${purpose}). ${consequence} (No terminal is available, so the installer did not ask; set NVM_AUTO_INSTALL_DEPS=true to install missing dependencies without asking.)"
        return 1
    fi
    # The question goes to stderr (the terminal) and the answer is
    # read from /dev/tty — never from stdin, which is the download
    # pipe under curl|bash. Never redirect stderr away from this
    # read: a prompt the user cannot see cannot be answered.
    printf '%s\n' "${binary} is not installed (${purpose})." >&2
    if [[ "$binary" == "nginx" ]]; then
        printf '%s\n' "Note: installing nginx from APT starts the nginx service immediately and binds ports 80/443. On a host where nginx is deliberately absent or another web server is running, this changes the running system — it is not just a package install." >&2
    fi
    if dependencies_ask_yes_no "Install ${package} from APT now? [y/N]: "; then
        if dependencies_apt_install "$package" && command_exists "$binary"; then
            ui_success "${package} is installed."
            return 0
        fi
        ui_warning "${consequence}"
        return 1
    fi
    ui_warning "${consequence}"
    return 1
}

# Hard-requirement gate for nginx. Called by install.sh, update.sh
# and migrate.sh BEFORE their first write, so a failed gate leaves
# nothing behind and the script can simply be re-run after nginx
# is installed manually.
#
#   nginx present                     -> returns 0, silently.
#   nginx missing + auto-install      -> installs from APT without
#                                        asking; returns 0 on success.
#   nginx missing + terminal + yes    -> installs from APT, verifies
#                                        the binary, returns 0.
#   nginx missing + terminal + no     -> prints the abort reason and
#                                        what to do, returns 1.
#   nginx missing + no terminal       -> prints the abort reason and
#                                        what to do, returns 1 (never
#                                        hangs, never prompts).
#   APT install fails / binary still  -> prints an error, returns 1.
#     missing
#
# The abort message always states the consequence first — without
# nginx this tool cannot do anything: --create, --adopt,
# --enable-ssl and --list all need nginx — and then what to do:
# install nginx first and run the script again, or run it
# interactively and answer yes, or set NVM_AUTO_INSTALL_DEPS=true.
# The nginx service warning (APT starts the service immediately and
# binds ports 80/443) is printed with the interactive prompt, as in
# dependencies_prompt_install().
#
# The caller aborts on a non-zero return (for example
# `dependencies_require_nginx || exit 1`); this function only
# prints the reason, it never exits itself, so it stays testable.
dependencies_require_nginx() {
    if command_exists nginx; then
        return 0
    fi
    if dependencies_auto_install_enabled; then
        ui_info "nginx is missing; installing it from APT (NVM_AUTO_INSTALL_DEPS is set)..."
        if dependencies_apt_install nginx && command_exists nginx; then
            ui_success "nginx is installed."
            return 0
        fi
        ui_error "nginx installation failed. This tool manages Nginx virtual hosts and cannot do anything without nginx."
        ui_error "Install nginx first (for example: apt-get install nginx) and run this script again."
        return 1
    fi
    if ! dependencies_has_tty; then
        ui_error "Aborting: nginx is not installed. This tool manages Nginx virtual hosts: without nginx, no command works (--create, --adopt, --enable-ssl and --list all need nginx), so this script will not proceed."
        ui_error "Install nginx first (for example: apt-get install nginx) and run this script again — or run it interactively and answer yes, or set NVM_AUTO_INSTALL_DEPS=true to install nginx without asking. No terminal is available, so this script did not ask."
        return 1
    fi
    printf '%s\n' "nginx is not installed. This tool manages Nginx virtual hosts: without nginx, no command works (--create, --adopt, --enable-ssl and --list all need nginx) — without nginx this script will not proceed." >&2
    printf '%s\n' "Note: installing nginx from APT starts the nginx service immediately and binds ports 80/443. On a host where nginx is deliberately absent or another web server is running, this changes the running system — it is not just a package install." >&2
    if dependencies_ask_yes_no "Install nginx from APT now? [y/N]: "; then
        if dependencies_apt_install nginx && command_exists nginx; then
            ui_success "nginx is installed."
            return 0
        fi
        ui_error "nginx installation failed. This tool manages Nginx virtual hosts and cannot do anything without nginx."
        ui_error "Install nginx first (for example: apt-get install nginx) and run this script again."
        return 1
    fi
    ui_error "Aborting: nginx is required but was not installed. This tool manages Nginx virtual hosts and cannot do anything without nginx."
    ui_error "Install nginx first (for example: apt-get install nginx) and run this script again — or run this script again and answer yes, or set NVM_AUTO_INSTALL_DEPS=true to install nginx without asking."
    return 1
}

# Asks about every OPTIONAL missing dependency (certbot, logrotate).
# nginx is NOT handled here: it is a hard requirement enforced by
# dependencies_require_nginx() before the first write in install.sh,
# update.sh and migrate.sh. Always returns 0: a declined optional
# dependency only warns and never fails the run.
dependencies_ensure_optional() {
    dependencies_prompt_install certbot certbot "certificate issuance (certbot certonly)" "Continuing without Certbot: certificate requests (--request-certificate) will not work until Certbot is installed." || true
    dependencies_prompt_install logrotate logrotate "rotating the per-VHost logs" "Continuing without logrotate: VHost logs will not be rotated until it is installed." || true
}
