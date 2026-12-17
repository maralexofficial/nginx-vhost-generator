#!/usr/bin/env bash

# Shared setup for unit tests that source the application bootstrap
# against an isolated sandbox: ROOT_DIR/APP_ROOT, TEST_ROOT (removed on
# exit), NGINX_SITES_AVAILABLE inside the sandbox, and fail().

unit_test_init() {
    ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
    export APP_ROOT="$ROOT_DIR"
    TEST_ROOT="$(mktemp -d)"
    trap 'rm -rf -- "$TEST_ROOT"' EXIT
    # Exported before sourcing so DEFAULT_NGINX_AVAILABLE picks it up.
    export NGINX_SITES_AVAILABLE="$TEST_ROOT"
    # shellcheck source=../../src/core/bootstrap.sh
    source "$ROOT_DIR/src/core/bootstrap.sh"
}

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
