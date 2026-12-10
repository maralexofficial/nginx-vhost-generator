#!/usr/bin/env bash
set -Eeuo pipefail

# Nginx VHost Manager updater.
#
# Updates an existing system installation in place. This is the only
# supported way to move an installed host from one version to another:
# re-running install.sh on an existing installation is refused, because
# an installer cannot tell a fresh install from an update and would
# silently re-ask configuration questions.
#
# What update.sh does, in order:
#   1. Refuses when no installation (ownership marker) exists.
#   2. Shows installed version -> new version; already up to date exits 0.
#   3. Refuses a downgrade unless --allow-downgrade is given explicitly.
#   4. Checks that nginx is installed (hard requirement) — before
#      the backup and before any write: if nginx is missing, the
#      updater asks once whether to install it from APT (explicit
#      yes only, default No; the prompt reads from /dev/tty).
#      Declining, or no terminal, aborts the update with a clear
#      error and nothing is changed, so update.sh can simply be
#      re-run after nginx is installed manually.
#      NVM_AUTO_INSTALL_DEPS=true installs nginx without asking.
#      Without nginx the tool cannot do anything, so updating it
#      would only hide the real error.
#   5. Backs up the previous program files (tarball), .env, VERSION and
#      the ownership marker under backup/<timestamp>/.
#   6. Replaces the program files, preserving .env and user-edited
#      stubs (a modified stub is kept and the new version is installed
#      as <name>.stub.new, with a warning).
#   7. Asks about the remaining (optional) missing dependencies
#      (certbot, logrotate) and installs the chosen ones from APT —
#      only after an explicit yes from the user (or
#      NVM_AUTO_INSTALL_DEPS=true). Declining only warns. Then
#      ensures the managed logrotate rule.
#   8. Verifies the update with a real `nginx -t` and a `--list`
#      smoke check; on failure the previous installation is restored.
# No VHost configuration is created, changed or deleted. No user data
# is deleted and no secret is written to any log.

REPOSITORY="https://github.com/maralexofficial/nginx-vhost-generator"
INSTALL_DIR="${NVM_INSTALL_DIR:-/opt/nginx-vhost-generator}"
BIN_DIR="${NVM_BIN_DIR:-/usr/local/bin}"
CONFIG_DIR="${NVM_CONFIG_DIR:-/etc/nginx-vhost-generator}"
REF="${NVM_REF:-main}"
TARGET="$BIN_DIR/nginx-vhost-generator"
UNINSTALL_TARGET="$BIN_DIR/nginx-vhost-generator-uninstall"
ALLOW_DOWNGRADE="${NVM_ALLOW_DOWNGRADE:-false}"
TEST_UPDATE="${NVM_TEST_UPDATE:-false}"
UPDATE_SOURCE_DIR="${NVM_UPDATE_SOURCE_DIR:-}"
TEMP_DIR=""
BACKUP_DIR=""

info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

updater_error_trap() {
    local exit_code=$?
    trap - ERR
    fail "Update stopped after an unexpected command failure (exit code $exit_code). Review the preceding output."
}
updater_signal_trap() {
    local signal="$1" exit_code="$2"
    trap - "$signal"
    warn "Update aborted by $signal."
    exit "$exit_code"
}
trap updater_error_trap ERR
trap 'updater_signal_trap INT 130' INT
trap 'updater_signal_trap TERM 143' TERM

cleanup() {
    if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then rm -rf -- "$TEMP_DIR"; fi
}
trap cleanup EXIT

usage() {
    printf 'Usage: update.sh [ref] [--allow-downgrade]\n'
    printf '  ref               Git ref to update from (default: main, or $NVM_REF).\n'
    printf '  --allow-downgrade Allow updating to an older version than the installed one.\n'
}

# Parse a small, fixed argument list. Anything else is rejected so a
# typo cannot silently change what is updated.
REF_FROM_ARG=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --allow-downgrade) ALLOW_DOWNGRADE=true; shift ;;
        --*) fail "Unknown option: $1. See update.sh --help." ;;
        *) [[ -z "$REF_FROM_ARG" ]] || fail "Only one ref may be given: $1"; REF_FROM_ARG="$1"; shift ;;
    esac
