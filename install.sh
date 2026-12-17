#!/usr/bin/env bash
set -Eeuo pipefail

# Nginx VHost Manager installer.
#
# Installs the tool into the canonical layout: program files under
# /opt/nginx-vhost-generator, CLI symlink
# /usr/local/bin/nginx-vhost-generator, configuration in
# /etc/nginx-vhost-generator.
#
# Source selection (development vs. production):
#   default / --channel stable
#       Latest stable GitHub Release, SHA256-verified, fail-closed
#       when no release/asset/checksum can be verified. There is no
#       silent fallback to main.
#   --version vX.Y.Z
#       Exactly that stable GitHub Release.
#   --channel dev
#       The mutable main branch (development only, warned about).
#   local checkout without a selection
#       Installs from that checkout and downloads nothing.
#
# What install.sh does, in order:
#   1. Refuses when the tool is already installed (ownership marker);
#      use update.sh for updates.
#   2. Obtains and validates the selected source tree.
#   3. Checks that nginx and logrotate are installed (hard requirements) — before
#      any installation write: if one is missing, the installer
#      asks once whether to install it from APT (explicit yes only,
#      default No; the prompt reads from /dev/tty). Declining, or no
#      terminal, aborts with a clear error and nothing is written,
#      so install.sh can simply be re-run after it is installed
#      manually. NVM_AUTO_INSTALL_DEPS=true installs them without
#      asking.
#   4. Copies the program files (excluding .git, .env, REPORT.md and
#      tests/), writes the ownership marker (with channel/version)
#      and the stub manifest.
#   5. Creates the CLI symlink and the configuration directory;
#      copies .env.example to /etc/nginx-vhost-generator/.env when
#      no .env exists yet (0600, root-owned).
#   6. Asks about the remaining (optional) missing dependencies
#      (certbot) and installs the chosen ones from APT —
#      only after an explicit yes (or NVM_AUTO_INSTALL_DEPS=true).
#      Declining only warns. Then ensures the managed logrotate rule.
#   7. Verifies the installation with `--version` and a `--list`
#      smoke check.
# No VHost configuration is created, changed or deleted. No package
# is installed without the user explicitly confirming it. No secret
# is written to any log.

# Local-tree-only entrypoint: channel logic lives in bootstrap.sh.
# Piped in alone (curl|bash) there is no local tree, so refuse and
# point at the bootstrap instead of downloading anything here.
nvm_script="${BASH_SOURCE[0]:-}"
nvm_dir=""
[[ -n "$nvm_script" && -f "$nvm_script" ]] \
    && nvm_dir="$(cd -- "$(dirname -- "$nvm_script")" && pwd -P)"
if [[ -z "$nvm_dir" || ! -f "$nvm_dir/bootstrap/installer-common.sh" \
    || -L "$nvm_dir/bootstrap/installer-common.sh" ]]; then
    printf '[FAIL] install.sh is local-tree-only and must not be piped alone. Use the bootstrap: curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/bootstrap.sh | sudo bash -s -- %s
' "install" >&2
    exit 1
fi
# shellcheck disable=SC1091
source "$nvm_dir/bootstrap/installer-common.sh"

INSTALL_DIR="${NVM_INSTALL_DIR:-/opt/nginx-vhost-generator}"
BIN_DIR="${NVM_BIN_DIR:-/usr/local/bin}"
CONFIG_DIR="${NVM_CONFIG_DIR:-/etc/nginx-vhost-generator}"
TARGET="$BIN_DIR/nginx-vhost-generator"
INSTALL_SOURCE="${NVM_INSTALL_SOURCE:-system}"
ALLOW_REINSTALL="${NVM_ALLOW_REINSTALL:-false}"
TEST_INSTALL="${NVM_TEST_INSTALL:-false}"
# Set by nvm_installer_resolve_source for a downloaded source.
# shellcheck disable=SC2034
TEMP_DIR=""
nvm_installer_traps "Installation"


usage() {
    printf 'Usage: bash install.sh
'
    printf 'Local-tree-only installer; channel selection lives in bootstrap.sh:
'
    printf '  bash bootstrap.sh install [--channel stable|dev] [--version vX.Y.Z]
'
}

for arg in "$@"; do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
        --channel|--channel=*|--version|--version=*)
            fail "Channel selection lives in bootstrap.sh: bash bootstrap.sh install $arg" ;;
        *) fail "Unknown option: $arg. See install.sh --help." ;;
    esac
