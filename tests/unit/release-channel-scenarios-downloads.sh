#!/usr/bin/env bash
# Sourced scenario fragment; setup lives in the entry test.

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
