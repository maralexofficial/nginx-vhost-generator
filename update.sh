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
#   5. Checks that nginx is installed (hard requirement) — before
#      the backup and before any write: if nginx is missing, the
#      updater asks once whether to install it from APT (explicit
#      yes only, default No; the prompt reads from /dev/tty).
#      Declining, or no terminal, aborts with a clear error and
#      nothing is changed. NVM_AUTO_INSTALL_DEPS=true installs nginx
#      without asking.
#   6. Backs up the previous program files (tarball), .env, VERSION
#      and the ownership marker under backup/<timestamp>/.
#   7. Replaces the program files, preserving .env and user-edited
#      stubs (a modified stub is kept and the new version is
#      installed as <name>.stub.new, with a warning). The ownership
#      marker records the new channel/version/tag/ref.
#   8. Asks about the remaining (optional) missing dependencies
#      (certbot, logrotate), installs chosen ones from APT only on
#      an explicit yes, then ensures the managed logrotate rule.
#   9. Verifies the update with a real `nginx -t` and a `--list`
#      smoke check; on failure the previous installation is restored.
# No VHost configuration is created, changed or deleted. No user data
# is deleted and no secret is written to any log.

# Shared bootstrap loader (deliberately minimal inline code): source
# bootstrap/release-channel.sh from the local tree next to this script
# when there is one (clone, downloaded copy or installed copy -- same
# provenance as the script itself). Piped in via curl|bash there is
# no local tree, so download the helper from the same repository
# (NVM_BOOTSTRAP_REF, default main) and source it only after
# verifying its SHA256 against the hash embedded below; any failure
# is fail-closed and unverified code is never sourced. To pin the
# bootstrap as well as the payload, fetch this script from a release
# tag and set NVM_BOOTSTRAP_REF to the same tag.
NVM_RELEASE_CHANNEL_SHA256="858b3e30937909dba8ce28ca7935e2458fd1e41fef48acd412a3a6849066a8cb"; NVM_INSTALLER_COMMON_SHA256="b630fd9b45559739c6d4daca1f5ab7c6c5feac47de2b845c2252ebe1a58fa176"
nvm_script="${BASH_SOURCE[0]:-}"; nvm_dir=""; [[ -f "$nvm_script" ]] && nvm_dir="$(cd -- "$(dirname -- "$nvm_script")" && pwd -P)"
# Updater slug: NVM_REPO wins, else clone origin (https/ssh/scp
# incl. SSH aliases), else default; helpers stay SHA256-verified.
nvm_repo="${NVM_REPO:-}"; if [[ -z "$nvm_repo" ]]; then for nvm_probe in "$nvm_dir" "$PWD"; do [[ -n "$nvm_probe" && -d "$nvm_probe" ]] || continue; nvm_origin="$(git -C "$nvm_probe" remote get-url origin 2>/dev/null || true)"; nvm_repo="$(printf '%s' "$nvm_origin" | sed -E 's#/$##; s#\.git$##; s#/$##; s#^(https?|git)://github\.com/##; s#^ssh://[^/]+/##; s#^([^/@:]+@)?[^/:]+:##')"; [[ "$nvm_repo" =~ ^[A-Za-z0-9_.-]+/nginx-vhost-generator$ ]] && break; nvm_repo=""; done; fi
nvm_repo="${nvm_repo:-maralexofficial/nginx-vhost-generator}"
for nvm_helper in release-channel installer-common; do
    nvm_expected="$NVM_RELEASE_CHANNEL_SHA256"; [[ "$nvm_helper" == installer-common ]] && nvm_expected="$NVM_INSTALLER_COMMON_SHA256"
    # shellcheck disable=SC1090
    if [[ -n "$nvm_dir" && -f "$nvm_dir/bootstrap/$nvm_helper.sh" && ! -L "$nvm_dir/bootstrap/$nvm_helper.sh" ]]; then source "$nvm_dir/bootstrap/$nvm_helper.sh"; else nvm_tmp="$(mktemp -d)" && curl --fail --silent --show-error --location "https://raw.githubusercontent.com/${nvm_repo}/${NVM_BOOTSTRAP_REF:-main}/bootstrap/$nvm_helper.sh" -o "$nvm_tmp/$nvm_helper.sh" && [[ "$(sha256sum "$nvm_tmp/$nvm_helper.sh" 2>/dev/null | awk '{print $1}')" == "$nvm_expected" ]] && source "$nvm_tmp/$nvm_helper.sh" && rm -rf -- "$nvm_tmp" || { rm -rf -- "${nvm_tmp:-/nonexistent}"; printf '[FAIL] Could not load verified bootstrap/%s.sh (fail-closed).
' "$nvm_helper" >&2; exit 1; }; fi
done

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
    printf 'Usage: bash update.sh [--channel stable|dev] [--version vX.Y.Z] [--allow-downgrade]\n'
    printf '  --channel stable  Update to the latest stable GitHub Release (default).\n'
    printf '  --channel dev     Update to the mutable main branch (development only).\n'
    printf '  --version vX.Y.Z  Update to exactly this stable release (pin/rollback;\n'
    printf '                    a downgrade also needs --allow-downgrade).\n'
    printf '  --allow-downgrade Allow updating to an older version than the installed one.\n'
    printf 'Environment: NVM_CHANNEL, NVM_VERSION, NVM_REPO, NVM_BOOTSTRAP_REF.\n'
    printf 'Running from a local clone without a channel/version selection\n'
    printf 'updates from that clone (development checkout) and downloads nothing.\n'
}

nvm_channel_init "$nvm_dir"
nvm_channel_parse_args "$@"
for arg in "${NVM_CHANNEL_REMAINING_ARGS[@]}"; do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
        --allow-downgrade) ALLOW_DOWNGRADE=true ;;
        --*) fail "Unknown option: $arg. See update.sh --help." ;;
        *) fail "Positional refs are no longer accepted: $arg. Use --channel dev for main, --version vX.Y.Z for a release, or NVM_REF as the legacy dev/test hook." ;;
    esac
done
nvm_channel_normalize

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
    info "Nginx VHost Manager is already up to date (${INSTALLED_VERSION})."
    exit 0
fi
if [[ "$comparison" == "1" && "$ALLOW_DOWNGRADE" != "true" ]]; then
    fail "Refusing to downgrade from ${INSTALLED_VERSION} to ${NEW_VERSION}. Pass --allow-downgrade (or set NVM_ALLOW_DOWNGRADE=true) only if you really mean it."
fi
info "Updating Nginx VHost Manager: ${INSTALLED_VERSION} -> ${NEW_VERSION}"

# nginx is a hard requirement: without it this tool cannot do
# anything, so the gate runs here — after the version checks, before
# the backup and before any write. A failed gate leaves the installed
# version untouched. The modules are sourced exactly once.
nvm_installer_source_modules "$SOURCE_ROOT"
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
nvm_installer_write_marker "$INSTALL_DIR" "system" "$SOURCE_CHANNEL" "$NEW_VERSION" "$SOURCE_TAG" "$SOURCE_REF"
nvm_installer_write_stub_manifest "$INSTALL_DIR"
nvm_installer_install_links "$INSTALL_DIR" "$BIN_DIR"
install -d -o root -g root -m 0700 "$CONFIG_DIR"

nvm_installer_ensure_optional "$INSTALL_DIR" "$TARGET"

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
