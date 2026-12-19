#!/usr/bin/env bash
set -Eeuo pipefail
# Env validation, download hardening and private unique backups keep
# operator input from becoming code or leaking secrets.
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# Invalid environment paths/owners are refused when config loads.
if WEB_ROOT_BASE='/var/www; rm -rf /' APP_ROOT="$ROOT_DIR" \
        bash -c 'source "$1/src/core/config.sh"' _ "$ROOT_DIR" 2>/dev/null; then
    fail "config accepted injected WEB_ROOT_BASE"
fi
if WEB_OWNER='www-data;evil' APP_ROOT="$ROOT_DIR" \
        bash -c 'source "$1/src/core/config.sh"' _ "$ROOT_DIR" 2>/dev/null; then
    fail "config accepted injected WEB_OWNER"
fi
WEB_ROOT_BASE=/tmp/www APP_ROOT="$ROOT_DIR" \
    bash -c 'source "$1/src/core/config.sh"' _ "$ROOT_DIR" \
    || fail "config refused valid environment"

# Every download is https-only with timeouts and a size limit.
while IFS= read -r line; do
    case "$line" in
        *"--proto '=https'"*"--connect-timeout"*"--max-time"*) ;;
        *) fail "unhardened curl invocation: $line" ;;
    esac
done < <(grep -h 'curl --fail' "$ROOT_DIR/bootstrap.sh" \
    "$ROOT_DIR/bootstrap/release-fetch.sh")
grep -q -- '--max-filesize' "$ROOT_DIR/bootstrap/release-fetch.sh" \
    || fail "release downloads have no size limit"

# Update backups are unique, private and pruned; rollback restores
# config/logrotate state.
grep -q 'mktemp -d "$INSTALL_DIR/backup/' "$ROOT_DIR/update.sh" \
    || fail "update backup dir is not unique"
grep -q 'chmod 0600 "$BACKUP_DIR/install.tar.gz"' "$ROOT_DIR/update.sh" \
    || fail "update backup tarball is not private"
grep -q 'tail -n +6' "$ROOT_DIR/update.sh" \
    || fail "update backups are not pruned"
grep -q 'logrotate-rule' "$ROOT_DIR/update.sh" \
    || fail "rollback does not restore the logrotate rule"
printf 'audit phase 4 tests passed\n'
