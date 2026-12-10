#!/usr/bin/env bash
set -Eeuo pipefail

# Nginx VHost Manager installer.
#
# Installs the tool from a local checkout (when run from the repository)
# or from GitHub (when run via curl|bash) into the canonical layout:
# program files under /opt/nginx-vhost-generator, CLI symlink
# /usr/local/bin/nginx-vhost-generator, configuration in
# /etc/nginx-vhost-generator.
#
# What install.sh does, in order:
#   1. Checks that nginx is installed (hard requirement) — before
#      any write: if nginx is missing, the installer asks once
#      whether to install it from APT (explicit yes only, default
#      No; the prompt reads from /dev/tty). Declining, or no
#      terminal, aborts the installation with a clear error and
#      nothing is written, so install.sh can simply be re-run after
#      nginx is installed manually. NVM_AUTO_INSTALL_DEPS=true
#      installs nginx without asking.
#   2. Refuses when the tool is already installed (ownership marker);
#      use update.sh for updates.
#   3. Copies the program files (excluding .git, .env, REPORT.md and
#      tests/), writes the ownership marker and the stub manifest.
#   4. Creates the CLI symlink and the configuration directory;
#      copies .env.example to /etc/nginx-vhost-generator/.env when
#      no .env exists yet (0600, root-owned).
#   5. Asks about the remaining (optional) missing dependencies
#      (certbot, logrotate) and installs the chosen ones from APT —
#      only after an explicit yes from the user (or
#      NVM_AUTO_INSTALL_DEPS=true). Declining only warns; the tool
#      is installed either way. Then ensures the managed logrotate
#      rule via the installed CLI.
#   6. Verifies the installation with `--version` and a `--list`
#      smoke check.
# No VHost configuration is created, changed or deleted. No package
# is installed without the user explicitly confirming it. No secret
# is written to any log.

REPOSITORY="https://github.com/maralexofficial/nginx-vhost-generator"
INSTALL_DIR="${NVM_INSTALL_DIR:-/opt/nginx-vhost-generator}"
BIN_DIR="${NVM_BIN_DIR:-/usr/local/bin}"
CONFIG_DIR="${NVM_CONFIG_DIR:-/etc/nginx-vhost-generator}"
REF="${NVM_REF:-main}"
TARGET="$BIN_DIR/nginx-vhost-generator"
UNINSTALL_TARGET="$BIN_DIR/nginx-vhost-generator-uninstall"
INSTALL_SOURCE="${NVM_INSTALL_SOURCE:-system}"
ALLOW_REINSTALL="${NVM_ALLOW_REINSTALL:-false}"
TEST_INSTALL="${NVM_TEST_INSTALL:-false}"
TEMP_DIR=""

info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

installer_error_trap() {
    local exit_code=$?
    trap - ERR
    fail "Installation stopped after an unexpected command failure (exit code $exit_code). Review the preceding output."
}
installer_signal_trap() {
    local signal="$1" exit_code="$2"
    trap - "$signal"
    warn "Installation aborted by $signal."
    exit "$exit_code"
}
trap installer_error_trap ERR
trap 'installer_signal_trap INT 130' INT
trap 'installer_signal_trap TERM 143' TERM

cleanup() {
    if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then rm -rf -- "$TEMP_DIR"; fi
}
trap cleanup EXIT

if [[ "$(uname -s)" != "Linux" ]]; then fail "Nginx VHost Manager currently supports Linux only."; fi
if [[ "$(id -u)" -ne 0 && ( "$INSTALL_DIR" == "/opt/nginx-vhost-generator" || "$BIN_DIR" == "/usr/local/bin" || "$CONFIG_DIR" == "/etc/nginx-vhost-generator" ) ]]; then
    fail "Run the system-wide installer as root: curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/install.sh | sudo bash"
fi

for command_name in bash tar install ln readlink; do
    command -v "$command_name" >/dev/null 2>&1 || fail "Required command not found: $command_name"
done

SOURCE_ROOT=""
SCRIPT_PATH="${BASH_SOURCE[0]:-}"
if [[ -n "$SCRIPT_PATH" && -f "$SCRIPT_PATH" ]]; then
    SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)"
    if [[ -x "$SCRIPT_DIR/bin/nginx-vhost-generator" && -f "$SCRIPT_DIR/.env.example" && -f "$SCRIPT_DIR/VERSION" ]]; then
        SOURCE_ROOT="$SCRIPT_DIR"
    fi