done
[[ -n "$REF_FROM_ARG" ]] && REF="$REF_FROM_ARG"

# compare_versions A B: prints -1 if A < B, 0 if equal, 1 if A > B.
# Only plain MAJOR.MINOR.PATCH is accepted; anything else fails.
compare_versions() {
    local a="$1" b="$2" i a_part b_part
    local -a a_parts b_parts
    IFS='.' read -r -a a_parts <<< "$a"
    IFS='.' read -r -a b_parts <<< "$b"
    for i in 0 1 2; do
        a_part="${a_parts[$i]:-0}"
        b_part="${b_parts[$i]:-0}"
        [[ "$a_part" =~ ^[0-9]+$ && "$b_part" =~ ^[0-9]+$ ]] || fail "Invalid version component in '$a' or '$b'."
        if [[ "$a_part" -lt "$b_part" ]]; then printf '%s' '-1'; return 0; fi
        if [[ "$a_part" -gt "$b_part" ]]; then printf '%s' '1'; return 0; fi
    done
    printf '%s' '0'
}

if [[ "$(uname -s)" != "Linux" ]]; then fail "Nginx VHost Manager currently supports Linux only."; fi
if [[ "$(id -u)" -ne 0 && ( "$INSTALL_DIR" == "/opt/nginx-vhost-generator" || "$BIN_DIR" == "/usr/local/bin" || "$CONFIG_DIR" == "/etc/nginx-vhost-generator" ) ]]; then
    fail "Run the updater as root: curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/update.sh | sudo bash"
fi
for command_name in bash tar install ln readlink; do
    command -v "$command_name" >/dev/null 2>&1 || fail "Required command not found: $command_name"
done
if [[ "$TEST_UPDATE" != "true" ]]; then
    [[ "$INSTALL_DIR" == "/opt/nginx-vhost-generator" ]] || fail "Refusing a non-standard installation directory outside test mode: $INSTALL_DIR"
    [[ "$BIN_DIR" == "/usr/local/bin" && "$CONFIG_DIR" == "/etc/nginx-vhost-generator" ]] || fail "Refusing overridden system paths outside test mode."
fi

marker="$INSTALL_DIR/.nvm-install"
if [[ ! -f "$marker" || -L "$marker" || "$(head -n 1 "$marker")" != "nginx-vhost-generator:system:v1" ]]; then
    fail "Nginx VHost Manager is not installed at $INSTALL_DIR (no ownership marker). Run install.sh first."
