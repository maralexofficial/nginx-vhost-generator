#!/usr/bin/env bash
set -Eeuo pipefail

# Nginx VHost Manager migration script.
#
# Moves a clone-based installation (a checked-out repository, run with
# `sudo bash bin/nginx-vhost-generator`) into the canonical layout:
# program files under /opt/nginx-vhost-generator, CLI symlink
# /usr/local/bin/nginx-vhost-generator, configuration in
# /etc/nginx-vhost-generator.
#
# What migrate.sh does, in order:
#   1. Refuses when the tool is already installed (ownership marker);
#      use update.sh for updates.
#   2. Validates the source checkout (CLI, VERSION, .env.example and
#      the installer scripts must be present).
#   3. Checks that nginx is installed (hard requirement) — before
#      any move or copy: if nginx is missing, the migrator asks once
#      whether to install it from APT (explicit yes only, default
#      No; the prompt reads from /dev/tty). Declining, or no
#      terminal, aborts the migration with a clear error and
#      nothing is moved or copied, so migrate.sh can simply be
#      re-run after nginx is installed manually.
#      NVM_AUTO_INSTALL_DEPS=true installs nginx without asking.
#      Without nginx the tool cannot do anything, so migrating it
#      would only hide the real error.
#   4. Copies the program files (excluding .git, .env, REPORT.md and
#      tests/), writes the ownership marker and the stub manifest.
#      User-edited stubs in the checkout are copied as-is.
#   5. Creates the CLI symlink and the configuration directory.
#      An existing /etc/nginx-vhost-generator/.env is left untouched.
#   6. Asks about the remaining (optional) missing dependencies
#      (certbot, logrotate) and installs the chosen ones from APT —
#      only after an explicit yes from the user (or
#      NVM_AUTO_INSTALL_DEPS=true). Declining only warns. Then
#      ensures the managed logrotate rule.
#   7. Verifies the migration with `--version` and a `--list` smoke
#      check.
# VHost configurations, site directories and certificates are never
# touched — existing VHosts are taken over later with --adopt, one at
# a time, with backup and diff. No secret is written to any log.
#
# Usage: migrate.sh [SOURCE_DIR]  (default: the current directory)

INSTALL_DIR="${NVM_INSTALL_DIR:-/opt/nginx-vhost-generator}"
BIN_DIR="${NVM_BIN_DIR:-/usr/local/bin}"
CONFIG_DIR="${NVM_CONFIG_DIR:-/etc/nginx-vhost-generator}"
TARGET="$BIN_DIR/nginx-vhost-generator"
UNINSTALL_TARGET="$BIN_DIR/nginx-vhost-generator-uninstall"
TEST_INSTALL="${NVM_TEST_INSTALL:-false}"

info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

migrate_error_trap() {
    local exit_code=$?
    trap - ERR
    fail "Migration stopped after an unexpected command failure (exit code $exit_code). Review the preceding output."
}
migrate_signal_trap() {
    local signal="$1" exit_code="$2"
    trap - "$signal"
    warn "Migration aborted by $signal."
    exit "$exit_code"
}
trap migrate_error_trap ERR
trap 'migrate_signal_trap INT 130' INT
trap 'migrate_signal_trap TERM 143' TERM

usage() {
    printf 'Usage: migrate.sh [SOURCE_DIR]\n'
    printf '  SOURCE_DIR        Checked-out repository to migrate (default: the current directory).\n'
}

