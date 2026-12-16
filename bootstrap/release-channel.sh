#!/usr/bin/env bash
# Shared release-channel selection for bootstrap.sh: decides which
# source tree an installer or updater may use, without ever silently
# falling back to the mutable main branch.
#
#   default / --channel stable   latest stable GitHub Release
#   --version vX.Y.Z             exactly that stable release
#   --channel dev                main from a local git clone only
#   NVM_REF=<ref>                legacy dev/test hook (dev only)
#
# Fetching lives in the sibling modules sourced at the end of this
# file: release-fetch.sh (stable download, SHA256 + archive-safety +
# payload-VERSION verification, fail-closed) and release-dev-clone.sh
# (dev clone pull, fetch dispatch, local-source detection). Slug:
# NVM_REPO wins, else clone origin, else the documented default.
# Whenever any of the three files changes, update its SHA256 in
# bootstrap.sh.
#
# Interface: nvm_channel_init, nvm_channel_parse_args (unknown args
# land in NVM_CHANNEL_REMAINING_ARGS), nvm_channel_normalize,
# nvm_channel_selection_is_explicit, nvm_channel_local_source_root
# and nvm_channel_fetch_source (sets NVM_RELEASE_SOURCE_ROOT and
# NVM_RELEASE_RESOLVED_VERSION/TAG).

# Channel state, consumed by the sourcing entrypoint.
# shellcheck disable=SC2034
NVM_RELEASE_CHANNEL="" NVM_RELEASE_VERSION_PIN="" NVM_RELEASE_REF="main" \
    NVM_RELEASE_REPO="maralexofficial/nginx-vhost-generator" \
    NVM_RELEASE_CHANNEL_EXPLICIT=false NVM_RELEASE_VERSION_EXPLICIT=false \
    NVM_RELEASE_REF_EXPLICIT=false NVM_RELEASE_RESOLVED_VERSION="" \
    NVM_RELEASE_RESOLVED_TAG="" NVM_RELEASE_SOURCE_ROOT="" \
    NVM_RELEASE_RESOLVED_COMMIT="" NVM_CHANNEL_START_DIR="" \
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

# Load the fetch modules from next to this file (bootstrap.sh
# SHA256-verifies all three before sourcing); missing/symlinked
# siblings fail closed.
nvm_channel_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
for nvm_channel_module in release-fetch.sh release-dev-clone.sh; do
    if [[ ! -f "$nvm_channel_dir/$nvm_channel_module" \
        || -L "$nvm_channel_dir/$nvm_channel_module" ]]; then
        nvm_channel_fail "Missing bootstrap/$nvm_channel_module (fail-closed)."
    fi
    # shellcheck disable=SC1090
    source "$nvm_channel_dir/$nvm_channel_module"
done
unset nvm_channel_dir nvm_channel_module
