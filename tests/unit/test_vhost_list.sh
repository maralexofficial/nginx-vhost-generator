#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/certs/example.test"
# Exported before sourcing so the path constants pick them up.
export NGINX_SITES_AVAILABLE="$TEST_ROOT/nginx/available"
export NGINX_SITES_ENABLED="$TEST_ROOT/nginx/enabled"
export BACKUP_ROOT="$TEST_ROOT/backups"
export LOGROTATE_CONFIG="$TEST_ROOT/logrotate.d/nginx-vhosts"
export NVM_LOGROTATE_SETTINGS="$TEST_ROOT/etc/nginx-vhost-generator/logrotate.conf"
export WEB_ROOT_BASE="$TEST_ROOT/www"
export APP_ROOT="$ROOT_DIR"
mkdir -p "$NGINX_SITES_AVAILABLE" "$NGINX_SITES_ENABLED"
# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"
ui_init

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}


# Scenarios live in sourced fragments split by responsibility; the
# order is the original section order.
test_vhost_list_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=vhost-list-scenarios-fixtures.sh
source "$test_vhost_list_dir/vhost-list-scenarios-fixtures.sh"
# shellcheck source=vhost-list-scenarios-list-show.sh
source "$test_vhost_list_dir/vhost-list-scenarios-list-show.sh"
# shellcheck source=vhost-list-scenarios-logrotate.sh
source "$test_vhost_list_dir/vhost-list-scenarios-logrotate.sh"

printf '%s\n' "VHost list/show and logrotate unit tests passed."
