#!/usr/bin/env bash
set -Eeuo pipefail

# Nginx VHost Manager uninstaller.
#
# Removes the program files under /opt/nginx-vhost-generator and the
# CLI symlinks. The configuration directory /etc/nginx-vhost-generator
# is removed only with --purge. VHost configurations, site
# directories, certificates and the logrotate rule are NEVER removed:
# they belong to the live websites, not to the tool.
#
# Usage: uninstall.sh [--purge] [--yes]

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
    printf 'Usage: uninstall.sh [--purge] [--yes]\n'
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
        --*) fail "Unknown option: $1. See uninstall.sh --help." ;;
        *) fail "Unexpected argument: $1. See uninstall.sh --help." ;;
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
    read -r answer || fail "Uninstall cancelled."
    [[ "$answer" == yes ]] || fail "Uninstall cancelled."
fi

rm -f -- "$TARGET" "$UNINSTALL_TARGET"
rm -rf -- "$INSTALL_DIR"
if [[ "$PURGE" == true ]]; then
    rm -rf -- "$CONFIG_DIR"
    info "Configuration directory removed: $CONFIG_DIR"
else
    info "Configuration kept: $CONFIG_DIR"
fi
info "VHost configurations, site directories, certificates and the logrotate rule were left untouched."
success "Nginx VHost Manager uninstalled."
