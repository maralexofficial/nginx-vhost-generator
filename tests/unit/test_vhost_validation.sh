#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export APP_ROOT="$ROOT_DIR"
source "${ROOT_DIR}/src/core/bootstrap.sh"

assert_valid() {
    validate_domain "$1" || { printf 'Expected valid domain: %s\n' "$1" >&2; exit 1; }
}
assert_invalid() {
    ! validate_domain "$1" || { printf 'Expected invalid domain: %s\n' "$1" >&2; exit 1; }
}

assert_valid example.com
assert_valid sub.example.co.uk
assert_invalid localhost
assert_invalid -example.com
assert_invalid example..com
assert_invalid example.com/../../etc
assert_invalid 'example.com; touch /tmp/pwned'
printf '%s\n' 'All VHost validation tests passed.'