fi
[[ -f "$INSTALL_DIR/VERSION" ]] || fail "Installed VERSION file is missing: $INSTALL_DIR/VERSION"
INSTALLED_VERSION="$(<"$INSTALL_DIR/VERSION")"
[[ "$INSTALLED_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Installed version is not a plain MAJOR.MINOR.PATCH version: $INSTALLED_VERSION"
MARKER_SOURCE="$(sed -n 's/^source=//p' "$marker")"
[[ -n "$MARKER_SOURCE" ]] || MARKER_SOURCE="system"

SOURCE_ROOT=""
if [[ -n "$UPDATE_SOURCE_DIR" ]]; then
    [[ -d "$UPDATE_SOURCE_DIR" ]] || fail "Update source directory does not exist: $UPDATE_SOURCE_DIR"
    SOURCE_ROOT="$(cd -- "$UPDATE_SOURCE_DIR" && pwd -P)"
else
    command -v curl >/dev/null 2>&1 || fail "curl is required for online updates."
    info "Downloading Nginx VHost Manager from GitHub ($REF)..."
    TEMP_DIR="$(mktemp -d)"
    mkdir -p "$TEMP_DIR/source"
    ARCHIVE="$TEMP_DIR/nginx-vhost-generator.tar.gz"
    [[ "$REF" =~ ^[A-Za-z0-9._/-]+$ && "$REF" != *".."* ]] || fail "Invalid source ref: $REF"
    curl --fail --silent --show-error --location "$REPOSITORY/archive/$REF.tar.gz" -o "$ARCHIVE" || fail "Could not download the repository archive from GitHub."
    tar -xzf "$ARCHIVE" --strip-components=1 -C "$TEMP_DIR/source" || fail "Could not extract the downloaded repository archive."
    SOURCE_ROOT="$TEMP_DIR/source"
fi
[[ -x "$SOURCE_ROOT/bin/nginx-vhost-generator" ]] || fail "The CLI is missing or not executable in the update source."
[[ -f "$SOURCE_ROOT/VERSION" ]] || fail "The VERSION file is missing in the update source."
[[ -f "$SOURCE_ROOT/uninstall.sh" ]] || fail "The uninstaller is missing in the update source."
NEW_VERSION="$(<"$SOURCE_ROOT/VERSION")"
[[ "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "New version is not a plain MAJOR.MINOR.PATCH version: $NEW_VERSION"

comparison="$(compare_versions "$INSTALLED_VERSION" "$NEW_VERSION")"
if [[ "$comparison" == "0" ]]; then
    info "Nginx VHost Manager is already up to date (${INSTALLED_VERSION})."
    exit 0
fi
if [[ "$comparison" == "1" && "$ALLOW_DOWNGRADE" != "true" ]]; then
    fail "Refusing to downgrade from ${INSTALLED_VERSION} to ${NEW_VERSION}. Pass --allow-downgrade (or set NVM_ALLOW_DOWNGRADE=true) only if you really mean it."
fi
info "Updating Nginx VHost Manager: ${INSTALLED_VERSION} -> ${NEW_VERSION}"

# nginx is a hard requirement: without it this tool cannot do
# anything, so the gate runs here — after the version checks,
# before the backup and before any write. A failed gate leaves the
# installed version untouched, so update.sh can simply be re-run
# after nginx is installed manually. The modules are sourced from
# the update source tree (the new version, which always carries
# the gate); they are sourced exactly once — config.sh declares
# readonly variables, so sourcing it a second time below would
# fail.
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
# The gate prints the abort reason itself; nothing is changed yet.
dependencies_require_nginx || exit 1

# Back up the previous installation first (tarball without backup/
# itself, plus the small files for quick reference).
BACKUP_DIR="$INSTALL_DIR/backup/$(date +%Y%m%d-%H%M%S)"
mkdir -p -- "$BACKUP_DIR" || fail "Unable to create backup directory: $BACKUP_DIR"
tar -C "$INSTALL_DIR" --exclude=backup -cf - . | gzip > "$BACKUP_DIR/install.tar.gz" || fail "Unable to back up the previous installation."
cp -p -- "$INSTALL_DIR/VERSION" "$BACKUP_DIR/VERSION" 2>/dev/null || true
cp -p -- "$marker" "$BACKUP_DIR/.nvm-install" 2>/dev/null || true
if [[ -f "$CONFIG_DIR/.env" ]]; then
    cp -p -- "$CONFIG_DIR/.env" "$BACKUP_DIR/.env" 2>/dev/null || true
fi
info "Backup: $BACKUP_DIR"

# Save the old stubs and the old stub manifest before wiping, so
# user-edited stubs can be preserved below.
if [[ -z "$TEMP_DIR" ]]; then
    TEMP_DIR="$(mktemp -d)"
fi
OLD_TEMPLATES="$TEMP_DIR/old-templates"
mkdir -p -- "$OLD_TEMPLATES"
if [[ -d "$INSTALL_DIR/src/templates" ]]; then
    cp -a -- "$INSTALL_DIR/src/templates/." "$OLD_TEMPLATES/" || fail "Unable to save the previous stubs."
fi
OLD_MANIFEST="$TEMP_DIR/old-manifest"
if [[ -f "$INSTALL_DIR/.stub-manifest" ]]; then
    cp -p -- "$INSTALL_DIR/.stub-manifest" "$OLD_MANIFEST"
else
    OLD_MANIFEST=""
    warn "No stub manifest in the previous installation: custom stub edits cannot be told apart from shipped stubs. The previous stubs are in the backup (${BACKUP_DIR}); review them after the update."
fi

# Replace the program files, keeping backup/ in place.
find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 ! -name backup -exec rm -rf -- {} +
tar -C "$SOURCE_ROOT" --exclude=.git --exclude=.env --exclude=REPORT.md --exclude=tests -cf - . | tar -C "$INSTALL_DIR" -xf -

# Preserve user-edited stubs: a stub whose installed content differs
# from the old manifest entry was edited by the user — keep it and
# install the new version as <name>.stub.new. Untouched stubs were
# already replaced by the copy above.
if [[ -n "$OLD_MANIFEST" ]]; then
    (
        cd -- "$INSTALL_DIR/src/templates" || fail "Installed templates directory is missing."
        while IFS= read -r -d '' new_stub; do
            rel="$new_stub"
            old_stub="$OLD_TEMPLATES/${rel}"
            [[ -f "$old_stub" ]] || continue
            old_sum="$(awk -v path="$rel" '$2 == path {print $1}' "$OLD_MANIFEST")"
            [[ -n "$old_sum" ]] || continue
            installed_sum="$(sha256sum -- "$old_stub" | awk '{print $1}')"
            new_sum="$(sha256sum -- "$new_stub" | awk '{print $1}')"
            if [[ "$installed_sum" != "$old_sum" && "$installed_sum" != "$new_sum" ]]; then
                cp -p -- "$old_stub" "$new_stub"
                cp -p -- "$SOURCE_ROOT/src/templates/${rel}" "${new_stub}.new"
                warn "Stub ${rel} was edited locally and was kept; the new version is installed as ${rel}.new — review and merge it."
            fi
        done < <(find . -name '*.stub' -type f -print0)
    )
fi

chmod 0755 "$INSTALL_DIR/bin/nginx-vhost-generator" "$INSTALL_DIR/install.sh" "$INSTALL_DIR/update.sh" "$INSTALL_DIR/migrate.sh" "$INSTALL_DIR/uninstall.sh"
printf 'nginx-vhost-generator:system:v1\nsource=%s\n' "$MARKER_SOURCE" > "$marker"
chmod 0600 "$marker"
# Regenerate the stub manifest from the installed stubs.
(
    cd -- "$INSTALL_DIR/src/templates" || fail "Installed templates directory is missing."
    find . -name '*.stub' -type f | sort | xargs sha256sum > "$INSTALL_DIR/.stub-manifest"
)
install -d -m 0755 "$BIN_DIR"
ln -sf -- "$INSTALL_DIR/bin/nginx-vhost-generator" "$TARGET"
ln -sf -- "$INSTALL_DIR/uninstall.sh" "$UNINSTALL_TARGET"
install -d -o root -g root -m 0700 "$CONFIG_DIR"

# Optional dependencies (certbot, logrotate) are never installed
# silently: for each missing one the updater asks first and installs
# from APT only on an explicit yes (default: No; the prompt reads
# from /dev/tty, and NVM_AUTO_INSTALL_DEPS=true installs without
# asking). Declining only warns — the update continues either way.
# nginx was already settled by the gate above and is not asked
# about again. The logrotate rule is still ensured below, even when
# the binary was declined or is unavailable. (The modules were
# sourced once from the update source at the gate; APP_ROOT now
# points at the installation.)
APP_ROOT="$INSTALL_DIR"
export APP_ROOT
dependencies_ensure_optional
logrotate_ensure_rule >/dev/null 2>&1 || warn "Continuing without a logrotate rule: run '$TARGET --ensure-logrotate' later."

# Verify the update; restore the backup on failure.
rollback_update() {
    warn "Restoring the previous installation from ${BACKUP_DIR}..."
    find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 ! -name backup -exec rm -rf -- {} +
    tar -xzf "${BACKUP_DIR}/install.tar.gz" -C "$INSTALL_DIR" || fail "Rollback failed: restore ${BACKUP_DIR} manually."
    ln -sf -- "$INSTALL_DIR/bin/nginx-vhost-generator" "$TARGET"
    ln -sf -- "$INSTALL_DIR/uninstall.sh" "$UNINSTALL_TARGET"
}
if ! nginx -t >/dev/null 2>&1; then
    rollback_update
    fail "Verification failed: nginx -t did not succeed. The previous installation (${INSTALLED_VERSION}) was restored."
fi
if ! "$TARGET" --list >/dev/null 2>&1; then
    rollback_update
    fail "Verification failed: the updated CLI does not respond to --list. The previous installation (${INSTALLED_VERSION}) was restored."
fi
success "Nginx VHost Manager updated: ${INSTALLED_VERSION} -> ${NEW_VERSION}."
info "Backup of the previous installation: $BACKUP_DIR"
