#!/usr/bin/env bash
# Dev-channel fetching for the release channel, split from
# release-channel.sh by responsibility: local clone detection,
# fast-forward pull through the clone origin (deploy key / SSH
# alias), the fetch dispatch between dev clone and stable archive,
# and local-source detection. Without a clone the dev channel fails
# closed; nothing is downloaded as a branch archive. Sourced only by
# release-channel.sh; whenever this file changes, update its SHA256
# in bootstrap.sh.

nvm_channel_clone_root_in() {
    local dir="$1" root=""
    [[ -n "$dir" && -d "$dir" ]] || return 0
    command -v git >/dev/null 2>&1 || return 0
    root="$(git -c safe.directory='*' -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || return 0
    [[ -n "$root" ]] || return 0
    git -c safe.directory="$root" -C "$root" remote get-url origin >/dev/null 2>&1 || return 0
    if [[ -f "$root/bootstrap.sh" && -f "$root/bin/nginx-vhost-generator" \
        && -f "$root/VERSION" && ! -f "$root/.nvm-install" ]]; then
        printf '%s' "$root"
    fi
}

# Pull the clone fast-forward through its origin (never a guessed
# remote, so SSH aliases/deploy keys keep working). As root in a
# clone owned by another user, pull as that owner.
nvm_channel_pull_clone() {
    local root="$1" owner_uid="" owner_name="" owner_home=""
    if [[ "$(id -u)" == "0" ]] && command -v runuser >/dev/null 2>&1; then
        owner_uid="$(stat -c %u "$root" 2>/dev/null || true)"
        if [[ -n "$owner_uid" && "$owner_uid" != "0" ]]; then
            owner_name="$(id -un "$owner_uid" 2>/dev/null || true)"
            owner_home="$(getent passwd "$owner_uid" 2>/dev/null | cut -d: -f6)"
            [[ -d "$owner_home" ]] || owner_home="$root"
            if [[ -n "$owner_name" ]]; then
                runuser -u "$owner_name" -- env HOME="$owner_home" \
                    USER="$owner_name" LOGNAME="$owner_name" \
                    git -c safe.directory="$root" -C "$root" \
                    pull --ff-only origin "$NVM_RELEASE_REF"
                return $?
            fi
        fi
    fi
    git -c safe.directory="$root" -C "$root" pull --ff-only origin "$NVM_RELEASE_REF"
}

# nvm_channel_origin_is_this_project ORIGIN_URL
# A remote origin must resolve to exactly the selected owner/repo
# slug. SSH host aliases (deploy keys) are accepted because the
# slug parser reads the path, not the host: e.g.
# git@github-maralexofficial-nginx-vhost-generator:maralexofficial/nginx-vhost-generator.git
# A local path/file mirror is operator-configured and the tree
# identity is verified by the required-files/VERSION checks before
# anything installs.
nvm_channel_origin_is_this_project() {
    local origin_url="$1" slug
    case "$origin_url" in
        ''|/*|./*|../*|file://*) return 0 ;;
    esac
    slug="$(nvm_channel_slug_from_origin_url "$origin_url")"
    [[ "$slug" == "$NVM_RELEASE_REPO" ]]
}

# Dev channel: pull the local clone and use its tree. No clone
# fails closed with instructions; nothing is downloaded as archive.
nvm_channel_fetch_dev_clone() {
    command -v git >/dev/null 2>&1 \
        || nvm_channel_fail "git is required for the dev channel (main is pulled into a local clone, not downloaded as an archive). Aborting, nothing installed."
    nvm_channel_warn "Dev channel: unverified development state (ref $NVM_RELEASE_REF), not a release; do not use it in production."
    local root="" dir
    for dir in "$NVM_CHANNEL_START_DIR" "$PWD"; do
        root="$(nvm_channel_clone_root_in "$dir")"
        [[ -n "$root" ]] && break
    done
    [[ -n "$root" ]] || nvm_channel_fail "Dev channel needs a local git clone: there is no unauthenticated archive download. Clone the repository, then run the bootstrap inside the clone:
  git clone git@github.com:$NVM_RELEASE_REPO.git
  cd ${NVM_RELEASE_REPO##*/}
  sudo bash bootstrap.sh install --channel dev
