#!/usr/bin/env bash
# Shared release-channel core for install.sh and update.sh.
#
# One responsibility: decide which source tree an installer or updater
# may use, and obtain that tree without ever silently falling back to
# the mutable main branch.
#
#   default / --channel stable
#       Latest stable GitHub Release. The release asset
#       nginx-vhost-generator-X.Y.Z.tar.gz is downloaded together with
#       SHA256SUMS and is used only after checksum, archive-safety and
#       extracted-VERSION verification.
#   --version vX.Y.Z
#       Exactly that stable GitHub Release (pin or rollback target).
#   --channel dev
#       The mutable main branch, from a local git clone only: the
#       clone is pulled fast-forward through its origin (deploy key
#       / SSH alias) and installed from the local tree. There is no
#       unauthenticated branch-archive download; without a clone the
#       dev channel fails closed. Always prints a warning.
#   NVM_REF=<ref>
#       Legacy dev/test hook. Setting it selects the dev channel with
#       that ref; combining it with stable or --version is refused.
#
# If a stable release, asset or checksum cannot be resolved or
# verified, every function here fails closed. Slug: NVM_REPO wins,
# else clone origin, else maralexofficial/nginx-vhost-generator.
# Whenever this file changes, update the SHA256 in bootstrap.sh.
#
# Interface:
#   nvm_channel_init [START_DIR]
#   nvm_channel_parse_args "$@"   # unknown args: NVM_CHANNEL_REMAINING_ARGS
#   nvm_channel_normalize
#   nvm_channel_selection_is_explicit
#   nvm_channel_local_source_root SCRIPT_PATH [EXCLUDE_DIR]
#   nvm_channel_fetch_source STAGING_DIR
#       -> NVM_RELEASE_SOURCE_ROOT, NVM_RELEASE_RESOLVED_VERSION/TAG

# Channel state, consumed by the sourcing entrypoint.
# shellcheck disable=SC2034
NVM_RELEASE_CHANNEL=""
# shellcheck disable=SC2034
NVM_RELEASE_VERSION_PIN=""
# shellcheck disable=SC2034
NVM_RELEASE_REF="main"
# shellcheck disable=SC2034
NVM_RELEASE_REPO="maralexofficial/nginx-vhost-generator"
NVM_RELEASE_CHANNEL_EXPLICIT=false
NVM_RELEASE_VERSION_EXPLICIT=false
NVM_RELEASE_REF_EXPLICIT=false
# shellcheck disable=SC2034
NVM_RELEASE_RESOLVED_VERSION=""
# shellcheck disable=SC2034
NVM_RELEASE_RESOLVED_TAG=""
# shellcheck disable=SC2034
NVM_RELEASE_SOURCE_ROOT=""
# shellcheck disable=SC2034
NVM_RELEASE_RESOLVED_COMMIT=""
NVM_CHANNEL_START_DIR=""
# shellcheck disable=SC2034
NVM_CHANNEL_REMAINING_ARGS=()

nvm_channel_info() { printf '[INFO] %s\n' "$*"; }
nvm_channel_success() { printf '[ OK ] %s\n' "$*"; }
nvm_channel_warn() { printf '[WARN] %s\n' "$*" >&2; }
nvm_channel_fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

# Print the owner/repo slug of a GitHub origin URL (https, git or
# ssh://, and scp-style [user@]host:owner/repo including SSH host
# aliases). Prints nothing for anything else, and only accepts this
# project's repository name so an unrelated clone in the working
# directory can never redirect the download.
nvm_channel_slug_from_origin_url() {
    local url="$1" path=""
    url="${url%/}"
    url="${url%.git}"
    url="${url%/}"
    case "$url" in
        https://github.com/*|http://github.com/*|git://github.com/*)
            path="${url#*github.com/}" ;;
        ssh://*/*)
            path="${url#ssh://}"
            path="${path#*/}" ;;
        *:*)
            path="${url#*:}" ;;
        *)
            return 0 ;;
    esac
    if [[ "$path" =~ ^[A-Za-z0-9_.-]+/nginx-vhost-generator$ \
        && "$path" != *".."* ]]; then
        printf '%s' "$path"
    fi
}

