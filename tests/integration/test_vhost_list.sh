#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/certs/example.test" "$TEST_ROOT/nginx/available" "$TEST_ROOT/nginx/enabled"

cat > "$TEST_ROOT/bin/nginx" <<'SH'
#!/usr/bin/env bash
[[ "${1:-}" == -t ]] || exit 2
[[ "${FAKE_NGINX_FAIL:-0}" != 1 ]]
SH
cat > "$TEST_ROOT/bin/systemctl" <<'SH'
#!/usr/bin/env bash
[[ "$*" == 'reload nginx' ]]
SH
chmod +x "$TEST_ROOT/bin/nginx" "$TEST_ROOT/bin/systemctl"

export PATH="$TEST_ROOT/bin:$PATH"
export WEB_ROOT_BASE="$TEST_ROOT/www"
export NGINX_SITES_AVAILABLE="$TEST_ROOT/nginx/available"
export NGINX_SITES_ENABLED="$TEST_ROOT/nginx/enabled"
export CERTBOT_LIVE_DIR="$TEST_ROOT/certs"
export LOGROTATE_CONFIG="$TEST_ROOT/logrotate.d/nginx-vhosts"
WEB_OWNER="$(id -un)"
export WEB_OWNER
WEB_GROUP="$(id -gn)"
export WEB_GROUP
export APP_ROOT="$ROOT_DIR"
# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"
ui_init

# Empty inventory: no managed VHosts yet.
empty_list="$(vhost_list)" || {
    printf '%s\n' '--list should succeed on an empty inventory.' >&2
    exit 1
}
printf '%s\n' "$empty_list" | grep -q 'No managed VHosts found.' || {
    printf '%s\n' '--list should report an empty inventory.' >&2
    exit 1
}

# Creating the first VHost also creates the logrotate rule (best effort).
# logrotate is not installed in this environment, so creation warns but
# must still succeed.
vhost_create example.test static
[[ -f "$LOGROTATE_CONFIG" ]] || {
    printf '%s\n' 'Creating a VHost should create the logrotate rule.' >&2
    exit 1
}
grep -Fq "$TEST_ROOT/www/*/logs/*.log {" "$LOGROTATE_CONFIG" || {
    printf '%s\n' 'Logrotate rule should cover the test web root.' >&2
    exit 1
}
grep -q '^    rotate 14$' "$LOGROTATE_CONFIG" || {
    printf '%s\n' 'Logrotate rule should keep 14 rotations.' >&2
    exit 1
}

# More VHosts, different types and states.
vhost_create proxy.example.test proxy 127.0.0.1:9000
vhost_create app.example.test laravel
vhost_create go.example.test redirect https://example.org/
vhost_enable example.test
vhost_enable proxy.example.test

# TLS for the static VHost (fake certificate files).
printf '%s\n' 'test certificate' > "$TEST_ROOT/certs/example.test/fullchain.pem"
printf '%s\n' 'test private key' > "$TEST_ROOT/certs/example.test/privkey.pem"
vhost_enable_ssl example.test

list_output="$(vhost_list)"
printf '%s\n' "$list_output" | grep -q '^example\.test[[:space:]]\+static[[:space:]]\+yes[[:space:]]\+yes' || {
    printf '%s\n' '--list row for the enabled TLS static VHost is wrong.' >&2
    exit 1
}
printf '%s\n' "$list_output" | grep -q '^proxy\.example\.test[[:space:]]\+proxy[[:space:]]\+yes[[:space:]]\+no' || {
    printf '%s\n' '--list row for the enabled proxy VHost is wrong.' >&2
    exit 1
}
printf '%s\n' "$list_output" | grep -q '^app\.example\.test[[:space:]]\+laravel[[:space:]]\+no[[:space:]]\+no' || {
    printf '%s\n' '--list row for the disabled Laravel VHost is wrong.' >&2
    exit 1
}
printf '%s\n' "$list_output" | grep -q '^go\.example\.test[[:space:]]\+redirect[[:space:]]\+no[[:space:]]\+no' || {
    printf '%s\n' '--list row for the disabled redirect VHost is wrong.' >&2
    exit 1
}