(Use your SSH alias instead of github.com when the deploy key is bound to one.) Aborting, nothing installed."
    local origin_url dirty branch
    origin_url="$(git -c safe.directory="$root" -C "$root" remote get-url origin 2>/dev/null || true)"
    nvm_channel_origin_is_this_project "$origin_url" \
        || nvm_channel_fail "Local clone origin does not point at $NVM_RELEASE_REPO (found: ${origin_url:-none}). Refusing to install from a foreign clone (fail-closed)."
    dirty="$(git -c safe.directory="$root" -C "$root" status --porcelain 2>/dev/null || true)"
    [[ -z "$dirty" ]] \
        || nvm_channel_fail "Local clone $root has uncommitted changes; the dev channel installs exactly the committed state. Commit or stash them first (fail-closed)."
    branch="$(git -c safe.directory="$root" -C "$root" symbolic-ref --short -q HEAD || true)"
    [[ "$branch" == "$NVM_RELEASE_REF" ]] \
        || nvm_channel_fail "Local clone $root is on branch '${branch:-detached}', not '$NVM_RELEASE_REF'. Check out $NVM_RELEASE_REF first (fail-closed)."
    nvm_channel_info "Updating local clone $root through its origin (dev channel)..."
    nvm_channel_pull_clone "$root" \
        || nvm_channel_fail "git pull in $root failed (deploy key, network or local changes). Aborting, nothing installed."
    NVM_RELEASE_RESOLVED_COMMIT="$(git -c safe.directory="$root" -C "$root" rev-parse HEAD 2>/dev/null || true)"
    [[ "$NVM_RELEASE_RESOLVED_COMMIT" =~ ^[0-9a-f]{40}$ ]] \
        || nvm_channel_fail "Could not resolve the clone commit in $root (fail-closed)."
    local fetched
    fetched="$(git -c safe.directory="$root" -C "$root" rev-parse FETCH_HEAD 2>/dev/null || true)"
    [[ "$fetched" == "$NVM_RELEASE_RESOLVED_COMMIT" ]] \
        || nvm_channel_fail "Clone HEAD does not match the pulled $NVM_RELEASE_REF state (fail-closed)."
    nvm_channel_verify_source_version "$root"
    NVM_RELEASE_SOURCE_ROOT="$root"
}

# nvm_channel_fetch_source STAGING_DIR
# Stable: downloads and extracts the verified archive below
# STAGING_DIR. Dev: pulls the local clone (STAGING_DIR unused).
# Sets NVM_RELEASE_SOURCE_ROOT; caller owns STAGING_DIR cleanup.
nvm_channel_fetch_source() {
    if [[ "$NVM_RELEASE_CHANNEL" == "dev" ]]; then
        nvm_channel_fetch_dev_clone
        return 0
    fi
    local staging="$1" archive="$1/nginx-vhost-generator.tar.gz"
    mkdir -p -- "$staging/source"
    nvm_channel_download_archive "$archive" "$staging"
    tar --no-same-owner --no-same-permissions -xzf "$archive" --strip-components=1 -C "$staging/source" \
        || nvm_channel_fail "Could not extract the downloaded repository archive."
    nvm_channel_verify_source_version "$staging/source"
    NVM_RELEASE_SOURCE_ROOT="$staging/source"
}

# nvm_channel_local_source_root SCRIPT_PATH [EXCLUDE_DIR]
# Prints the local source tree next to the entrypoint when no explicit
# channel/version/ref selection was made. Prints nothing when the
# selected source must be downloaded. EXCLUDE_DIR (the installation
# itself, for update.sh) never counts as a source.
nvm_channel_local_source_root() {
    local script_path="$1" exclude_dir="${2:-}" script_dir exclude_real=""
    nvm_channel_selection_is_explicit && return 0
    [[ -n "$script_path" && -f "$script_path" ]] || return 0
    script_dir="$(cd -- "$(dirname -- "$script_path")" && pwd -P)"
    if [[ -n "$exclude_dir" && -d "$exclude_dir" ]]; then
        exclude_real="$(cd -- "$exclude_dir" && pwd -P)"
        [[ "$script_dir" == "$exclude_real" ]] && return 0
    fi
    if [[ -f "$script_dir/bin/nginx-vhost-generator" \
        && -f "$script_dir/.env.example" \
        && -f "$script_dir/VERSION" \
        && -f "$script_dir/install.sh" \
        && -f "$script_dir/update.sh" \
        && -f "$script_dir/migrate.sh" \
        && -f "$script_dir/uninstall.sh" \
        && -f "$script_dir/bootstrap/release-channel.sh" \
        && -f "$script_dir/bootstrap/release-fetch.sh" \
        && -f "$script_dir/bootstrap/release-dev-clone.sh" ]]; then
        printf '%s' "$script_dir"
    fi
}
