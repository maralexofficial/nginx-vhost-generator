#!/usr/bin/env bash
set -Eeuo pipefail

# Local-checkout migration into the canonical layout; never downloads.
# VHosts and certificates stay untouched. See docs/USER-GUIDE.md.

# Local-tree-only like install.sh/update.sh: piped alone there is no
# checkout to migrate from, so refuse instead of guessing.
nvm_script="${BASH_SOURCE[0]:-}"
if [[ -z "$nvm_script" || ! -f "$nvm_script" ]]; then
    printf '[FAIL] migrate.sh is local-tree-only and must not be piped alone. Run it from a checkout: bash migrate.sh [SOURCE_DIR]\n' >&2
    exit 1
fi

INSTALL_DIR="${NVM_INSTALL_DIR:-/opt/nginx-vhost-generator}"
BIN_DIR="${NVM_BIN_DIR:-/usr/local/bin}"
CONFIG_DIR="${NVM_CONFIG_DIR:-/etc/nginx-vhost-generator}"
TARGET="$BIN_DIR/nginx-vhost-generator"
TEST_INSTALL="${NVM_TEST_INSTALL:-false}"

fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

usage() {
    printf 'Usage: bash migrate.sh [SOURCE_DIR]\n'
    printf '  SOURCE_DIR        Checked-out repository to migrate (default: the current directory).\n'
    printf 'Migration is local-only and downloads nothing; use update.sh afterwards\n'
    printf 'to move to the latest stable release.\n'
}

[[ $# -le 1 ]] || { usage >&2; fail "Only one source directory may be given."; }
SOURCE_ARG="${1:-.}"
case "$SOURCE_ARG" in
    -h|--help) usage; exit 0 ;;
esac

SOURCE_ROOT="$(cd -- "$SOURCE_ARG" && pwd -P)" || fail "Source directory does not exist: $SOURCE_ARG"
[[ -f "$SOURCE_ROOT/bootstrap/installer-common.sh" ]] || fail "Source does not look like a tool checkout (missing bootstrap/installer-common.sh): $SOURCE_ROOT"
# shellcheck disable=SC1091
source "$SOURCE_ROOT/bootstrap/installer-common.sh"
TEMP_DIR=""
nvm_installer_traps "Migration"
nvm_installer_require_linux_root "migration" "" "$INSTALL_DIR" "$BIN_DIR" "$CONFIG_DIR"
nvm_installer_require_commands
nvm_installer_validate_paths "$INSTALL_DIR" "$BIN_DIR" "$CONFIG_DIR" "$TEST_INSTALL"
nvm_installer_require_source_files "$SOURCE_ROOT"
SOURCE_VERSION="$(nvm_installer_source_version "$SOURCE_ROOT")"
[[ "$SOURCE_ROOT" != "$INSTALL_DIR" ]] || fail "Source and installation directory are the same; nothing to migrate."

if [[ -f "$INSTALL_DIR/.nvm-install" && ! -L "$INSTALL_DIR/.nvm-install" && "$(head -n 1 "$INSTALL_DIR/.nvm-install")" == "nginx-vhost-generator:system:v1" ]]; then
    fail "Nginx VHost Manager is already installed at $INSTALL_DIR. Use update.sh to update it instead of migrating."
fi
if [[ -e "$INSTALL_DIR" && ! -d "$INSTALL_DIR" ]]; then fail "Installation path exists but is not a directory: $INSTALL_DIR"; fi
nvm_installer_refuse_foreign_install_dir "$INSTALL_DIR"

# nginx and logrotate are hard requirements, so the gates run here — after source validation and the
# already-installed refusal, before the first move or copy. A
# failed gate leaves nothing behind, so migrate.sh can simply be
# re-run after nginx is installed manually. The modules are sourced
# from the source checkout; they are sourced exactly once —
# config.sh declares readonly variables, so sourcing it a second
# time below would fail.
nvm_installer_source_modules "$SOURCE_ROOT"
# The gate prints the abort reason itself; nothing is moved yet.
dependencies_require_nginx || exit 1
dependencies_require_logrotate || exit 1

info "Migrating $SOURCE_ROOT to $INSTALL_DIR..."
install -d -m 0755 "$INSTALL_DIR"
INSTALL_REAL="$(cd -- "$INSTALL_DIR" && pwd -P)"
[[ "$INSTALL_REAL" == "$INSTALL_DIR" ]] || fail "Installation directory resolves through a symlink: $INSTALL_DIR"
nvm_installer_copy_source "$SOURCE_ROOT" "$INSTALL_DIR"
nvm_installer_chmod_entrypoints "$INSTALL_DIR"
nvm_installer_write_marker "$INSTALL_DIR" "migrate" "local" "$SOURCE_VERSION" "" ""
nvm_installer_write_stub_manifest "$INSTALL_DIR"
nvm_installer_install_links "$INSTALL_DIR" "$BIN_DIR"
nvm_installer_ensure_config_dirs "$CONFIG_DIR"
if [[ ! -e "$CONFIG_DIR/.env" && -f "$SOURCE_ROOT/.env" && ! -L "$SOURCE_ROOT/.env" ]]; then
    # Carry the checkout .env over instead of silently losing it.
    install -o root -g root -m 0600 "$SOURCE_ROOT/.env" "$CONFIG_DIR/.env"
    info "Migrated the checkout .env to $CONFIG_DIR/.env (0600)."
elif [[ ! -e "$CONFIG_DIR/.env" ]]; then
    install -o root -g root -m 0600 "$INSTALL_DIR/.env.example" "$CONFIG_DIR/.env"
    info "Created $CONFIG_DIR/.env from the template — edit it to set CLOUDFLARE_API_TOKEN for DNS-01 certificates."
else
    info "Existing $CONFIG_DIR/.env left untouched."
    if [[ -f "$SOURCE_ROOT/.env" ]]; then
        warn "The checkout .env at $SOURCE_ROOT/.env was NOT copied because $CONFIG_DIR/.env already exists; merge it manually if needed."
    fi
fi

nvm_installer_ensure_optional "$INSTALL_DIR" "$TARGET"

info "Verifying the migration..."
"$TARGET" --version || fail "Migrated CLI does not respond to --version."
"$TARGET" --list >/dev/null || fail "Migrated CLI does not respond to --list."
success "Nginx VHost Manager $SOURCE_VERSION migrated to $INSTALL_DIR (local checkout)."
info "Existing VHosts are untouched. Take them over one at a time with '$TARGET --adopt DOMAIN' (backup + diff + confirmation)."