# Unmanaged config: noted, not listed as a managed row.
printf '%s\n' 'server { listen 80; server_name foreign.example.test; }' > "$NGINX_SITES_AVAILABLE/foreign.example.test.conf"
list_with_foreign="$(vhost_list)"
printf '%s\n' "$list_with_foreign" | grep -q '1 configuration(s).*not managed by this tool' || {
    printf '%s\n' '--list should note the unmanaged configuration.' >&2
    exit 1
}
if vhost_show foreign.example.test >/dev/null 2>&1; then
    printf '%s\n' '--show must refuse an unmanaged configuration.' >&2
    exit 1
fi

# --show on a TLS VHost reads back the certificate state.
show_output="$(vhost_show example.test)"
printf '%s\n' "$show_output" | grep -q '^SSL:[[:space:]]\+yes$' || {
    printf '%s\n' '--show should report SSL for the TLS VHost.' >&2
    exit 1
}
printf '%s\n' "$show_output" | grep -q "^Certificate:[[:space:]]\+$TEST_ROOT/certs/example\.test/fullchain\.pem (present)$" || {
    printf '%s\n' '--show should print the certificate path and its presence.' >&2
    exit 1
}
printf '%s\n' "$show_output" | grep -q '^Redirect target:' && {
    printf '%s\n' '--show must not print a redirect target for a static VHost.' >&2
    exit 1
}

# --show on an HTTP-only VHost with only a suffixed certificate
# directory reports the available certificate as not enabled.
mkdir -p "$TEST_ROOT/certs/solo.example.test-0001"
vhost_create solo.example.test static
printf '%s\n' 'test certificate' > "$TEST_ROOT/certs/solo.example.test-0001/fullchain.pem"
printf '%s\n' 'test private key' > "$TEST_ROOT/certs/solo.example.test-0001/privkey.pem"
show_solo="$(vhost_show solo.example.test)"
printf '%s\n' "$show_solo" | grep -q '^SSL:[[:space:]]\+no' || {
    printf '%s\n' '--show should report no SSL for the HTTP-only VHost.' >&2
    exit 1
}
printf '%s\n' "$show_solo" | grep -q "^Certificate:[[:space:]]\+$TEST_ROOT/certs/solo\.example\.test-0001/fullchain\.pem (not enabled)$" || {
    printf '%s\n' '--show should report the -0001 certificate as available but not enabled.' >&2
    exit 1
}

# --ensure-logrotate: no logrotate binary here, so it warns and fails —
# but the rule file stays correct.
if logrotate_ensure_rule >/dev/null 2>&1; then
    printf '%s\n' '--ensure-logrotate must fail while logrotate is missing.' >&2
    exit 1
fi
grep -Fq "$TEST_ROOT/www/*/logs/*.log {" "$LOGROTATE_CONFIG" || {
    printf '%s\n' 'The logrotate rule must stay correct after a failed ensure.' >&2
    exit 1
}

# With a logrotate binary on PATH, the same command succeeds.
cat > "$TEST_ROOT/bin/logrotate" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "$TEST_ROOT/bin/logrotate"
logrotate_ensure_rule || {
    printf '%s\n' '--ensure-logrotate should succeed with logrotate installed.' >&2
    exit 1
}

# CLI smoke test through the real entry point. Output is captured first
# and then grepped: piping a slow CLI process straight into `grep -q`
# would SIGPIPE the CLI once grep exits on the first match (pipefail).
cli_list="$("$ROOT_DIR/bin/nginx-vhost-generator" --list)" || {
    printf '%s\n' 'CLI --list failed.' >&2
    exit 1
}
printf '%s\n' "$cli_list" | grep -q '^example\.test' || {
    printf '%s\n' 'CLI --list should list the VHosts.' >&2
    exit 1
}
cli_show="$("$ROOT_DIR/bin/nginx-vhost-generator" --show example.test)" || {
    printf '%s\n' 'CLI --show failed.' >&2
    exit 1
}
printf '%s\n' "$cli_show" | grep -q '^SSL:[[:space:]]\+yes$' || {
    printf '%s\n' 'CLI --show should report SSL for the TLS VHost.' >&2
    exit 1
}
"$ROOT_DIR/bin/nginx-vhost-generator" --ensure-logrotate || {
    printf '%s\n' 'CLI --ensure-logrotate should succeed with logrotate installed.' >&2
    exit 1
}
if "$ROOT_DIR/bin/nginx-vhost-generator" --show missing.example.test >/dev/null 2>&1; then
    printf '%s\n' 'CLI --show must refuse a missing VHost.' >&2
    exit 1
fi

printf '%s\n' 'VHost list/show and logrotate integration tests passed.'
