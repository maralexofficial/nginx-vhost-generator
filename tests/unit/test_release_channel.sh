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

# --- Parsing, environment precedence and conflicts -------------------

init_case
nvm_channel_parse_args --allow-downgrade
nvm_channel_normalize
assert_eq "$NVM_RELEASE_CHANNEL" stable 'default channel is stable'
if nvm_channel_selection_is_explicit; then
    fail 'default selection must not count as explicit'
fi
assert_eq "${NVM_CHANNEL_REMAINING_ARGS[*]}" '--allow-downgrade' \
    'unknown arguments are passed through'

reset_case
export NVM_CHANNEL=dev NVM_VERSION=v0.3.1
nvm_channel_init
nvm_channel_parse_args --channel stable --version v0.4.0
nvm_channel_normalize
assert_eq "$NVM_RELEASE_CHANNEL" stable 'CLI channel wins over env'
assert_eq "$NVM_RELEASE_VERSION_PIN" 0.4.0 'CLI version wins over env'

reset_case
export NVM_REF=feature/test
nvm_channel_init
nvm_channel_normalize
assert_eq "$NVM_RELEASE_CHANNEL" dev 'NVM_REF selects the dev channel'
assert_eq "$NVM_RELEASE_REF" feature/test 'NVM_REF value is kept'

expect_normalize_fail() {
    local label="$1"
    shift
    if ( reset_case; eval "$1"; nvm_channel_init; shift; nvm_channel_parse_args "$@"; nvm_channel_normalize ) \
        >"$TEST_ROOT/normalize.out" 2>"$TEST_ROOT/normalize.err"; then
        fail "$label should be refused"
    fi
}
expect_normalize_fail 'invalid channel' ':' --channel nightly
expect_normalize_fail 'invalid version' ':' --version v0.4
expect_normalize_fail 'version with dev channel' ':' --channel dev --version v0.4.0
expect_normalize_fail 'ref with stable channel' 'export NVM_REF=main' --channel stable
expect_normalize_fail 'invalid repo' 'export NVM_REPO=not-a-repo'
expect_normalize_fail 'invalid ref' 'export NVM_REF=../main'
if ( init_case; nvm_channel_parse_args --channel ) >/dev/null 2>&1; then
    fail '--channel without a value should be refused'
fi
if ( init_case; nvm_channel_parse_args --version= ) >/dev/null 2>&1; then
    fail 'empty --version= should be refused'
fi
if ( init_case; nvm_channel_parse_args --channel= ) >/dev/null 2>&1; then
    fail 'empty --channel= should be refused'
fi

# --- Repository slug derivation from the clone origin ----------------

slug_case() {
    local origin="$1" expected="$2" label="$3"
    reset_case
    MOCK_GIT_ORIGIN="$origin"
    MOCK_GIT_EXIT=0
    nvm_channel_init "$TEST_ROOT"
    assert_eq "$NVM_RELEASE_REPO" "$expected" "$label"
}
slug_case 'https://github.com/somefork/nginx-vhost-generator' \
    'somefork/nginx-vhost-generator' 'https origin slug is derived'
slug_case 'https://github.com/somefork/nginx-vhost-generator.git' \
    'somefork/nginx-vhost-generator' 'https origin with .git suffix'
slug_case 'git@github.com:somefork/nginx-vhost-generator.git' \
    'somefork/nginx-vhost-generator' 'scp-style ssh origin slug is derived'
slug_case 'git@github-maralex:somefork/nginx-vhost-generator.git' \
    'somefork/nginx-vhost-generator' 'ssh alias host origin slug is derived'
slug_case 'ssh://git@github.com-maralex/somefork/nginx-vhost-generator.git' \
    'somefork/nginx-vhost-generator' 'ssh:// alias host origin slug is derived'
slug_case 'https://github.com/somefork/other-project.git' \
    'maralexofficial/nginx-vhost-generator' \
    'unrelated repository origin falls back to the default'
slug_case 'https://example.com/somefork/nginx-vhost-generator.git' \
    'maralexofficial/nginx-vhost-generator' \
    'non-GitHub https origin falls back to the default'
slug_case 'not a url' \
    'maralexofficial/nginx-vhost-generator' \
    'unparseable origin falls back to the default'