# nvm_channel_default_repo [START_DIR]
# Explicit NVM_REPO wins; otherwise derive the slug from the origin
# of a clone at START_DIR (the entrypoint's directory) or the
# current directory; otherwise the documented default.
nvm_channel_default_repo() {
    local start_dir="${1:-}" dir origin slug
    if [[ -n "${NVM_REPO:-}" ]]; then
        printf '%s' "$NVM_REPO"
        return 0
    fi
    if command -v git >/dev/null 2>&1; then
        for dir in "$start_dir" "$PWD"; do
            [[ -n "$dir" && -d "$dir" ]] || continue
            origin="$(git -C "$dir" remote get-url origin 2>/dev/null || true)"
            slug="$(nvm_channel_slug_from_origin_url "$origin")"
            if [[ -n "$slug" ]]; then
                printf '%s' "$slug"
                return 0
            fi
        done
    fi
    printf '%s' "maralexofficial/nginx-vhost-generator"
}

nvm_channel_init() {
    NVM_CHANNEL_START_DIR="${1:-}"
    NVM_RELEASE_CHANNEL="${NVM_CHANNEL:-}"
    NVM_RELEASE_VERSION_PIN="${NVM_VERSION:-}"
    NVM_RELEASE_REF="${NVM_REF:-main}"
    NVM_RELEASE_REPO="$(nvm_channel_default_repo "${1:-}")"
    NVM_RELEASE_CHANNEL_EXPLICIT=false
    NVM_RELEASE_VERSION_EXPLICIT=false
    NVM_RELEASE_REF_EXPLICIT=false
    [[ -n "$NVM_RELEASE_CHANNEL" ]] && NVM_RELEASE_CHANNEL_EXPLICIT=true
    [[ -n "$NVM_RELEASE_VERSION_PIN" ]] && NVM_RELEASE_VERSION_EXPLICIT=true
    [[ -n "${NVM_REF:-}" ]] && NVM_RELEASE_REF_EXPLICIT=true
    NVM_RELEASE_RESOLVED_VERSION=""
    NVM_RELEASE_RESOLVED_TAG=""
    NVM_RELEASE_SOURCE_ROOT=""
    NVM_RELEASE_RESOLVED_COMMIT=""
    NVM_CHANNEL_REMAINING_ARGS=()
}

