#!/usr/bin/env bash
set -Eeuo pipefail

# -0001 certificate tolerance (certbot_certificate_dir) and the
# read-only renewal diagnosis (--check-renewal / certbot_check_renewal).

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/certs"

export PATH="$TEST_ROOT/bin:$PATH"
export CERTBOT_LIVE_DIR="$TEST_ROOT/certs"
export CERTBOT_ARGV_LOG="$TEST_ROOT/certbot-argv.log"
export APP_ROOT="$ROOT_DIR"
# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

make_cert() {
    local dir="$1"
    mkdir -p -- "$dir"
    printf '%s\n' 'test certificate' > "$dir/fullchain.pem"
    printf '%s\n' 'test private key' > "$dir/privkey.pem"
}

# --- certbot_certificate_dir -----------------------------------------
# Exact directory preferred when present.
make_cert "$TEST_ROOT/certs/exact.example.test"
[[ "$(certbot_certificate_dir exact.example.test)" == "$TEST_ROOT/certs/exact.example.test" ]] || fail "exact certificate directory should win"

# Only a suffixed directory exists: it is used.
make_cert "$TEST_ROOT/certs/suffixed.example.test-0001"
[[ "$(certbot_certificate_dir suffixed.example.test)" == "$TEST_ROOT/certs/suffixed.example.test-0001" ]] || fail "-0001 certificate directory should be used when the exact one is missing"

# Highest-numbered suffix wins when several exist.
make_cert "$TEST_ROOT/certs/multi.example.test-0001"
make_cert "$TEST_ROOT/certs/multi.example.test-0002"
[[ "$(certbot_certificate_dir multi.example.test)" == "$TEST_ROOT/certs/multi.example.test-0002" ]] || fail "highest-numbered suffix should win"

# Exact directory wins over a suffixed one.
make_cert "$TEST_ROOT/certs/both.example.test"
make_cert "$TEST_ROOT/certs/both.example.test-0001"
[[ "$(certbot_certificate_dir both.example.test)" == "$TEST_ROOT/certs/both.example.test" ]] || fail "exact directory should win over a suffixed one"

# An exact directory without usable files falls back to the suffix.
mkdir -p "$TEST_ROOT/certs/empty.example.test"
make_cert "$TEST_ROOT/certs/empty.example.test-0001"
[[ "$(certbot_certificate_dir empty.example.test)" == "$TEST_ROOT/certs/empty.example.test-0001" ]] || fail "unusable exact directory should fall back to the suffix"

# A suffix directory without usable files is ignored.
mkdir -p "$TEST_ROOT/certs/broken.example.test-0001"
if certbot_certificate_dir broken.example.test >/dev/null 2>&1; then
    fail "unusable suffix directory must not resolve"
fi

# Nothing at all: resolution fails.
if certbot_certificate_dir missing.example.test >/dev/null 2>&1; then
    fail "missing certificate must not resolve"
fi

# --- certbot_check_renewal (mocked certbot) ---------------------------
cat > "$TEST_ROOT/bin/certbot" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${CERTBOT_ARGV_LOG:-/dev/null}"
cat -- "${CERTBOT_DRYRUN_OUTPUT:-/dev/null}"
exit "${CERTBOT_DRYRUN_EXIT:-0}"
SH
chmod +x "$TEST_ROOT/bin/certbot"

require_root() { return 0; }
require_command() { return 0; }

# All renewals succeed: one OK line per certificate, exit 0, and the
# only Certbot invocation is exactly
# `renew --dry-run --no-random-sleep-on-renew`.
cat > "$TEST_ROOT/dryrun-ok.txt" <<'EOF'
Saving debug log to /var/log/letsencrypt/letsencrypt.log
Processing /etc/letsencrypt/renewal/example.com.conf
Cert not due for renewal, but simulating renewal for dry run
Processing /etc/letsencrypt/renewal/other.example.com.conf
Cert not due for renewal, but simulating renewal for dry run
Congratulations, all simulated renewals succeeded:
  /etc/letsencrypt/live/example.com/fullchain.pem (success)
  /etc/letsencrypt/live/other.example.com/fullchain.pem (success)
EOF
export CERTBOT_DRYRUN_OUTPUT="$TEST_ROOT/dryrun-ok.txt" CERTBOT_DRYRUN_EXIT=0
: > "$CERTBOT_ARGV_LOG"
renewal_output="$(certbot_check_renewal)" || fail "renewal check should succeed when all renewals succeed"
printf '%s\n' "$renewal_output" | grep -q '^OK: example.com$' || fail "renewal check should report example.com OK, got: $renewal_output"
printf '%s\n' "$renewal_output" | grep -q '^OK: other.example.com$' || fail "renewal check should report other.example.com OK, got: $renewal_output"
grep -q -x 'renew --dry-run --no-random-sleep-on-renew' "$CERTBOT_ARGV_LOG" || fail "renewal check must invoke exactly 'certbot renew --dry-run --no-random-sleep-on-renew'"
[[ "$(wc -l < "$CERTBOT_ARGV_LOG")" -eq 1 ]] || fail "renewal check must invoke certbot exactly once"

# One renewal fails: FAIL for the broken cert, OK for the other,
# exit 1, and the certbot output is shown for diagnosis.
cat > "$TEST_ROOT/dryrun-fail.txt" <<'EOF'
Processing /etc/letsencrypt/renewal/example.com.conf
Cert not due for renewal, but simulating renewal for dry run
Processing /etc/letsencrypt/renewal/broken.example.com.conf
Failed to renew certificate broken.example.com
The following simulated renewals failed:
  /etc/letsencrypt/live/broken.example.com/fullchain.pem (failure)
EOF
export CERTBOT_DRYRUN_OUTPUT="$TEST_ROOT/dryrun-fail.txt" CERTBOT_DRYRUN_EXIT=1
: > "$CERTBOT_ARGV_LOG"
if renewal_output="$(certbot_check_renewal 2>&1)"; then
    fail "renewal check should fail when a renewal fails"
fi
printf '%s\n' "$renewal_output" | grep -q '^OK: example.com$' || fail "renewal check should still report example.com OK, got: $renewal_output"
printf '%s\n' "$renewal_output" | grep -q '^FAIL: broken.example.com$' || fail "renewal check should report broken.example.com FAIL, got: $renewal_output"
printf '%s\n' "$renewal_output" | grep -q 'The following simulated renewals failed:' || fail "renewal check should show the certbot output on failure"
grep -q -x 'renew --dry-run --no-random-sleep-on-renew' "$CERTBOT_ARGV_LOG" || fail "failed renewal check must still invoke exactly 'certbot renew --dry-run --no-random-sleep-on-renew'"

# No certificates at all: not an error.
printf '%s\n' 'No renewals were attempted.' > "$TEST_ROOT/dryrun-empty.txt"
export CERTBOT_DRYRUN_OUTPUT="$TEST_ROOT/dryrun-empty.txt" CERTBOT_DRYRUN_EXIT=0
renewal_output="$(certbot_check_renewal)" || fail "renewal check should succeed with no certificates"
printf '%s\n' "$renewal_output" | grep -q 'No certificates found to renew' || fail "renewal check should report no certificates, got: $renewal_output"

printf '%s\n' "Certbot renewal and -0001 unit tests passed."