[[ $# -le 1 ]] || { usage >&2; fail "Only one source directory may be given."; }
SOURCE_ARG="${1:-.}"
case "$SOURCE_ARG" in
    -h|--help) usage; exit 0 ;;
esac

if [[ "$(uname -s)" != "Linux" ]]; then fail "Nginx VHost Manager currently supports Linux only."; fi
if [[ "$(id -u)" -ne 0 && ( "$INSTALL_DIR" == "/opt/nginx-vhost-generator" || "$BIN_DIR" == "/usr/local/bin" || "$CONFIG_DIR" == "/etc/nginx-vhost-generator" ) ]]; then
    fail "Run the migration as root."
fi
for command_name in bash tar install ln readlink; do
    command -v "$command_name" >/dev/null 2>&1 || fail "Required command not found: $command_name"
done
if [[ "$TEST_INSTALL" != "true" ]]; then
    [[ "$INSTALL_DIR" == "/opt/nginx-vhost-generator" ]] || fail "Refusing a non-standard installation directory outside test mode: $INSTALL_DIR"
    [[ "$BIN_DIR" == "/usr/local/bin" && "$CONFIG_DIR" == "/etc/nginx-vhost-generator" ]] || fail "Refusing overridden system paths outside test mode."
fi
[[ "$INSTALL_DIR" == /* && "$INSTALL_DIR" != "/" && "$INSTALL_DIR" != "/opt" && "$INSTALL_DIR" != "/usr" && "$INSTALL_DIR" != "/usr/local" && "$INSTALL_DIR" != "/var" && "$INSTALL_DIR" != "/etc" ]] || fail "Unsafe installation directory path: $INSTALL_DIR"
[[ "${INSTALL_DIR##*/}" == "nginx-vhost-generator" ]] || fail "Installation directory must be named nginx-vhost-generator."
[[ ! -L "$INSTALL_DIR" ]] || fail "Refusing a symlinked installation directory: $INSTALL_DIR"

SOURCE_ROOT="$(cd -- "$SOURCE_ARG" && pwd -P)" || fail "Source directory does not exist: $SOURCE_ARG"
[[ -x "$SOURCE_ROOT/bin/nginx-vhost-generator" ]] || fail "Source does not look like a tool checkout (missing bin/nginx-vhost-generator): $SOURCE_ROOT"
[[ -f "$SOURCE_ROOT/.env.example" ]] || fail "Source does not look like a tool checkout (missing .env.example): $SOURCE_ROOT"
[[ -f "$SOURCE_ROOT/VERSION" ]] || fail "Source does not look like a tool checkout (missing VERSION): $SOURCE_ROOT"
[[ -f "$SOURCE_ROOT/uninstall.sh" ]] || fail "The uninstaller is missing in the source checkout."
[[ -f "$SOURCE_ROOT/update.sh" ]] || fail "The updater is missing in the source checkout."
[[ -f "$SOURCE_ROOT/migrate.sh" ]] || fail "The migration script is missing in the source checkout."
[[ "$SOURCE_ROOT" != "$INSTALL_DIR" ]] || fail "Source and installation directory are the same; nothing to migrate."

if [[ -f "$INSTALL_DIR/.nvm-install" && ! -L "$INSTALL_DIR/.nvm-install" && "$(head -n 1 "$INSTALL_DIR/.nvm-install")" == "nginx-vhost-generator:system:v1" ]]; then
    fail "Nginx VHost Manager is already installed at $INSTALL_DIR. Use update.sh to update it instead of migrating."
fi
if [[ -e "$INSTALL_DIR" && ! -d "$INSTALL_DIR" ]]; then fail "Installation path exists but is not a directory: $INSTALL_DIR"; fi

# nginx is a hard requirement: without it this tool cannot do
# anything, so the gate runs here — after source validation and the
# already-installed refusal, before the first move or copy. A
# failed gate leaves nothing behind, so migrate.sh can simply be
# re-run after nginx is installed manually. The modules are sourced
# from the source checkout; they are sourced exactly once —
# config.sh declares readonly variables, so sourcing it a second
# time below would fail.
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
# The gate prints the abort reason itself; nothing is moved yet.
dependencies_require_nginx || exit 1

info "Migrating $SOURCE_ROOT to $INSTALL_DIR..."
install -d -m 0755 "$INSTALL_DIR"
INSTALL_REAL="$(cd -- "$INSTALL_DIR" && pwd -P)"
[[ "$INSTALL_REAL" == "$INSTALL_DIR" ]] || fail "Installation directory resolves through a symlink: $INSTALL_DIR"
tar -C "$SOURCE_ROOT" --exclude=.git --exclude=.env --exclude=REPORT.md --exclude=tests -cf - . | tar -C "$INSTALL_DIR" -xf -

chmod 0755 "$INSTALL_DIR/bin/nginx-vhost-generator" "$INSTALL_DIR/install.sh" "$INSTALL_DIR/update.sh" "$INSTALL_DIR/migrate.sh" "$INSTALL_DIR/uninstall.sh"
marker="$INSTALL_DIR/.nvm-install"
printf 'nginx-vhost-generator:system:v1\nsource=%s\n' "migrate" > "$marker"
chmod 0600 "$marker"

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
else
    info "Existing $CONFIG_DIR/.env left untouched."
fi

# Optional dependencies (certbot, logrotate) are never installed
# silently: for each missing one the migrator asks first and
# installs from APT only on an explicit yes (default: No; the
# prompt reads from /dev/tty, and NVM_AUTO_INSTALL_DEPS=true
# installs without asking). Declining only warns — the migration
# continues either way. nginx was already settled by the gate
# above and is not asked about again. The logrotate rule is still
# ensured below, even when the binary was declined or is
# unavailable. (The modules were sourced once from the source
# checkout at the gate; APP_ROOT now points at the installation.)
APP_ROOT="$INSTALL_DIR"
export APP_ROOT
dependencies_ensure_optional
logrotate_ensure_rule >/dev/null 2>&1 || warn "Continuing without a logrotate rule: run '$TARGET --ensure-logrotate' later."

info "Verifying the migration..."
"$TARGET" --version || fail "Migrated CLI does not respond to --version."
"$TARGET" --list >/dev/null || fail "Migrated CLI does not respond to --list."
success "Nginx VHost Manager $(<"$INSTALL_DIR/VERSION") migrated to $INSTALL_DIR."
info "Existing VHosts are untouched. Take them over one at a time with '$TARGET --adopt DOMAIN' (backup + diff + confirmation)."