done

nvm_installer_require_linux_root "system-wide installer" "install.sh" "$INSTALL_DIR" "$BIN_DIR" "$CONFIG_DIR"
nvm_installer_require_commands
nvm_installer_validate_paths "$INSTALL_DIR" "$BIN_DIR" "$CONFIG_DIR" "$TEST_INSTALL"

marker="$INSTALL_DIR/.nvm-install"
if [[ -e "$marker" || -L "$marker" ]]; then
    [[ -f "$marker" && ! -L "$marker" && "$(head -n 1 "$marker")" == "nginx-vhost-generator:system:v1" ]] \
        || fail "Installation ownership marker is invalid: $marker"
    if [[ "$ALLOW_REINSTALL" != "true" ]]; then
        fail "Nginx VHost Manager is already installed at $INSTALL_DIR. Use the bootstrap to update it (curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/bootstrap.sh | sudo bash -s -- update) instead of re-running install.sh. Set NVM_ALLOW_REINSTALL=true only if you really mean a full reinstall."
    fi
fi
[[ "$INSTALL_SOURCE" == "system" ]] || fail "Invalid installation source."
nvm_installer_refuse_foreign_install_dir "$INSTALL_DIR"

nvm_installer_resolve_source "${BASH_SOURCE[0]:-}" "$INSTALL_DIR" "Installing"
nvm_installer_load_validated_source "$SOURCE_ROOT" "$SOURCE_CHANNEL"
SOURCE_VERSION="$NVM_INSTALLER_SOURCE_VERSION"

# nginx and logrotate are hard requirements, so the gates run here — after source validation, before
# the first installation write. A failed gate leaves nothing behind,
# so install.sh can simply be re-run after nginx is installed
# manually. The modules are sourced exactly once.
nvm_installer_source_modules "$SOURCE_ROOT"
# The gate prints the abort reason itself; nothing is written yet.
dependencies_require_nginx || exit 1
dependencies_require_logrotate || exit 1

info "Preparing installation directory: $INSTALL_DIR"
install -d -m 0755 "$INSTALL_DIR"
INSTALL_REAL="$(cd -- "$INSTALL_DIR" && pwd -P)"
[[ "$INSTALL_REAL" == "$INSTALL_DIR" ]] || fail "Installation directory resolves through a symlink: $INSTALL_DIR"
nvm_installer_copy_source "$SOURCE_ROOT" "$INSTALL_DIR"
nvm_installer_chmod_entrypoints "$INSTALL_DIR"
nvm_installer_write_marker "$INSTALL_DIR" "$INSTALL_SOURCE" "$SOURCE_CHANNEL" "$SOURCE_VERSION" "$SOURCE_TAG" "$SOURCE_REF" "$SOURCE_COMMIT"
nvm_installer_write_stub_manifest "$INSTALL_DIR"
nvm_installer_install_links "$INSTALL_DIR" "$BIN_DIR"

nvm_installer_ensure_config_dirs "$CONFIG_DIR"
if [[ ! -e "$CONFIG_DIR/.env" ]]; then
    install -o root -g root -m 0600 "$INSTALL_DIR/.env.example" "$CONFIG_DIR/.env"
    info "Created $CONFIG_DIR/.env from the template — edit it to set CLOUDFLARE_API_TOKEN for DNS-01 certificates."
fi

nvm_installer_ensure_optional "$INSTALL_DIR" "$TARGET"

info "Verifying the installation..."
"$TARGET" --version || fail "Installed CLI does not respond to --version. The installation is marked at $INSTALL_DIR; remove it with uninstall.sh before retrying."
"$TARGET" --list >/dev/null || fail "Installed CLI does not respond to --list. The installation is marked at $INSTALL_DIR; remove it with uninstall.sh before retrying."
if [[ "$SOURCE_CHANNEL" == "local" ]]; then
    SOURCE_DESCRIPTION="local checkout"
else
    SOURCE_DESCRIPTION="$SOURCE_CHANNEL channel${SOURCE_TAG:+ $SOURCE_TAG}"
fi
success "Nginx VHost Manager $SOURCE_VERSION installed at $INSTALL_DIR ($SOURCE_DESCRIPTION)."
info "Next steps: edit the stubs under $INSTALL_DIR/src/templates/ to match your VHost standard, drop custom stub types into $CONFIG_DIR/stubs/ (see '$TARGET --list-stubs'), then run '$TARGET --help'."
