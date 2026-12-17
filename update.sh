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
# Source selection (development vs. production):
#   default / --channel stable
#       Latest stable GitHub Release, SHA256-verified, fail-closed
#       when no release/asset/checksum can be verified. There is no
#       silent fallback to main. The release is downloaded and
#       verified even when the installed version is already current;
#       only then is the no-op reported.
#   --version vX.Y.Z
#       Exactly that stable GitHub Release (pin or rollback target;
#       a downgrade also needs --allow-downgrade).
#   --channel dev
#       The mutable main branch (development only, warned about).
#   local checkout without a selection
#       Updates from that checkout and downloads nothing. The
#       installed tree itself never counts as an update source.
# A positional ref is no longer accepted; use --channel dev or the
# legacy NVM_REF dev/test hook.
#
# What update.sh does, in order:
#   1. Refuses when no installation (ownership marker) exists.
#   2. Obtains and validates the selected source tree.
#   3. Shows installed version -> new version; already up to date
#      exits 0 without changing the installation.
#   4. Refuses a downgrade unless --allow-downgrade is given.
#   5. Checks that nginx and logrotate are installed (hard requirements) — before
#      the backup and before any write: if one is missing, the
#      updater asks once whether to install it from APT (explicit
#      yes only, default No; the prompt reads from /dev/tty).
#      Declining, or no terminal, aborts with a clear error and
#      nothing is changed. NVM_AUTO_INSTALL_DEPS=true installs them
#      without asking.
#   6. Backs up the previous program files (tarball), .env, VERSION
#      and the ownership marker under backup/<timestamp>/.
#   7. Replaces the program files, preserving .env and user-edited
#      stubs (a modified stub is kept and the new version is
#      installed as <name>.stub.new, with a warning). The ownership
#      marker records the new channel/version/tag/ref.
#   8. Asks about the remaining (optional) missing dependencies
#      (certbot), installs chosen ones from APT only on
#      an explicit yes, then ensures the managed logrotate rule.
#   9. Verifies the update with a real `nginx -t` and a `--list`
#      smoke check; on failure the previous installation is restored.
# No VHost configuration is created, changed or deleted. No user data
# is deleted and no secret is written to any log.

# Local-tree-only entrypoint: channel logic lives in bootstrap.sh.
# Piped in alone (curl|bash) there is no local tree, so refuse and
# point at the bootstrap instead of downloading anything here.
nvm_script="${BASH_SOURCE[0]:-}"
nvm_dir=""
[[ -n "$nvm_script" && -f "$nvm_script" ]] \
    && nvm_dir="$(cd -- "$(dirname -- "$nvm_script")" && pwd -P)"
if [[ -z "$nvm_dir" || ! -f "$nvm_dir/bootstrap/installer-common.sh" \
    || -L "$nvm_dir/bootstrap/installer-common.sh" ]]; then
    printf '[FAIL] update.sh is local-tree-only and must not be piped alone. Use the bootstrap: curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/bootstrap.sh | sudo bash -s -- %s
' "update" >&2
    exit 1
fi
# shellcheck disable=SC1091
source "$nvm_dir/bootstrap/installer-common.sh"

INSTALL_DIR="${NVM_INSTALL_DIR:-/opt/nginx-vhost-generator}"
BIN_DIR="${NVM_BIN_DIR:-/usr/local/bin}"
CONFIG_DIR="${NVM_CONFIG_DIR:-/etc/nginx-vhost-generator}"
TARGET="$BIN_DIR/nginx-vhost-generator"
UNINSTALL_TARGET="$BIN_DIR/nginx-vhost-generator-uninstall"
ALLOW_DOWNGRADE="${NVM_ALLOW_DOWNGRADE:-false}"
TEST_UPDATE="${NVM_TEST_UPDATE:-false}"
UPDATE_SOURCE_DIR="${NVM_UPDATE_SOURCE_DIR:-}"
TEMP_DIR=""
BACKUP_DIR=""
nvm_installer_traps "Update"


usage() {
    printf 'Usage: bash update.sh [--allow-downgrade]
'
    printf 'Local-tree-only updater; channel selection lives in bootstrap.sh:
'
    printf '  bash bootstrap.sh update [--channel stable|dev] [--version vX.Y.Z] [--allow-downgrade]
'
    printf '  --allow-downgrade Allow updating to an older version than the installed one.
'
}