# Explicit NVM_REPO always wins over the clone origin.
reset_case
export NVM_REPO='explicit-owner/nginx-vhost-generator'
MOCK_GIT_ORIGIN='git@github.com:somefork/nginx-vhost-generator.git'
MOCK_GIT_EXIT=0
nvm_channel_init "$TEST_ROOT"
assert_eq "$NVM_RELEASE_REPO" 'explicit-owner/nginx-vhost-generator' \
    'explicit NVM_REPO wins over the clone origin'

# No clone / no origin: documented default.
reset_case
nvm_channel_init "$TEST_ROOT"
assert_eq "$NVM_RELEASE_REPO" 'maralexofficial/nginx-vhost-generator' \
    'no clone falls back to the documented default'

# --- Local source detection ------------------------------------------

local_tree="$TEST_ROOT/local-tree"
mkdir -p "$local_tree/bin" "$local_tree/bootstrap"
for f in bin/nginx-vhost-generator .env.example VERSION install.sh \
    update.sh migrate.sh uninstall.sh bootstrap/release-channel.sh \
    bootstrap/release-fetch.sh bootstrap/release-dev-clone.sh; do
    printf 'fixture\n' > "$local_tree/$f"
done
init_case
nvm_channel_normalize
assert_eq "$(nvm_channel_local_source_root "$local_tree/install.sh")" \
    "$local_tree" 'local checkout is detected without a selection'
assert_eq "$(nvm_channel_local_source_root "$local_tree/update.sh" "$local_tree")" \
    '' 'installed tree never counts as its own update source'
assert_eq "$(nvm_channel_local_source_root '')" '' \
    'piped entrypoint has no local source'
init_case
nvm_channel_parse_args --channel stable
nvm_channel_normalize
assert_eq "$(nvm_channel_local_source_root "$local_tree/install.sh")" '' \
    'explicit stable selection overrides the local checkout'

# --- Stable latest and pinned downloads ------------------------------

asset_040="$TEST_ROOT/nginx-vhost-generator-0.4.0.tar.gz"
make_payload 0.4.0 "$asset_040"
MOCK_ASSET_FILE="$asset_040"
write_api v0.4.0 nginx-vhost-generator-0.4.0.tar.gz
write_sums "$asset_040" nginx-vhost-generator-0.4.0.tar.gz
fetch_case "$TEST_ROOT/staging-latest"
assert_eq "$NVM_RELEASE_RESOLVED_VERSION" 0.4.0 'latest stable version resolves'
assert_eq "$NVM_RELEASE_RESOLVED_TAG" v0.4.0 'latest stable tag resolves'
assert_eq "$(<"$NVM_RELEASE_SOURCE_ROOT/VERSION")" 0.4.0 \
    'latest stable payload is extracted'
assert_contains "$MOCK_CURL_LOG" '/releases/latest' 'latest API endpoint is used'
assert_not_contains "$MOCK_CURL_LOG" '/archive/' 'stable never downloads a branch archive'

asset_031="$TEST_ROOT/nginx-vhost-generator-0.3.1.tar.gz"
make_payload 0.3.1 "$asset_031"
MOCK_ASSET_FILE="$asset_031"
write_api v0.3.1 nginx-vhost-generator-0.3.1.tar.gz
write_sums "$asset_031" nginx-vhost-generator-0.3.1.tar.gz
fetch_case "$TEST_ROOT/staging-pinned" --version v0.3.1
assert_eq "$NVM_RELEASE_RESOLVED_VERSION" 0.3.1 'pinned stable version resolves'
assert_contains "$MOCK_CURL_LOG" '/releases/tags/v0.3.1' 'pinned API endpoint is used'

# --- Dev channel: local clone only, no archive -------------------------

# Without a local clone the dev channel fails closed and never
# downloads a branch archive.
if ( fetch_case "$TEST_ROOT/staging-dev" --channel dev ) \
    >"$TEST_ROOT/dev.out" 2>"$TEST_ROOT/dev.err"; then
    fail 'dev without a local clone must fail closed'