nvm_channel_normalize() {
    [[ "$NVM_RELEASE_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && "$NVM_RELEASE_REPO" != *".."* ]] \
        || nvm_channel_fail "Invalid NVM_REPO value: $NVM_RELEASE_REPO (expected owner/repo)."
    [[ "$NVM_RELEASE_REF" =~ ^[A-Za-z0-9._/-]+$ && "$NVM_RELEASE_REF" != *".."* && "$NVM_RELEASE_REF" != /* && "$NVM_RELEASE_REF" != */ ]] \
        || nvm_channel_fail "Invalid source ref: $NVM_RELEASE_REF"

    if [[ -n "$NVM_RELEASE_VERSION_PIN" ]]; then
        NVM_RELEASE_VERSION_PIN="${NVM_RELEASE_VERSION_PIN#v}"
        [[ "$NVM_RELEASE_VERSION_PIN" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
            || nvm_channel_fail "Invalid --version value: $NVM_RELEASE_VERSION_PIN (expected vX.Y.Z)."
        [[ -z "$NVM_RELEASE_CHANNEL" ]] && NVM_RELEASE_CHANNEL="stable"
        [[ "$NVM_RELEASE_CHANNEL" == "stable" ]] \
            || nvm_channel_fail "--version pins a stable release and cannot be combined with --channel $NVM_RELEASE_CHANNEL."
    fi

    if [[ -z "$NVM_RELEASE_CHANNEL" ]]; then
        if [[ "$NVM_RELEASE_REF_EXPLICIT" == true ]]; then
            NVM_RELEASE_CHANNEL="dev"
        else
            NVM_RELEASE_CHANNEL="stable"
        fi
    fi

    [[ "$NVM_RELEASE_CHANNEL" == "stable" || "$NVM_RELEASE_CHANNEL" == "dev" ]] \
        || nvm_channel_fail "Invalid channel: $NVM_RELEASE_CHANNEL (expected stable or dev)."

    if [[ "$NVM_RELEASE_CHANNEL" == "stable" && "$NVM_RELEASE_REF_EXPLICIT" == true ]]; then
        nvm_channel_fail "NVM_REF is a dev/test hook and cannot be combined with the stable channel. Use --version vX.Y.Z to pin a release, or --channel dev to follow a ref."
    fi
}

nvm_channel_selection_is_explicit() {
    [[ "$NVM_RELEASE_CHANNEL_EXPLICIT" == true \
        || "$NVM_RELEASE_VERSION_EXPLICIT" == true \
        || "$NVM_RELEASE_REF_EXPLICIT" == true ]]
}

# Parse the shared channel options. Anything else is collected in
# NVM_CHANNEL_REMAINING_ARGS for the entrypoint to handle or reject.
# Help stays with the entrypoint, so -h/--help is passed through.
nvm_channel_parse_args() {
    NVM_CHANNEL_REMAINING_ARGS=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --channel)
                [[ $# -ge 2 ]] || nvm_channel_fail "--channel requires a value (stable or dev)."
                NVM_RELEASE_CHANNEL="$2"
                NVM_RELEASE_CHANNEL_EXPLICIT=true
                shift 2
                ;;
            --channel=*)
                [[ -n "${1#--channel=}" ]] || nvm_channel_fail "--channel requires a value (stable or dev)."
                NVM_RELEASE_CHANNEL="${1#--channel=}"
                NVM_RELEASE_CHANNEL_EXPLICIT=true
                shift
                ;;
            --version)
                [[ $# -ge 2 ]] || nvm_channel_fail "--version requires a value (vX.Y.Z)."
                NVM_RELEASE_VERSION_PIN="$2"
                NVM_RELEASE_VERSION_EXPLICIT=true
                shift 2
                ;;
            --version=*)
                [[ -n "${1#--version=}" ]] || nvm_channel_fail "--version requires a value (vX.Y.Z)."
                NVM_RELEASE_VERSION_PIN="${1#--version=}"
                NVM_RELEASE_VERSION_EXPLICIT=true
                shift
                ;;
            *)
                NVM_CHANNEL_REMAINING_ARGS+=("$1")
                shift
                ;;
        esac
    done
}

nvm_channel_sha256_of_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        nvm_channel_fail "sha256sum is required to verify the stable release archive (fail-closed)."
    fi
}

# Reject archives with absolute paths, parent-directory components
# or link entries before anything is extracted.
nvm_channel_validate_archive() {
    local archive="$1" entry listing
    listing="$(tar -tzf "$archive" 2>/dev/null)" \
        || nvm_channel_fail "Downloaded stable release archive is not a readable tar.gz (fail-closed)."
    while IFS= read -r entry; do
        [[ -n "$entry" ]] || continue
        case "$entry" in
            /*|../*|*/../*|*/..)
                nvm_channel_fail "Unsafe entry in stable release archive: $entry (fail-closed)." ;;
        esac
    done <<< "$listing"
    if tar -tvzf "$archive" 2>/dev/null | grep -Eq '^[lh]'; then
        nvm_channel_fail "Stable release archive contains link entries (fail-closed)."
    fi
}

nvm_channel_download_archive() {
    local archive="$1" staging="$2"
    local repository="https://github.com/$NVM_RELEASE_REPO"
    local api_url api_json tag version asset asset_pattern
    local expected actual matches
    api_json="$staging/release.json"
    if [[ -n "$NVM_RELEASE_VERSION_PIN" ]]; then
        api_url="https://api.github.com/repos/$NVM_RELEASE_REPO/releases/tags/v$NVM_RELEASE_VERSION_PIN"
    else
        api_url="https://api.github.com/repos/$NVM_RELEASE_REPO/releases/latest"
    fi

    curl --fail --silent --show-error --location \
        -H "Accept: application/vnd.github+json" \
        -H "User-Agent: nginx-vhost-generator-installer" \
        "$api_url" -o "$api_json" \
        || nvm_channel_fail "Could not resolve a stable Nginx VHost Manager release from GitHub. Refusing to fall back to main (fail-closed); check connectivity, or use --channel dev explicitly for a development build."

    if grep -Eq '"draft"[[:space:]]*:[[:space:]]*true' "$api_json"; then
        nvm_channel_fail "Resolved GitHub release is a draft. Refusing to fall back to main (fail-closed)."
    fi
    if grep -Eq '"prerelease"[[:space:]]*:[[:space:]]*true' "$api_json"; then
        nvm_channel_fail "Resolved GitHub release is a prerelease, not a stable release. Refusing to fall back to main (fail-closed)."
    fi

    tag="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$api_json" | head -n 1)"
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || nvm_channel_fail "Stable release tag is missing or invalid: '${tag:-none}'. Refusing to fall back to main (fail-closed)."
    if [[ -n "$NVM_RELEASE_VERSION_PIN" && "$tag" != "v$NVM_RELEASE_VERSION_PIN" ]]; then
        nvm_channel_fail "Requested release v$NVM_RELEASE_VERSION_PIN was not found (resolved: $tag). Refusing to fall back to main (fail-closed)."
    fi

    version="${tag#v}"
    asset="nginx-vhost-generator-$version.tar.gz"
    asset_pattern="${asset//./\\.}"
    grep -Eq "\"name\"[[:space:]]*:[[:space:]]*\"$asset_pattern\"" "$api_json" \
        || nvm_channel_fail "Stable release $tag does not provide the asset $asset. Refusing to fall back to main (fail-closed)."
    grep -Eq '"name"[[:space:]]*:[[:space:]]*"SHA256SUMS"' "$api_json" \
        || nvm_channel_fail "Stable release $tag does not provide SHA256SUMS. Refusing to fall back to main (fail-closed)."

    nvm_channel_info "Downloading Nginx VHost Manager $tag from GitHub (stable channel)..."
    curl --fail --silent --show-error --location \
        "$repository/releases/download/$tag/$asset" -o "$archive" \
        || nvm_channel_fail "Could not download the stable release asset $asset. Refusing to fall back to main (fail-closed)."
    curl --fail --silent --show-error --location \
        "$repository/releases/download/$tag/SHA256SUMS" -o "$staging/SHA256SUMS" \
        || nvm_channel_fail "Could not download SHA256SUMS for stable release $tag. Refusing to install an unverified archive (fail-closed)."

    matches="$(awk -v f="$asset" '$2 == f || $2 == "*" f {print $1}' "$staging/SHA256SUMS")"
    [[ "$(printf '%s\n' "$matches" | grep -c .)" == "1" && "$matches" =~ ^[0-9a-fA-F]{64}$ ]] \
        || nvm_channel_fail "SHA256SUMS for stable release $tag has no unique valid entry for $asset. Refusing to install an unverified archive (fail-closed)."
    expected="$(printf '%s' "$matches" | tr '[:upper:]' '[:lower:]')"
    actual="$(nvm_channel_sha256_of_file "$archive")"
    [[ "$actual" == "$expected" ]] \
        || nvm_channel_fail "SHA256 mismatch for $asset (expected $expected, got $actual). Refusing to install a corrupted or tampered archive."
    nvm_channel_success "SHA256 verified for $asset."

    nvm_channel_validate_archive "$archive"
    NVM_RELEASE_RESOLVED_VERSION="$version"
    NVM_RELEASE_RESOLVED_TAG="$tag"
}