fi

if [[ -z "$SOURCE_ROOT" ]]; then
    command -v curl >/dev/null 2>&1 || fail "curl is required for online installation."
    info "Downloading Nginx VHost Manager from GitHub ($REF)..."
    TEMP_DIR="$(mktemp -d)"
    mkdir -p "$TEMP_DIR/source"
    ARCHIVE="$TEMP_DIR/nginx-vhost-generator.tar.gz"
    [[ "$REF" =~ ^[A-Za-z0-9._/-]+$ && "$REF" != *".."* ]] || fail "Invalid source ref: $REF"
    curl --fail --silent --show-error --location "$REPOSITORY/archive/$REF.tar.gz" -o "$ARCHIVE" || fail "Could not download the repository archive from GitHub."
    tar -xzf "$ARCHIVE" --strip-components=1 -C "$TEMP_DIR/source" || fail "Could not extract the downloaded repository archive."
    SOURCE_ROOT="$TEMP_DIR/source"
fi

[[ -x "$SOURCE_ROOT/bin/nginx-vhost-generator" ]] || fail "The CLI is missing or not executable."
[[ -f "$SOURCE_ROOT/.env.example" ]] || fail "The configuration template .env.example is missing."
[[ -f "$SOURCE_ROOT/VERSION" ]] || fail "The VERSION file is missing."
[[ -f "$SOURCE_ROOT/uninstall.sh" ]] || fail "The uninstaller is missing."
[[ -f "$SOURCE_ROOT/update.sh" ]] || fail "The updater is missing."
[[ -f "$SOURCE_ROOT/migrate.sh" ]] || fail "The migration script is missing."

if [[ "$TEST_INSTALL" != "true" ]]; then
    [[ "$INSTALL_DIR" == "/opt/nginx-vhost-generator" ]] || fail "Refusing a non-standard installation directory outside test mode: $INSTALL_DIR"
    [[ "$BIN_DIR" == "/usr/local/bin" && "$CONFIG_DIR" == "/etc/nginx-vhost-generator" ]] || fail "Refusing overridden system paths outside test mode."
