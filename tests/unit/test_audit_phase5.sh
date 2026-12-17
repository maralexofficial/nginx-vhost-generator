#!/usr/bin/env bash
set -Eeuo pipefail
# Deep-audit phase 5: release assets, CI coverage, changelog gate,
# help/docs accuracy. Workflow files are prepared locally for the
# maintainer upload (snapshot pushes cannot write them).
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

for asset in bootstrap.sh install.sh update.sh; do
    grep -q "dist/$asset" "$ROOT_DIR/.github/workflows/release.yml" \
        || fail "release workflow does not upload $asset"
done
for wf in ci.yml release.yml; do
    grep -q 'bash -n bootstrap.sh' "$ROOT_DIR/.github/workflows/$wf" \
        || fail "$wf does not syntax-check bootstrap.sh"
    grep -q 'shellcheck .*bootstrap.sh' "$ROOT_DIR/.github/workflows/$wf" \
        || fail "$wf does not shellcheck bootstrap.sh"
done
grep -q 'for test in tests/unit/test_\*.sh' "$ROOT_DIR/.github/workflows/ci.yml" \
    || fail "CI does not run all unit suites"
grep -q 'for test in tests/integration/test_\*.sh' "$ROOT_DIR/.github/workflows/ci.yml" \
    || fail "CI does not run all integration suites"

bash "$ROOT_DIR/scripts/build-release.sh" --check-only --tag v0.4.0 >/dev/null \
    || fail "release check failed with cut changelog"
if grep -q 'fail above 700' "$ROOT_DIR/CHANGELOG.md"; then
    fail "stale guard thresholds in CHANGELOG"
fi

help="$(APP_ROOT="$ROOT_DIR" bash -c \
    'source "$1/src/core/config.sh"; source "$1/src/core/help.sh"; app_print_help' \
    _ "$ROOT_DIR")"
for flag in --proxy-cache --no-error-pages --no-error-root \
        --no-error-snippet --logrotate-compress; do
    printf '%s\n' "$help" | grep -q -- "$flag" || fail "help misses $flag"
done
if printf '%s\n' "$help" | grep -qF '\n'; then
    fail "help prints a literal backslash-n"
fi

if grep -q 'created disabled; enable' "$ROOT_DIR/README.md"; then
    fail "README still claims VHosts are created disabled"
fi
grep -q 'NVM_LOCK_FILE' "$ROOT_DIR/docs/OPTIONS.md" \
    || fail "environment variables undocumented"
printf 'audit phase 5 tests passed\n'
