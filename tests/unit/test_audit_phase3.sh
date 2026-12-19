#!/usr/bin/env bash
set -Eeuo pipefail
# Copy/release allowlists and foreign install/link refusal keep stray
# or foreign files out of the installation and release.
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"; rm -f -- "$ROOT_DIR/src/token.txt"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
# shellcheck source=../../bootstrap/installer-common.sh
source "$ROOT_DIR/bootstrap/installer-common.sh"

# Copy is an allowlist: stray checkout files do not travel.
mkdir -p "$TEST_ROOT/install"
printf 'secret\n' > "$TEST_ROOT/stray-token.txt"
cp -a "$ROOT_DIR" "$TEST_ROOT/source" 2>/dev/null || true
rm -rf "$TEST_ROOT/source/.git"
printf 'secret\n' > "$TEST_ROOT/source/src/token.txt"
printf 'secret\n' > "$TEST_ROOT/source/stray.txt"
nvm_installer_copy_source "$TEST_ROOT/source" "$TEST_ROOT/install" \
    || fail "allowlist copy failed"
[[ ! -e "$TEST_ROOT/install/src/token.txt" ]] || fail "stray src file copied"
[[ ! -e "$TEST_ROOT/install/stray.txt" ]] || fail "stray root file copied"
[[ ! -e "$TEST_ROOT/install/tests" ]] || fail "tests copied"
[[ -f "$TEST_ROOT/install/bin/nginx-vhost-generator" ]] || fail "CLI not copied"

# Foreign non-empty install dir is refused; empty/managed pass.
mkdir -p "$TEST_ROOT/foreign"
printf 'x\n' > "$TEST_ROOT/foreign/file"
if (nvm_installer_refuse_foreign_install_dir "$TEST_ROOT/foreign") 2>/dev/null; then
    fail "foreign install dir accepted"
fi
mkdir -p "$TEST_ROOT/empty"
nvm_installer_refuse_foreign_install_dir "$TEST_ROOT/empty" \
    || fail "empty install dir refused"

# Foreign CLI file is not overwritten; our own link is replaced.
mkdir -p "$TEST_ROOT/bin"
printf 'foreign\n' > "$TEST_ROOT/bin/nginx-vhost-generator"
if (nvm_installer_install_links "$TEST_ROOT/install" "$TEST_ROOT/bin") 2>/dev/null; then
    fail "foreign CLI file overwritten"
fi
[[ "$(<"$TEST_ROOT/bin/nginx-vhost-generator")" == foreign ]] \
    || fail "foreign CLI file changed"
rm "$TEST_ROOT/bin/nginx-vhost-generator"
nvm_installer_install_links "$TEST_ROOT/install" "$TEST_ROOT/bin" \
    || fail "install links failed"
nvm_installer_install_links "$TEST_ROOT/install" "$TEST_ROOT/bin" \
    || fail "re-installing own links failed"

# Release build refuses a stray file kind in an allowlisted dir.
printf 'secret\n' > "$ROOT_DIR/src/token.txt"
if bash "$ROOT_DIR/scripts/build-release.sh" --check-only >/dev/null 2>&1; then
    fail "release check accepted src/token.txt"
fi
rm -f -- "$ROOT_DIR/src/token.txt"
printf 'audit phase 3 tests passed\n'
