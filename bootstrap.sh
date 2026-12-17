#!/usr/bin/env bash
set -Eeuo pipefail

# Nginx VHost Manager bootstrap: the single entry point for online
# installation. Channel logic lives exactly here (via
# bootstrap/release-channel.sh); install.sh, update.sh and migrate.sh
# are local-tree-only and refuse to run piped on their own.
#
# Usage:
#   bash bootstrap.sh install|update|migrate [--channel stable|dev]
#                     [--version vX.Y.Z] [mode options]
#   curl -fsSL .../main/bootstrap.sh | sudo bash -s -- install
#
#   default / --channel stable
#       Latest stable GitHub Release, SHA256-verified, fail-closed
#       when no release/asset/checksum can be verified. There is no
#       silent fallback to main.
#   --version vX.Y.Z
#       Exactly that stable GitHub Release (pin or rollback).
#   --channel dev
#       Main from a local git clone, pulled through its origin
#       (deploy key / SSH alias); no archive download, warned.
#   local checkout without a selection
#       Uses that checkout and downloads nothing.
#   migrate
#       Local-checkout only; never downloads, no channel selection.
#
# The channel/version selection is consumed here and never forwarded
# to the mode script, so there is no recursion. The verified source
# tree and its channel metadata are passed via NVM_BOOTSTRAP_* env.
# Repository slug: NVM_REPO wins, else the local clone's origin,
# else maralexofficial/nginx-vhost-generator.

fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
usage() {
    printf 'Usage: bash bootstrap.sh install|update|migrate [--channel stable|dev] [--version vX.Y.Z] [mode options]\n'
    printf '  install           Install the latest stable release (default).\n'
    printf '  update            Update to the latest stable release (default).\n'
    printf '  migrate           Migrate a local checkout (local-only, no download).\n'
    printf '  --channel stable  Latest stable GitHub Release, SHA256-verified.\n'
    printf '  --channel dev     Mutable main branch (development only, warned).\n'
    printf '  --version vX.Y.Z  Exactly this stable release (pin/rollback).\n'
    printf 'Environment: NVM_CHANNEL, NVM_VERSION, NVM_REPO, NVM_BOOTSTRAP_REF.\n'
    printf 'Running from a local clone without a selection uses that clone.\n'
}

mode="${1:-}"
case "$mode" in
    install|update|migrate) shift ;;
    -h|--help|'') usage; [[ -n "$mode" ]] && exit 0 || exit 2 ;;
    *) usage >&2; fail "Unknown mode: $mode (expected install, update or migrate)." ;;
esac

# Load the channel core: from the local tree next to this script when
# there is one, otherwise download its three modules and source them
# only after SHA256 verification against the hashes embedded below
# (fail-closed). Whenever a bootstrap/release-*.sh file changes,
# update its hash here.
NVM_RELEASE_CHANNEL_SHA256="389d37d3786c332c886d98643120ccb10ad6b99eae0eea6ca9d10db403cfb804"
NVM_RELEASE_FETCH_SHA256="9c8fc5659fcfc26f2bda24f100e95cf813648ec08b8a895f13a602ba349a4e9e"
NVM_RELEASE_DEV_CLONE_SHA256="a6c4b3b4f712c86c83a9cbbba7699a12016f2ca31f7308be2a7bba4f69a180f8"
nvm_script="${BASH_SOURCE[0]:-}"
nvm_dir=""
[[ -n "$nvm_script" && -f "$nvm_script" ]] \
    && nvm_dir="$(cd -- "$(dirname -- "$nvm_script")" && pwd -P)"
nvm_repo="${NVM_REPO:-}"
if [[ -z "$nvm_repo" ]]; then
    for nvm_probe in "$nvm_dir" "$PWD"; do
        [[ -n "$nvm_probe" && -d "$nvm_probe" ]] || continue
        nvm_origin="$(git -C "$nvm_probe" remote get-url origin 2>/dev/null || true)"
        nvm_repo="$(printf '%s' "$nvm_origin" | sed -E 's#/$##; s#\.git$##; s#/$##; s#^(https?|git)://github\.com/##; s#^ssh://[^/]+/##; s#^([^/@:]+@)?[^/:]+:##')"
        [[ "$nvm_repo" =~ ^[A-Za-z0-9_.-]+/nginx-vhost-generator$ ]] && break
        nvm_repo=""
    done
