#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
ASSET="nginx-vhost-generator-$VERSION.tar.gz"
TOP_DIR="nginx-vhost-generator-$VERSION"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
assert_contains() {
    printf '%s\n' "$1" | grep -Fq -- "$2" || fail "expected output to contain: $2"
}
assert_not_contains() {
    if printf '%s\n' "$1" | grep -Fq -- "$2"; then
        fail "expected output not to contain: $2"
    fi
}

# Check-only accepts the matching tag and rejects a wrong one.
bash "$ROOT_DIR/scripts/build-release.sh" --check-only --tag "v$VERSION" >/dev/null
if bash "$ROOT_DIR/scripts/build-release.sh" --check-only --tag v9.9.9 >/dev/null 2>&1; then
    fail "mismatched release tag was accepted"
fi

# Two builds from the same tree and epoch are byte-identical, even
# after touching a source file in between.
SOURCE_DATE_EPOCH=1765756800 bash "$ROOT_DIR/scripts/build-release.sh" \
    --tag "v$VERSION" --output-dir "$TEST_ROOT/dist1" >/dev/null
touch "$ROOT_DIR/README.md"
SOURCE_DATE_EPOCH=1765756800 bash "$ROOT_DIR/scripts/build-release.sh" \
    --tag "v$VERSION" --output-dir "$TEST_ROOT/dist2" >/dev/null
cmp "$TEST_ROOT/dist1/$ASSET" "$TEST_ROOT/dist2/$ASSET" \
    || fail "release artifact is not reproducible"
(cd "$TEST_ROOT/dist1" && sha256sum --check SHA256SUMS >/dev/null) \
    || fail "SHA256SUMS does not verify"
[[ "$(wc -l < "$TEST_ROOT/dist1/SHA256SUMS")" -eq 6 ]] \
    || fail "SHA256SUMS must cover tarball + all five entrypoint scripts"
for asset_script in bootstrap.sh install.sh update.sh uninstall.sh migrate.sh; do
    [[ -x "$TEST_ROOT/dist1/$asset_script" ]] || fail "release asset missing/not executable: $asset_script"
done
[[ -s "$TEST_ROOT/dist1/RELEASE-NOTES.md" ]] \
    || fail "RELEASE-NOTES.md is empty"

listing="$(tar -tzf "$TEST_ROOT/dist1/$ASSET")"
[[ -z "$(printf '%s\n' "$listing" | sort | uniq -d)" ]] \
    || fail "release artifact contains duplicate entries"
for required in VERSION install.sh update.sh migrate.sh uninstall.sh \
    bin/nginx-vhost-generator bootstrap/release-channel.sh \
    bootstrap/release-fetch.sh bootstrap/release-dev-clone.sh \
    bootstrap/installer-common.sh docs/RELEASING.md; do
    assert_contains "$listing" "$TOP_DIR/$required"
done
for forbidden in /tests/ /.github/ /REPORT.md /scripts/guard.py /guard.json; do
    assert_not_contains "$listing" "$forbidden"
done
if printf '%s\n' "$listing" | grep -Eq '/\.env$'; then
    fail "release artifact contains a local .env"
fi

verbose="$(tar -tvzf "$TEST_ROOT/dist1/$ASSET")"
if printf '%s\n' "$verbose" | awk '$1 ~ /[st]/ { found=1 } END { exit !found }'; then
    fail "release artifact contains setuid/setgid/sticky modes"
fi
for entrypoint in install.sh update.sh migrate.sh uninstall.sh \
    bin/nginx-vhost-generator bootstrap/release-channel.sh \
    bootstrap/release-fetch.sh bootstrap/release-dev-clone.sh \
    bootstrap/installer-common.sh; do
    printf '%s\n' "$verbose" | grep -E "^-rwxr-xr-x .* $TOP_DIR/$entrypoint\$" >/dev/null \
        || fail "entrypoint is not 0755 in artifact: $entrypoint"
done

# The extracted payload runs: CLI reports the packaged version.
mkdir -p "$TEST_ROOT/extract"
tar -xzf "$TEST_ROOT/dist1/$ASSET" -C "$TEST_ROOT/extract"
output="$(bash "$TEST_ROOT/extract/$TOP_DIR/bin/nginx-vhost-generator" --version)"
assert_contains "$output" "$VERSION"

# A changelog without a section for VERSION fails closed.
mkdir -p "$TEST_ROOT/broken"
cp -a "$ROOT_DIR/.env.example" "$ROOT_DIR/LICENSE" "$ROOT_DIR/README.md" \
    "$ROOT_DIR/VERSION" "$ROOT_DIR/install.sh" "$ROOT_DIR/update.sh" \
    "$ROOT_DIR/migrate.sh" "$ROOT_DIR/uninstall.sh" "$TEST_ROOT/broken/"
cp -a "$ROOT_DIR/bin" "$ROOT_DIR/bootstrap" "$ROOT_DIR/docs" \
    "$ROOT_DIR/src" "$TEST_ROOT/broken/"
printf '# Changelog\n\n## [Unreleased]\n\n- Nothing yet.\n' \
    > "$TEST_ROOT/broken/CHANGELOG.md"
if NVM_RELEASE_SOURCE_ROOT="$TEST_ROOT/broken" \
    bash "$ROOT_DIR/scripts/build-release.sh" --check-only >/dev/null 2>&1; then
    fail "missing CHANGELOG section was accepted"
fi

printf 'Release build tests passed.\n'
