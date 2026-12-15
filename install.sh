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
#   3. Checks that nginx is installed (hard requirement) — before
#      any installation write: if nginx is missing, the installer
#      asks once whether to install it from APT (explicit yes only,
#      default No; the prompt reads from /dev/tty). Declining, or no
#      terminal, aborts with a clear error and nothing is written,
#      so install.sh can simply be re-run after nginx is installed
#      manually. NVM_AUTO_INSTALL_DEPS=true installs nginx without
#      asking.
#   4. Copies the program files (excluding .git, .env, REPORT.md and
#      tests/), writes the ownership marker (with channel/version)
#      and the stub manifest.
#   5. Creates the CLI symlink and the configuration directory;
#      copies .env.example to /etc/nginx-vhost-generator/.env when
#      no .env exists yet (0600, root-owned).
#   6. Asks about the remaining (optional) missing dependencies
#      (certbot, logrotate) and installs the chosen ones from APT —
#      only after an explicit yes (or NVM_AUTO_INSTALL_DEPS=true).
#      Declining only warns. Then ensures the managed logrotate rule.
#   7. Verifies the installation with `--version` and a `--list`
#      smoke check.
# No VHost configuration is created, changed or deleted. No package
# is installed without the user explicitly confirming it. No secret
# is written to any log.

# Shared bootstrap loader (deliberately minimal inline code): source
# bootstrap/release-channel.sh from the local tree next to this script
# when there is one (clone or downloaded copy -- same provenance as
# the script itself). Piped in via curl|bash there is no local tree,
# so download the helper from the same repository
# (NVM_BOOTSTRAP_REF, default main) and source it only after
# verifying its SHA256 against the hash embedded below; any failure
# is fail-closed and unverified code is never sourced. To pin the
# bootstrap as well as the payload, fetch this script from a release
# tag and set NVM_BOOTSTRAP_REF to the same tag.
NVM_RELEASE_CHANNEL_SHA256="858b3e30937909dba8ce28ca7935e2458fd1e41fef48acd412a3a6849066a8cb"; NVM_INSTALLER_COMMON_SHA256="b630fd9b45559739c6d4daca1f5ab7c6c5feac47de2b845c2252ebe1a58fa176"
nvm_script="${BASH_SOURCE[0]:-}"; nvm_dir=""; [[ -f "$nvm_script" ]] && nvm_dir="$(cd -- "$(dirname -- "$nvm_script")" && pwd -P)"
# Installer slug: NVM_REPO wins, else clone origin (https/ssh/scp
# incl. SSH aliases), else default; helpers stay SHA256-verified.
nvm_repo="${NVM_REPO:-}"; if [[ -z "$nvm_repo" ]]; then for nvm_probe in "$nvm_dir" "$PWD"; do [[ -n "$nvm_probe" && -d "$nvm_probe" ]] || continue; nvm_origin="$(git -C "$nvm_probe" remote get-url origin 2>/dev/null || true)"; nvm_repo="$(printf '%s' "$nvm_origin" | sed -E 's#/$##; s#\.git$##; s#/$##; s#^(https?|git)://github\.com/##; s#^ssh://[^/]+/##; s#^([^/@:]+@)?[^/:]+:##')"; [[ "$nvm_repo" =~ ^[A-Za-z0-9_.-]+/nginx-vhost-generator$ ]] && break; nvm_repo=""; done; fi
nvm_repo="${nvm_repo:-maralexofficial/nginx-vhost-generator}"; for nvm_helper in release-channel installer-common; do nvm_expected="$NVM_RELEASE_CHANNEL_SHA256"; [[ "$nvm_helper" == installer-common ]] && nvm_expected="$NVM_INSTALLER_COMMON_SHA256"
    # shellcheck disable=SC1090
    if [[ -n "$nvm_dir" && -f "$nvm_dir/bootstrap/$nvm_helper.sh" && ! -L "$nvm_dir/bootstrap/$nvm_helper.sh" ]]; then source "$nvm_dir/bootstrap/$nvm_helper.sh"; else nvm_tmp="$(mktemp -d)" && curl --fail --silent --show-error --location "https://raw.githubusercontent.com/${nvm_repo}/${NVM_BOOTSTRAP_REF:-main}/bootstrap/$nvm_helper.sh" -o "$nvm_tmp/$nvm_helper.sh" && [[ "$(sha256sum "$nvm_tmp/$nvm_helper.sh" 2>/dev/null | awk '{print $1}')" == "$nvm_expected" ]] && source "$nvm_tmp/$nvm_helper.sh" && rm -rf -- "$nvm_tmp" || { rm -rf -- "${nvm_tmp:-/nonexistent}"; printf '[FAIL] Could not load verified bootstrap/%s.sh (fail-closed).
' "$nvm_helper" >&2; exit 1; }; fi
done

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
    printf 'Usage: bash install.sh [--channel stable|dev] [--version vX.Y.Z]\n'
    printf '  --channel stable  Install the latest stable GitHub Release (default).\n'
    printf '  --channel dev     Install the mutable main branch (development only).\n'
    printf '  --version vX.Y.Z  Install exactly this stable release.\n'
    printf 'Environment: NVM_CHANNEL, NVM_VERSION, NVM_REPO, NVM_BOOTSTRAP_REF.\n'
    printf 'Running from a local clone without a channel/version selection\n'
    printf 'installs from that clone (development checkout) and downloads nothing.\n'
}