nvm_channel_verify_source_version() {
    local source_root="$1" found=""
    [[ -f "$source_root/VERSION" ]] && found="$(tr -d '[:space:]' < "$source_root/VERSION")"
    [[ "$found" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || nvm_channel_fail "Downloaded source contains no valid VERSION (found: '${found:-none}'). Refusing to continue (fail-closed)."
    if [[ "$NVM_RELEASE_CHANNEL" == "stable" && "$found" != "$NVM_RELEASE_RESOLVED_VERSION" ]]; then
        nvm_channel_fail "Downloaded stable release contains version $found, expected $NVM_RELEASE_RESOLVED_VERSION. Refusing to continue (fail-closed)."
    fi
    NVM_RELEASE_RESOLVED_VERSION="$found"
}

# nvm_channel_clone_root_in DIR: top level of the git clone
# containing DIR, only when that tree is this project and has an
# origin remote to pull through. Prints nothing otherwise.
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
    nvm_channel_info "Updating local clone $root through its origin (dev channel)..."
    nvm_channel_pull_clone "$root" \
        || nvm_channel_fail "git pull in $root failed (deploy key, network or local changes). Aborting, nothing installed."
    NVM_RELEASE_RESOLVED_COMMIT="$(git -c safe.directory="$root" -C "$root" rev-parse HEAD 2>/dev/null || true)"
    [[ "$NVM_RELEASE_RESOLVED_COMMIT" =~ ^[0-9a-f]{40}$ ]] \
        || nvm_channel_fail "Could not resolve the clone commit in $root (fail-closed)."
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
    tar -xzf "$archive" --strip-components=1 -C "$staging/source" \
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
        && -f "$script_dir/bootstrap/release-channel.sh" ]]; then
        printf '%s' "$script_dir"
    fi
}
