#!/usr/bin/env bash
set -Eeuo pipefail
# Global lock, logrotate and archive validation keep concurrent or
# hostile inputs from corrupting the installation.
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
export APP_ROOT="$ROOT_DIR" WEB_ROOT_BASE="$TEST_ROOT/www"
export NGINX_SITES_AVAILABLE="$TEST_ROOT/available"
export NGINX_SITES_ENABLED="$TEST_ROOT/enabled"
export BACKUP_ROOT="$TEST_ROOT/backups"
export LOGROTATE_CONFIG="$TEST_ROOT/logrotate.d/nginx-vhosts"
export NVM_LOGROTATE_SETTINGS="$TEST_ROOT/etc/logrotate.conf"
export NVM_LOCK_FILE="$TEST_ROOT/run/nvm.lock" NVM_LOCK_TIMEOUT=1
mkdir -p "$WEB_ROOT_BASE" "$NGINX_SITES_AVAILABLE" "$NGINX_SITES_ENABLED"
# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# Lock contention: a second holder is refused after the timeout.
mkdir -p "$(dirname -- "$NVM_LOCK_FILE")"
flock "$NVM_LOCK_FILE" sleep 3 &
holder=$!
sleep 0.3
if acquire_global_lock 2>/dev/null; then
    kill "$holder" 2>/dev/null || true
    fail "global lock acquired while held by another process"
fi
wait "$holder" 2>/dev/null || true
acquire_global_lock || fail "global lock not acquired when free"
acquire_global_lock || fail "global lock not re-entrant in same process"

# Logrotate covers nested subdomains, uses configured owner/group,
# and backups never land in logrotate.d.
rule="$(logrotate_rule_content)"
printf '%s\n' "$rule" | grep -Fq 'subdomains/*/logs/*.log' \
    || fail "nested subdomain logs not covered"
printf '%s\n' "$rule" | grep -q '^    create 0640 www-data www-data$' \
    || fail "logrotate create owner/group not from configuration"
logrotate_write_rule || fail "write rule failed"
printf '%s\n' "$LOGROTATE_MANAGED_HEADER" 'old' > "$LOGROTATE_CONFIG"
logrotate_write_rule || fail "rewrite rule failed"
[[ -n "$(find "$BACKUP_ROOT" -name 'logrotate-rule-*' -print -quit)" ]] \
    || fail "logrotate backup missing outside logrotate.d"
[[ -z "$(find "$(dirname -- "$LOGROTATE_CONFIG")" -name '*.bak-*' -print -quit)" ]] \
    || fail "logrotate backup inside logrotate.d"

# Archive validation rejects FIFO and setuid entries.
nvm_channel_fail() { printf '%s\n' "$*" >&2; return 1; }
# shellcheck source=../../bootstrap/release-fetch.sh
source "$ROOT_DIR/bootstrap/release-fetch.sh"
mkdir -p "$TEST_ROOT/pkg/sub"
printf 'x\n' > "$TEST_ROOT/pkg/sub/file"
tar -czf "$TEST_ROOT/good.tar.gz" -C "$TEST_ROOT" pkg
nvm_channel_validate_archive "$TEST_ROOT/good.tar.gz" \
    || fail "clean archive refused"
mkfifo "$TEST_ROOT/pkg/fifo"
tar -czf "$TEST_ROOT/fifo.tar.gz" -C "$TEST_ROOT" pkg
if nvm_channel_validate_archive "$TEST_ROOT/fifo.tar.gz" 2>/dev/null; then
    fail "archive with FIFO accepted"
fi
rm "$TEST_ROOT/pkg/fifo"
chmod 4755 "$TEST_ROOT/pkg/sub/file"
tar -czf "$TEST_ROOT/suid.tar.gz" -C "$TEST_ROOT" pkg
if nvm_channel_validate_archive "$TEST_ROOT/suid.tar.gz" 2>/dev/null; then
    fail "archive with setuid entry accepted"
fi
printf 'audit phase 2 tests passed\n'
