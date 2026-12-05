#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../src/core/helpers.sh
source "${ROOT_DIR}/src/core/helpers.sh"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

[[ "$(trim_whitespace '  nginx  ')" == "nginx" ]] || fail "trim_whitespace should remove surrounding spaces"
command_exists bash || fail "command_exists should find bash"
! command_exists command-that-does-not-exist-xyz || fail "command_exists should reject missing commands"

printf '%s\n' "All helper tests passed."
