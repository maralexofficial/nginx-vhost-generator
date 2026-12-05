#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
export CERTBOT_CONFIG_DIR="$TEST_ROOT/config"
export CERTBOT_ENV_FILE="$TEST_ROOT/config/.env"
export CERTBOT_CREDENTIALS_FILE="$TEST_ROOT/config/cloudflare.ini"
mkdir -p "$CERTBOT_CONFIG_DIR"
printf '%s\n' 'CLOUDFLARE_API_TOKEN=test-token-value' > "$CERTBOT_ENV_FILE"
chmod 0600 "$CERTBOT_ENV_FILE"

stat() {
    case "$*" in
        *%u*) printf '0\n' ;;
        *%a*) printf '600\n' ;;
        *) command stat "$@" ;;
    esac
}
certbot_load_cloudflare_token || fail "A valid token file should load"
[[ "$CLOUDFLARE_API_TOKEN" == test-token-value ]] || fail "Token value was not parsed"

printf '%s\n' 'UNEXPECTED=value' > "$CERTBOT_ENV_FILE"
! certbot_load_cloudflare_token || fail "Unknown environment keys must be rejected"
printf '%s\n' 'CLOUDFLARE_API_TOKEN=test-token-value' > "$CERTBOT_ENV_FILE"
certbot_load_cloudflare_token || fail "Valid token should load again"

require_root() { return 0; }
require_command() { return 0; }
! certbot_request_certificate example.com http admin@example.com true || fail "HTTP-01 must reject wildcard requests"
! certbot_request_certificate invalid_domain http admin@example.com false || fail "Invalid domains must be rejected"

printf '%s\n' "All Certbot issuance tests passed."
