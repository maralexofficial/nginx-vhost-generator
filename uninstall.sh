#!/usr/bin/env bash
set -Eeuo pipefail

# Uninstaller: removes program files and CLI links only.
# VHosts, certificates and logrotate rule are never removed.
# See docs/USER-GUIDE.md.

INSTALL_DIR="${NVM_INSTALL_DIR:-/opt/nginx-vhost-generator}"
BIN_DIR="${NVM_BIN_DIR:-/usr/local/bin}"
CONFIG_DIR="${NVM_CONFIG_DIR:-/etc/nginx-vhost-generator}"
TARGET="$BIN_DIR/nginx-vhost-generator"
UNINSTALL_TARGET="$BIN_DIR/nginx-vhost-generator-uninstall"
TEST_INSTALL="${NVM_TEST_INSTALL:-false}"

PURGE=false
YES=false

info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

usage() {
    printf 'Usage: bash uninstall.sh [--purge] [--yes]\n'
    printf '  --purge   Also remove the configuration directory %s.\n' "$CONFIG_DIR"
    printf '  --yes     Skip the confirmation prompt.\n'
    printf 'VHost configurations, site directories, certificates and the\n'
    printf 'logrotate rule are never removed.\n'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --purge) PURGE=true; shift ;;
        --yes) YES=true; shift ;;
        --*) fail "Unknown option: $1. See bash uninstall.sh --help." ;;
        *) fail "Unexpected argument: $1. See bash uninstall.sh --help." ;;
    esac
done

if [[ "$(uname -s)" != "Linux" ]]; then fail "Nginx VHost Manager currently supports Linux only."; fi
if [[ "$(id -u)" -ne 0 && ( "$INSTALL_DIR" == "/opt/nginx-vhost-generator" || "$BIN_DIR" == "/usr/local/bin" || "$CONFIG_DIR" == "/etc/nginx-vhost-generator" ) ]]; then
    fail "Run the uninstaller as root."
fi
if [[ "$TEST_INSTALL" != "true" ]]; then
    [[ "$INSTALL_DIR" == "/opt/nginx-vhost-generator" ]] || fail "Refusing a non-standard installation directory outside test mode: $INSTALL_DIR"
    [[ "$BIN_DIR" == "/usr/local/bin" && "$CONFIG_DIR" == "/etc/nginx-vhost-generator" ]] || fail "Refusing overridden system paths outside test mode."
fi

marker="$INSTALL_DIR/.nvm-install"
if [[ ! -f "$marker" || -L "$marker" || "$(head -n 1 "$marker")" != "nginx-vhost-generator:system:v1" ]]; then
    fail "Nginx VHost Manager is not installed at $INSTALL_DIR (no ownership marker). Refusing to remove an unknown directory."
fi

if [[ "$YES" != true ]]; then
    if [[ "$PURGE" == true ]]; then
        printf 'Remove %s, the CLI symlinks and the configuration directory %s? [type %s to confirm]: ' "$INSTALL_DIR" "$CONFIG_DIR" "yes"
    else
        printf 'Remove %s and the CLI symlinks (configuration in %s is kept)? [type %s to confirm]: ' "$INSTALL_DIR" "$CONFIG_DIR" "yes"
    fi
    # Confirmation reads the terminal, never piped stdin.
    [[ -r /dev/tty ]] || fail "No terminal for the confirmation prompt; re-run interactively or pass --yes."
    read -r answer < /dev/tty || fail "Uninstall cancelled."
    [[ "$answer" == yes ]] || fail "Uninstall cancelled."
fi

# Only our own CLI links are removed; a foreign file or link at a
# CLI path is left untouched and reported, never silently deleted.
remove_own_link() {
    local link="$1" target="$2"
    if [[ -L "$link" && "$(readlink -- "$link")" == "$target" ]]; then
        rm -f -- "$link"
    elif [[ -e "$link" || -L "$link" ]]; then
        warn "Foreign file at CLI path left untouched: $link"
    fi
}
remove_own_link "$TARGET" "$INSTALL_DIR/bin/nginx-vhost-generator"
remove_own_link "$UNINSTALL_TARGET" "$INSTALL_DIR/uninstall.sh"
rm -rf -- "$INSTALL_DIR"
if [[ "$PURGE" == true ]]; then
    if [[ -L "$CONFIG_DIR" ]]; then
        fail "Refusing to purge a symlinked configuration directory: $CONFIG_DIR"
    fi
    if [[ -e "$CONFIG_DIR" && ! -d "$CONFIG_DIR" ]]; then
        fail "Configuration path exists but is not a directory: $CONFIG_DIR"
    fi
    rm -rf -- "$CONFIG_DIR"
    info "Configuration directory removed: $CONFIG_DIR"
else
    info "Configuration kept: $CONFIG_DIR"
fi
info "VHost configurations, site directories, certificates and the logrotate rule were left untouched."
success "Nginx VHost Manager uninstalled."
