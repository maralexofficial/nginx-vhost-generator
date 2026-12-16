#!/usr/bin/env bash
set -Eeuo pipefail

# --check-renewal through the real CLI: exactly `certbot renew
# --dry-run --no-random-sleep-on-renew`, per-certificate reporting, no config touched.

# shellcheck source=helper.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
test_init_root

cat > "$TEST_ROOT/bin/certbot" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${CERTBOT_ARGV_LOG:-/dev/null}"
if [[ "${1:-}" == --version ]]; then
    printf '%s\n' 'certbot 5.0.0'
    exit 0
fi
cat -- "${CERTBOT_DRYRUN_OUTPUT:-/dev/null}"
exit "${CERTBOT_DRYRUN_EXIT:-0}"
SH
chmod +x "$TEST_ROOT/bin/certbot"

export PATH="$TEST_ROOT/bin:$PATH"
export CERTBOT_ARGV_LOG="$TEST_ROOT/certbot-argv.log"
export APP_ROOT="$ROOT_DIR"

cat > "$TEST_ROOT/dryrun-ok.txt" <<'EOF'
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
renewal_output="$("$ROOT_DIR/bin/nginx-vhost-generator" --check-renewal)" || {
    printf '%s\n' 'CLI --check-renewal should succeed when all renewals succeed.' >&2
    exit 1
}
printf '%s\n' "$renewal_output" | grep -q '^OK: example.com$' || {
    printf '%s\n' 'CLI --check-renewal should report example.com OK.' >&2
    exit 1
}
printf '%s\n' "$renewal_output" | grep -q '^OK: other.example.com$' || {
    printf '%s\n' 'CLI --check-renewal should report other.example.com OK.' >&2
    exit 1
}
grep -q -x 'renew --dry-run --no-random-sleep-on-renew' "$CERTBOT_ARGV_LOG" || {
    printf '%s\n' 'CLI --check-renewal must invoke exactly certbot renew --dry-run --no-random-sleep-on-renew.' >&2
    exit 1
}
if grep -q -- '--nginx' "$CERTBOT_ARGV_LOG"; then
    printf '%s\n' 'CLI --check-renewal must never invoke certbot with --nginx.' >&2
    exit 1
fi

# A failing renewal: exit code 1, FAIL line, no real renew.
cat > "$TEST_ROOT/dryrun-fail.txt" <<'EOF'
Processing /etc/letsencrypt/renewal/broken.example.com.conf
Failed to renew certificate broken.example.com
The following simulated renewals failed:
  /etc/letsencrypt/live/broken.example.com/fullchain.pem (failure)
EOF
export CERTBOT_DRYRUN_OUTPUT="$TEST_ROOT/dryrun-fail.txt" CERTBOT_DRYRUN_EXIT=1
: > "$CERTBOT_ARGV_LOG"
if renewal_output="$("$ROOT_DIR/bin/nginx-vhost-generator" --check-renewal 2>&1)"; then
    printf '%s\n' 'CLI --check-renewal should fail when a renewal fails.' >&2
    exit 1
fi
printf '%s\n' "$renewal_output" | grep -q '^FAIL: broken.example.com$' || {
    printf '%s\n' 'CLI --check-renewal should report broken.example.com FAIL.' >&2
    exit 1
}
grep -q -x 'renew --dry-run --no-random-sleep-on-renew' "$CERTBOT_ARGV_LOG" || {
    printf '%s\n' 'Failed CLI --check-renewal must still invoke exactly certbot renew --dry-run --no-random-sleep-on-renew.' >&2
    exit 1
}

# --help lists the new command.
help_output="$("$ROOT_DIR/bin/nginx-vhost-generator" --help)"
[[ "$help_output" == *'--check-renewal'* ]] || {
    printf '%s\n' '--help should list --check-renewal.' >&2
    exit 1
}

printf '%s\n' 'Certbot renewal check integration tests passed.'