nvm_channel_init "$nvm_dir"
nvm_channel_parse_args "$@"
for arg in "${NVM_CHANNEL_REMAINING_ARGS[@]}"; do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
        *) fail "Unknown option: $arg. See install.sh --help." ;;
    esac
done
nvm_channel_normalize

nvm_installer_require_linux_root "system-wide installer" "install.sh" "$INSTALL_DIR" "$BIN_DIR" "$CONFIG_DIR"
nvm_installer_require_commands
nvm_installer_validate_paths "$INSTALL_DIR" "$BIN_DIR" "$CONFIG_DIR" "$TEST_INSTALL"

marker="$INSTALL_DIR/.nvm-install"
if [[ -e "$marker" || -L "$marker" ]]; then
    [[ -f "$marker" && ! -L "$marker" && "$(head -n 1 "$marker")" == "nginx-vhost-generator:system:v1" ]] \
        || fail "Installation ownership marker is invalid: $marker"
    if [[ "$ALLOW_REINSTALL" != "true" ]]; then
        fail "Nginx VHost Manager is already installed at $INSTALL_DIR. Use update.sh to update it (curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/update.sh | sudo bash) instead of re-running install.sh. Set NVM_ALLOW_REINSTALL=true only if you really mean a full reinstall."
    fi
fi
[[ "$INSTALL_SOURCE" == "system" ]] || fail "Invalid installation source."

nvm_installer_resolve_source "${BASH_SOURCE[0]:-}" "$INSTALL_DIR" "Installing"
nvm_installer_load_validated_source "$SOURCE_ROOT" "$SOURCE_CHANNEL"
SOURCE_VERSION="$NVM_INSTALLER_SOURCE_VERSION"

# nginx is a hard requirement: without it this tool cannot do
# anything, so the gate runs here — after source validation, before
# the first installation write. A failed gate leaves nothing behind,
# so install.sh can simply be re-run after nginx is installed
# manually. The modules are sourced exactly once.
nvm_installer_source_modules "$SOURCE_ROOT"
# The gate prints the abort reason itself; nothing is written yet.
dependencies_require_nginx || exit 1

info "Preparing installation directory: $INSTALL_DIR"
install -d -m 0755 "$INSTALL_DIR"
INSTALL_REAL="$(cd -- "$INSTALL_DIR" && pwd -P)"
[[ "$INSTALL_REAL" == "$INSTALL_DIR" ]] || fail "Installation directory resolves through a symlink: $INSTALL_DIR"
nvm_installer_copy_source "$SOURCE_ROOT" "$INSTALL_DIR"
nvm_installer_chmod_entrypoints "$INSTALL_DIR"
nvm_installer_write_marker "$INSTALL_DIR" "$INSTALL_SOURCE" "$SOURCE_CHANNEL" "$SOURCE_VERSION" "$SOURCE_TAG" "$SOURCE_REF"
nvm_installer_write_stub_manifest "$INSTALL_DIR"
nvm_installer_install_links "$INSTALL_DIR" "$BIN_DIR"

install -d -o root -g root -m 0700 "$CONFIG_DIR"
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
    SOURCE_DESCRIPTION="$(nvm_channel_describe)"
fi
success "Nginx VHost Manager $SOURCE_VERSION installed at $INSTALL_DIR ($SOURCE_DESCRIPTION)."
info "Next steps: edit the stubs under $INSTALL_DIR/src/templates/ to match your VHost standard, then run '$TARGET --help'."
