#!/usr/bin/env bash
set -Eeuo pipefail

# Release-channel core tests. GitHub is mocked through a curl shell
# function; no network is used. The important contract is fail-closed:
# a stable selection that cannot be resolved or verified must never
# fall back to the main branch archive.

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT

# shellcheck source=../../bootstrap/release-channel.sh
source "$ROOT_DIR/bootstrap/release-channel.sh"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

assert_eq() {
    [[ "$1" == "$2" ]] || fail "$3 (expected: $2, got: $1)"
}

assert_contains() {
    grep -Fq -- "$2" "$1" || fail "$3 (missing '$2' in $1)"
}

assert_not_contains() {
    if grep -Fq -- "$2" "$1"; then
        fail "$3 (unexpected '$2' in $1)"
    fi
}

MOCK_CURL_LOG="$TEST_ROOT/curl.log"
MOCK_API_JSON="$TEST_ROOT/release.json"
MOCK_ASSET_FILE=""
MOCK_SUMS_FILE="$TEST_ROOT/SHA256SUMS"
MOCK_DEV_ARCHIVE=""
MOCK_API_EXIT=0
export MOCK_CURL_LOG MOCK_API_JSON MOCK_ASSET_FILE MOCK_SUMS_FILE
export MOCK_DEV_ARCHIVE MOCK_API_EXIT

# Mock curl: records every URL and serves local fixtures by URL shape.
curl() {
    local output='' url=''
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -o) output="$2"; shift 2 ;;
            -H) shift 2 ;;
            --*) shift ;;
            *) url="$1"; shift ;;
        esac
    done
    printf '%s\n' "$url" >> "$MOCK_CURL_LOG"
    case "$url" in
        https://api.github.com/repos/*/releases/latest|https://api.github.com/repos/*/releases/tags/*)
            [[ "$MOCK_API_EXIT" == 0 ]] || return "$MOCK_API_EXIT"
            cp -- "$MOCK_API_JSON" "$output"
            ;;
        */releases/download/*/SHA256SUMS)
            cp -- "$MOCK_SUMS_FILE" "$output"
            ;;
        */releases/download/*/nginx-vhost-generator-*.tar.gz)
            cp -- "$MOCK_ASSET_FILE" "$output"
            ;;
        */archive/*.tar.gz)
            cp -- "$MOCK_DEV_ARCHIVE" "$output"
            ;;
        *)
            return 22
            ;;
    esac
}

# Mock git: only `remote get-url origin` is used by the slug
# derivation. Default is "no clone" so cases stay isolated from the
# real checkout the tests run in.
MOCK_GIT_ORIGIN=""
MOCK_GIT_EXIT=1
git() {
    [[ "$MOCK_GIT_EXIT" == 0 ]] || return "$MOCK_GIT_EXIT"
    printf '%s\n' "$MOCK_GIT_ORIGIN"
}

reset_case() {
    unset NVM_CHANNEL NVM_VERSION NVM_REF NVM_REPO
    MOCK_GIT_ORIGIN=""
    MOCK_GIT_EXIT=1
    : > "$MOCK_CURL_LOG"
}

init_case() {
    reset_case
    nvm_channel_init
}

fetch_case() {
    local staging="$1"
    shift
    reset_case
    nvm_channel_init
    nvm_channel_parse_args "$@"
    nvm_channel_normalize
    nvm_channel_fetch_source "$staging"
}

expect_fetch_fail() {
    local label="$1" staging="$2"
    shift 2
    if ( fetch_case "$staging" "$@" ) >"$TEST_ROOT/fetch.out" 2>"$TEST_ROOT/fetch.err"; then
        fail "$label should fail closed"
    fi
    assert_not_contains "$MOCK_CURL_LOG" '/archive/main.tar.gz' \
        "$label must not fall back to main"
}

make_payload() {
    local version="$1" output="$2" top="${3:-nginx-vhost-generator-$1}"
    local dir
    dir="$(mktemp -d "$TEST_ROOT/payload.XXXXXX")"
    mkdir -p "$dir/$top/bin"
    printf '%s\n' "$version" > "$dir/$top/VERSION"
    printf '#!/usr/bin/env bash\n' > "$dir/$top/bin/nginx-vhost-generator"
    tar -czf "$output" -C "$dir" "$top"
}

write_api() {
    local tag="$1" asset="$2" sums="${3:-SHA256SUMS}"
    local draft="${4:-false}" prerelease="${5:-false}"
    cat > "$MOCK_API_JSON" <<EOF
{
  "tag_name": "$tag",
  "draft": $draft,
  "prerelease": $prerelease,
  "assets": [
    {"name": "$asset"},
    {"name": "$sums"}
  ]
}
EOF
}

write_sums() {
    local asset_file="$1" asset_name="$2" mode="${3:-ok}" hash
    hash="$(sha256sum "$asset_file" | awk '{print $1}')"
    case "$mode" in
        ok) printf '%s  %s\n' "$hash" "$asset_name" > "$MOCK_SUMS_FILE" ;;
        duplicate)
            printf '%s  %s\n%s  %s\n' "$hash" "$asset_name" "$hash" "$asset_name" > "$MOCK_SUMS_FILE"
            ;;
        invalid) printf 'not-a-sha256  %s\n' "$asset_name" > "$MOCK_SUMS_FILE" ;;
        mismatch)
            printf '%064d  %s\n' 0 "$asset_name" > "$MOCK_SUMS_FILE"
            ;;
        *) fail "unknown sums mode: $mode" ;;
    esac
}


# Scenarios live in sourced fragments split by responsibility; the
# order is the original section order.
test_release_channel_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=release-channel-scenarios-parsing.sh
source "$test_release_channel_dir/release-channel-scenarios-parsing.sh"
# shellcheck source=release-channel-scenarios-downloads.sh
source "$test_release_channel_dir/release-channel-scenarios-downloads.sh"

printf '%s\n' 'Release channel unit tests passed.'