fi
[[ "$INSTALL_DIR" == /* && "$INSTALL_DIR" != "/" && "$INSTALL_DIR" != "/opt" && "$INSTALL_DIR" != "/usr" && "$INSTALL_DIR" != "/usr/local" && "$INSTALL_DIR" != "/var" && "$INSTALL_DIR" != "/etc" ]] || fail "Unsafe installation directory path: $INSTALL_DIR"
[[ "${INSTALL_DIR##*/}" == "nginx-vhost-generator" ]] || fail "Installation directory must be named nginx-vhost-generator."
[[ ! -L "$INSTALL_DIR" ]] || fail "Refusing a symlinked installation directory: $INSTALL_DIR"
if [[ -e "$INSTALL_DIR" && ! -d "$INSTALL_DIR" ]]; then fail "Installation path exists but is not a directory: $INSTALL_DIR"; fi
if [[ -d "$INSTALL_DIR" ]]; then
    existing_real="$(cd -- "$INSTALL_DIR" && pwd -P)"
    [[ "$existing_real" == "$INSTALL_DIR" ]] || fail "Installation path contains a symlink or non-canonical component: $INSTALL_DIR"
fi

info "Preparing installation directory: $INSTALL_DIR"
if [[ -f "$INSTALL_DIR/.nvm-install" && ! -L "$INSTALL_DIR/.nvm-install" && "$(head -n 1 "$INSTALL_DIR/.nvm-install")" == "nginx-vhost-generator:system:v1" && "$ALLOW_REINSTALL" != "true" ]]; then
    fail "Nginx VHost Manager is already installed at $INSTALL_DIR. Use update.sh to update it (curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/update.sh | sudo bash) instead of re-running install.sh. Set NVM_ALLOW_REINSTALL=true only if you really mean a full reinstall."
fi

# nginx is a hard requirement: without it this tool cannot do
# anything (--create, --adopt, --enable-ssl and --list all need
# nginx), so the gate runs here — after source validation, before
# the first write. A failed gate leaves nothing behind, so
# install.sh can simply be re-run after nginx is installed
# manually. The modules are sourced from the validated source tree
# (the installation directory does not exist yet); they are sourced
# exactly once — config.sh declares readonly variables, so sourcing
# it a second time below would fail.
# shellcheck disable=SC1091
APP_ROOT="$SOURCE_ROOT"
export APP_ROOT
source "$SOURCE_ROOT/src/core/config.sh"
# shellcheck disable=SC1091
source "$SOURCE_ROOT/src/core/helpers.sh"
# shellcheck disable=SC1091
source "$SOURCE_ROOT/src/core/ui.sh"
# shellcheck disable=SC1091
source "$SOURCE_ROOT/src/modules/dependencies.sh"
# shellcheck disable=SC1091
source "$SOURCE_ROOT/src/modules/logrotate.sh"
# The gate prints the abort reason itself; nothing is written yet.
dependencies_require_nginx || exit 1

install -d -m 0755 "$INSTALL_DIR"
INSTALL_REAL="$(cd -- "$INSTALL_DIR" && pwd -P)"
[[ "$INSTALL_REAL" == "$INSTALL_DIR" ]] || fail "Installation directory resolves through a symlink: $INSTALL_DIR"
SOURCE_REAL="$(cd -- "$SOURCE_ROOT" && pwd -P)"
if [[ "$SOURCE_REAL" != "$INSTALL_REAL" ]]; then
    tar -C "$SOURCE_ROOT" --exclude=.git --exclude=.env --exclude=REPORT.md --exclude=tests -cf - . | tar -C "$INSTALL_DIR" -xf -
fi

chmod 0755 "$INSTALL_DIR/bin/nginx-vhost-generator" "$INSTALL_DIR/install.sh" "$INSTALL_DIR/update.sh" "$INSTALL_DIR/migrate.sh" "$INSTALL_DIR/uninstall.sh"
marker="$INSTALL_DIR/.nvm-install"
if [[ -e "$marker" || -L "$marker" ]]; then
    [[ -f "$marker" && ! -L "$marker" && "$(head -n 1 "$marker")" == "nginx-vhost-generator:system:v1" ]] || fail "Installation ownership marker is invalid: $marker"
else
    [[ "$INSTALL_SOURCE" == "system" ]] || fail "Invalid installation source."
    printf 'nginx-vhost-generator:system:v1\nsource=%s\n' "$INSTALL_SOURCE" > "$marker"
    chmod 0600 "$marker"
fi

# Stub manifest: checksums of the installed stubs. update.sh uses it
# to tell user-edited stubs (kept, new version installed as .stub.new)
# from untouched stubs (replaced).
(
    cd -- "$INSTALL_DIR/src/templates" || fail "Installed templates directory is missing."
    find . -name '*.stub' -type f | sort | xargs sha256sum > "$INSTALL_DIR/.stub-manifest"
)

install -d -m 0755 "$BIN_DIR"
ln -sf -- "$INSTALL_DIR/bin/nginx-vhost-generator" "$TARGET"
ln -sf -- "$INSTALL_DIR/uninstall.sh" "$UNINSTALL_TARGET"
install -d -o root -g root -m 0700 "$CONFIG_DIR"
if [[ ! -e "$CONFIG_DIR/.env" ]]; then
    install -o root -g root -m 0600 "$INSTALL_DIR/.env.example" "$CONFIG_DIR/.env"
    info "Created $CONFIG_DIR/.env from the template — edit it to set CLOUDFLARE_API_TOKEN for DNS-01 certificates."
fi

# Optional dependencies (certbot, logrotate) are never installed
# silently: for each missing one the installer asks first and
# installs from APT only on an explicit yes (default: No; the
# prompt reads from /dev/tty, and NVM_AUTO_INSTALL_DEPS=true
# installs without asking). Declining only warns — the tool itself
# is installed either way. nginx was already settled by the gate
# above and is not asked about again. The logrotate rule is still
# ensured below, even when the binary was declined or is
# unavailable. (The modules were sourced once from the source tree
# at the gate; APP_ROOT now points at the installation.)
APP_ROOT="$INSTALL_DIR"
export APP_ROOT
dependencies_ensure_optional
logrotate_ensure_rule >/dev/null 2>&1 || warn "Continuing without a logrotate rule: run '$TARGET --ensure-logrotate' later."

info "Verifying the installation..."
"$TARGET" --version || fail "Installed CLI does not respond to --version."
"$TARGET" --list >/dev/null || fail "Installed CLI does not respond to --list."
success "Nginx VHost Manager $(<"$INSTALL_DIR/VERSION") installed at $INSTALL_DIR."
info "Next steps: edit the stubs under $INSTALL_DIR/src/templates/ to match your VHost standard, then run '$TARGET --help'."