for arg in "$@"; do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
        --allow-downgrade) ALLOW_DOWNGRADE=true ;;
        --channel|--channel=*|--version|--version=*)
            fail "Channel selection lives in bootstrap.sh: bash bootstrap.sh update $arg" ;;
        --*) fail "Unknown option: $arg. See update.sh --help." ;;
        *) fail "Positional refs are not accepted: $arg. Use bash bootstrap.sh update --channel dev for main or --version vX.Y.Z for a release." ;;
    esac
done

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

nvm_installer_require_linux_root "updater" "update.sh" "$INSTALL_DIR" "$BIN_DIR" "$CONFIG_DIR"
nvm_installer_require_commands
nvm_installer_validate_paths "$INSTALL_DIR" "$BIN_DIR" "$CONFIG_DIR" "$TEST_UPDATE"

marker="$INSTALL_DIR/.nvm-install"
if [[ ! -f "$marker" || -L "$marker" || "$(head -n 1 "$marker")" != "nginx-vhost-generator:system:v1" ]]; then
    fail "Nginx VHost Manager is not installed at $INSTALL_DIR (no ownership marker). Run install.sh first."
fi
[[ -f "$INSTALL_DIR/VERSION" ]] || fail "Installed VERSION file is missing: $INSTALL_DIR/VERSION"
INSTALLED_VERSION="$(tr -d '[:space:]' < "$INSTALL_DIR/VERSION")"
[[ "$INSTALLED_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Installed version is not a plain MAJOR.MINOR.PATCH version: $INSTALLED_VERSION"

nvm_installer_resolve_source "${BASH_SOURCE[0]:-}" "$INSTALL_DIR" "Updating" "$UPDATE_SOURCE_DIR"
nvm_installer_load_validated_source "$SOURCE_ROOT" "$SOURCE_CHANNEL"
NEW_VERSION="$NVM_INSTALLER_SOURCE_VERSION"

comparison="$(compare_versions "$INSTALLED_VERSION" "$NEW_VERSION")"
if [[ "$comparison" == "0" ]]; then
    # Dev/local trees move without a version bump: a different
    # commit is a real update, the same commit is a no-op.
    installed_commit="$(sed -n 's/^commit=//p' "$marker" | head -n 1)"
    if [[ ( "$SOURCE_CHANNEL" == "dev" || "$SOURCE_CHANNEL" == "local" ) \
        && -n "$SOURCE_COMMIT" && "$SOURCE_COMMIT" != "$installed_commit" ]]; then
        info "Same version ${INSTALLED_VERSION}, new commit ${SOURCE_COMMIT:0:8} (was ${installed_commit:0:8}); updating."
    else
        info "Nginx VHost Manager is already up to date (${INSTALLED_VERSION})."
        exit 0
    fi
fi
if [[ "$comparison" == "1" && "$ALLOW_DOWNGRADE" != "true" ]]; then
    fail "Refusing to downgrade from ${INSTALLED_VERSION} to ${NEW_VERSION}. Pass --allow-downgrade (or set NVM_ALLOW_DOWNGRADE=true) only if you really mean it."
fi
info "Updating Nginx VHost Manager: ${INSTALLED_VERSION} -> ${NEW_VERSION}"

# nginx and logrotate are hard requirements, so the gates run here — after the version checks, before
# the backup and before any write. A failed gate leaves the installed
# version untouched. The modules are sourced exactly once.
nvm_installer_source_modules "$SOURCE_ROOT"
# The gate prints the abort reason itself; nothing is changed yet.
dependencies_require_nginx || exit 1
dependencies_require_logrotate || exit 1

# Custom stubs live in the configuration tree and are never touched
# by an update; only make sure the directory exists (older installs
# predate it). A symlinked stubs directory aborts before any write.
nvm_installer_ensure_config_dirs "$CONFIG_DIR"

# Back up the previous installation first (tarball without backup/
# itself, plus the small files for quick reference).
mkdir -p -- "$INSTALL_DIR/backup" || fail "Unable to create backup directory: $INSTALL_DIR/backup"
chmod 0700 "$INSTALL_DIR/backup" 2>/dev/null || true
# Unique directory (second-resolution timestamps collide on rapid
# retries) with private permissions: the tarball can contain .env
# copies and edited stubs.
BACKUP_DIR="$(mktemp -d "$INSTALL_DIR/backup/$(date +%Y%m%d-%H%M%S)-XXXXXX")" \
    || fail "Unable to create backup directory under $INSTALL_DIR/backup"
chmod 0700 "$BACKUP_DIR"
tar -C "$INSTALL_DIR" --exclude=backup -cf - . | gzip > "$BACKUP_DIR/install.tar.gz" || fail "Unable to back up the previous installation."
chmod 0600 "$BACKUP_DIR/install.tar.gz"
cp -p -- "$INSTALL_DIR/VERSION" "$BACKUP_DIR/VERSION" 2>/dev/null || true
cp -p -- "$marker" "$BACKUP_DIR/.nvm-install" 2>/dev/null || true
if [[ -f "$CONFIG_DIR/.env" && ! -L "$CONFIG_DIR/.env" ]]; then
    cp -p -- "$CONFIG_DIR/.env" "$BACKUP_DIR/.env" 2>/dev/null || true
    chmod 0600 "$BACKUP_DIR/.env" 2>/dev/null || true
fi
# The logrotate rule and config-dir state are part of the update
# surface, so rollback must be able to restore them too.
LOGROTATE_RULE_FILE="${LOGROTATE_CONFIG:-/etc/logrotate.d/nginx-vhosts}"
if [[ -f "$LOGROTATE_RULE_FILE" && ! -L "$LOGROTATE_RULE_FILE" ]]; then
    cp -p -- "$LOGROTATE_RULE_FILE" "$BACKUP_DIR/logrotate-rule" 2>/dev/null || true
fi
printf '%s\n' "$(stat -c '%a' "$CONFIG_DIR" 2>/dev/null || printf '700')" > "$BACKUP_DIR/config-dir-mode"
# Keep the newest 5 update backups; older ones are pruned so backups
# do not grow without bound. Only our timestamped dirs are touched.
find "$INSTALL_DIR/backup" -mindepth 1 -maxdepth 1 -type d \
    -name '20[0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]*' \
    -printf '%T@ %p\n' 2>/dev/null | sort -rn | tail -n +6 \
    | cut -d' ' -f2- | while IFS= read -r old_backup; do
        [[ -n "$old_backup" && "$old_backup" == "$INSTALL_DIR/backup/"* ]] \
            && rm -rf -- "$old_backup"
    done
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
nvm_installer_copy_source "$SOURCE_ROOT" "$INSTALL_DIR"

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

nvm_installer_chmod_entrypoints "$INSTALL_DIR"
nvm_installer_write_marker "$INSTALL_DIR" "system" "$SOURCE_CHANNEL" "$NEW_VERSION" "$SOURCE_TAG" "$SOURCE_REF" "$SOURCE_COMMIT"
nvm_installer_write_stub_manifest "$INSTALL_DIR"
nvm_installer_install_links "$INSTALL_DIR" "$BIN_DIR"

nvm_installer_ensure_optional "$INSTALL_DIR" "$TARGET"

# Verify the update; restore the backup on failure.
rollback_update() {
    warn "Restoring the previous installation from ${BACKUP_DIR}..."
    find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 ! -name backup -exec rm -rf -- {} +
    tar --no-same-owner -xzf "${BACKUP_DIR}/install.tar.gz" -C "$INSTALL_DIR" || fail "Rollback failed: restore ${BACKUP_DIR} manually."
    ln -sf -- "$INSTALL_DIR/bin/nginx-vhost-generator" "$TARGET"
    ln -sf -- "$INSTALL_DIR/uninstall.sh" "$UNINSTALL_TARGET"
    # Restore the parts outside the program tree that the update may
    # have changed: config .env, logrotate rule, config-dir mode.
    if [[ -f "${BACKUP_DIR}/.env" ]]; then
        install -o root -g root -m 0600 "${BACKUP_DIR}/.env" "$CONFIG_DIR/.env" 2>/dev/null \
            || cp -p -- "${BACKUP_DIR}/.env" "$CONFIG_DIR/.env" || true
    fi
    if [[ -f "${BACKUP_DIR}/logrotate-rule" && -n "${LOGROTATE_RULE_FILE:-}" ]]; then
        cp -p -- "${BACKUP_DIR}/logrotate-rule" "$LOGROTATE_RULE_FILE" || true
    fi
    if [[ -f "${BACKUP_DIR}/config-dir-mode" ]]; then
        chmod "$(cat -- "${BACKUP_DIR}/config-dir-mode")" "$CONFIG_DIR" 2>/dev/null || true
    fi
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