fi
nvm_repo="${nvm_repo:-maralexofficial/nginx-vhost-generator}"
if [[ -n "$nvm_dir" && -f "$nvm_dir/bootstrap/release-channel.sh" \
    && ! -L "$nvm_dir/bootstrap/release-channel.sh" \
    && -f "$nvm_dir/bootstrap/release-fetch.sh" \
    && ! -L "$nvm_dir/bootstrap/release-fetch.sh" \
    && -f "$nvm_dir/bootstrap/release-dev-clone.sh" \
    && ! -L "$nvm_dir/bootstrap/release-dev-clone.sh" ]]; then
    # shellcheck disable=SC1091
    source "$nvm_dir/bootstrap/release-channel.sh"
else
    nvm_tmp="$(mktemp -d)"
    trap 'rm -rf -- "$nvm_tmp"' EXIT
    for nvm_module in release-channel release-fetch release-dev-clone; do
        case "$nvm_module" in
            release-channel) nvm_expected="$NVM_RELEASE_CHANNEL_SHA256" ;;
            release-fetch) nvm_expected="$NVM_RELEASE_FETCH_SHA256" ;;
            release-dev-clone) nvm_expected="$NVM_RELEASE_DEV_CLONE_SHA256" ;;
        esac
        curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --connect-timeout 15 --max-time 60 --max-filesize 1048576 \
            "https://raw.githubusercontent.com/${nvm_repo}/${NVM_BOOTSTRAP_REF:-main}/bootstrap/${nvm_module}.sh" \
            -o "$nvm_tmp/${nvm_module}.sh" \
            && [[ "$(sha256sum "$nvm_tmp/${nvm_module}.sh" 2>/dev/null | awk '{print $1}')" == "$nvm_expected" ]] \
            || fail "Could not load verified bootstrap/${nvm_module}.sh (fail-closed)."
    done
    # shellcheck disable=SC1090
    source "$nvm_tmp/release-channel.sh"
fi

nvm_channel_init "$nvm_dir"
nvm_channel_parse_args "$@"
remaining=("${NVM_CHANNEL_REMAINING_ARGS[@]}")
for arg in "${remaining[@]}"; do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
    esac
done
nvm_channel_normalize

# Local tree next to bootstrap.sh, unless it is the installed tree
# itself (update from /opt must download, never update from itself).
local_root=""
if [[ -n "$nvm_dir" && -f "$nvm_dir/$mode.sh" \
    && -f "$nvm_dir/bin/nginx-vhost-generator" \
    && ! -f "$nvm_dir/.nvm-install" ]]; then
    local_root="$nvm_dir"
fi

if [[ "$mode" == migrate ]]; then
    if nvm_channel_selection_is_explicit; then
        fail "migrate is local-checkout only and takes no channel/version selection. Run: bash bootstrap.sh migrate [SOURCE_DIR]"
    fi
    [[ -n "$local_root" ]] || fail "migrate needs a local checkout. Clone the repository, then run: bash bootstrap.sh migrate"
    exec bash "$local_root/migrate.sh" "${remaining[@]}"
fi

staging=""
cleanup() { [[ -n "$staging" ]] && rm -rf -- "$staging"; }
trap cleanup EXIT

if ! nvm_channel_selection_is_explicit && [[ -n "$local_root" ]]; then
    source_root="$local_root"
    channel="local"; version=""; tag=""; ref=""
    commit="$(git -c safe.directory='*' -C "$source_root" rev-parse HEAD 2>/dev/null || true)"
    printf '[INFO] Using local source tree: %s (development checkout; use --channel stable or --version vX.Y.Z to download a release instead).\n' "$source_root"
else
    staging="$(mktemp -d)"
    nvm_channel_fetch_source "$staging"
    source_root="$NVM_RELEASE_SOURCE_ROOT"
    channel="$NVM_RELEASE_CHANNEL"
    version="$NVM_RELEASE_RESOLVED_VERSION"
    tag="$NVM_RELEASE_RESOLVED_TAG"
    ref=""
    [[ "$channel" == dev ]] && ref="$NVM_RELEASE_REF"
    commit="$NVM_RELEASE_RESOLVED_COMMIT"
fi

# Selection consumed: never forward channel options or env, so the
# mode script cannot re-enter channel logic (no recursion).
unset NVM_CHANNEL NVM_VERSION NVM_REF
NVM_BOOTSTRAP_SOURCE_ROOT="$source_root" \
NVM_BOOTSTRAP_CHANNEL="$channel" \
NVM_BOOTSTRAP_VERSION="$version" \
NVM_BOOTSTRAP_TAG="$tag" \
NVM_BOOTSTRAP_REF="$ref" \
NVM_BOOTSTRAP_COMMIT="$commit" \
    bash "$source_root/$mode.sh" "${remaining[@]}"