fi
assert_contains "$TEST_ROOT/dev.err" 'Dev channel' 'dev warns visibly'
assert_contains "$TEST_ROOT/dev.err" 'local git clone' 'dev explains clone requirement'
assert_not_contains "$MOCK_CURL_LOG" '/archive/' 'dev never downloads a branch archive'

# --- Fail-closed stable cases ------------------------------------------

MOCK_ASSET_FILE="$asset_040"
write_api v0.4.0 nginx-vhost-generator-0.4.0.tar.gz
write_sums "$asset_040" nginx-vhost-generator-0.4.0.tar.gz
MOCK_API_EXIT=22
expect_fetch_fail 'no stable release / API failure' "$TEST_ROOT/staging-no-release"
MOCK_API_EXIT=0

write_api v0.4.0 other.tar.gz
expect_fetch_fail 'missing release asset' "$TEST_ROOT/staging-missing-asset"

write_api v0.4.0 nginx-vhost-generator-0.4.0.tar.gz OTHER-SUMS
expect_fetch_fail 'missing SHA256SUMS asset' "$TEST_ROOT/staging-missing-sums"

write_api v0.4.0 nginx-vhost-generator-0.4.0.tar.gz SHA256SUMS true false
expect_fetch_fail 'draft release' "$TEST_ROOT/staging-draft"

write_api v0.4.0 nginx-vhost-generator-0.4.0.tar.gz SHA256SUMS false true
expect_fetch_fail 'prerelease' "$TEST_ROOT/staging-prerelease"

write_api release-0.4.0 nginx-vhost-generator-0.4.0.tar.gz
expect_fetch_fail 'invalid release tag' "$TEST_ROOT/staging-bad-tag"

write_api v0.4.0 nginx-vhost-generator-0.4.0.tar.gz
write_sums "$asset_040" nginx-vhost-generator-0.4.0.tar.gz duplicate
expect_fetch_fail 'duplicate checksum entry' "$TEST_ROOT/staging-duplicate-sums"

write_sums "$asset_040" nginx-vhost-generator-0.4.0.tar.gz invalid
expect_fetch_fail 'invalid checksum entry' "$TEST_ROOT/staging-invalid-sums"

write_sums "$asset_040" nginx-vhost-generator-0.4.0.tar.gz mismatch
expect_fetch_fail 'checksum mismatch' "$TEST_ROOT/staging-mismatch"
[[ ! -e "$TEST_ROOT/staging-mismatch/source/VERSION" ]] \
    || fail 'checksum mismatch must not extract the payload'

wrong_version_asset="$TEST_ROOT/wrong-version.tar.gz"
make_payload 0.4.1 "$wrong_version_asset" nginx-vhost-generator-0.4.0
MOCK_ASSET_FILE="$wrong_version_asset"
write_api v0.4.0 nginx-vhost-generator-0.4.0.tar.gz
write_sums "$wrong_version_asset" nginx-vhost-generator-0.4.0.tar.gz
expect_fetch_fail 'payload VERSION mismatch' "$TEST_ROOT/staging-wrong-version"

unsafe_asset="$TEST_ROOT/unsafe.tar.gz"
python3 - "$unsafe_asset" <<'PY'
import io
import sys
import tarfile

with tarfile.open(sys.argv[1], "w:gz") as tar:
    data = b"0.4.0\n"
    info = tarfile.TarInfo("nginx-vhost-generator-0.4.0/VERSION")
    info.size = len(data)
    tar.addfile(info, io.BytesIO(data))
    link = tarfile.TarInfo("nginx-vhost-generator-0.4.0/evil-link")
    link.type = tarfile.SYMTYPE
    link.linkname = "/etc/passwd"
    tar.addfile(link)
PY
MOCK_ASSET_FILE="$unsafe_asset"
write_api v0.4.0 nginx-vhost-generator-0.4.0.tar.gz
write_sums "$unsafe_asset" nginx-vhost-generator-0.4.0.tar.gz
expect_fetch_fail 'unsafe archive entry' "$TEST_ROOT/staging-unsafe"
[[ ! -e "$TEST_ROOT/staging-unsafe/source/VERSION" ]] \
    || fail 'unsafe archive must not be extracted'

printf '%s\n' 'Release channel unit tests passed.'
