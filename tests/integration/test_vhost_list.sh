#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=helper.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
test_init_root
mkdir -p "$TEST_ROOT/certs/example.test" "$TEST_ROOT/nginx/available" "$TEST_ROOT/nginx/enabled"
test_fake_nginx_systemctl
test_export_sandbox_env
test_source_bootstrap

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
grep -Fq "$TEST_ROOT/www/*/logs/*.log $TEST_ROOT/www/*/subdomains/*/logs/*.log {" "$LOGROTATE_CONFIG" || {
    printf '%s\n' 'Logrotate rule should cover the test web root.' >&2
    exit 1
}
grep -q '^    rotate 14$' "$LOGROTATE_CONFIG" || {
    printf '%s\n' 'Logrotate rule should keep 14 rotations.' >&2
    exit 1
}
for directive in missingok notifempty compress delaycompress sharedscripts; do
    grep -q "^    ${directive}$" "$LOGROTATE_CONFIG" || {
        printf '%s\n' "Logrotate rule should render ${directive} by default." >&2
        exit 1
    }
done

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
printf '%s\n' "$show_output" | grep -q '^Logrotate compress:[[:space:]]\+on$' || {
    printf '%s\n' '--show should report logrotate compression on by default.' >&2
    exit 1
}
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

# --ensure-logrotate: without a logrotate binary it warns and fails,
# with one it succeeds; either way the rule file stays correct.
if command -v logrotate >/dev/null 2>&1; then
    logrotate_ensure_rule >/dev/null 2>&1 || {
        printf '%s\n' '--ensure-logrotate must succeed while logrotate is present.' >&2
        exit 1
    }
elif logrotate_ensure_rule >/dev/null 2>&1; then
    printf '%s\n' '--ensure-logrotate must fail while logrotate is missing.' >&2
    exit 1
fi
grep -Fq "$TEST_ROOT/www/*/logs/*.log $TEST_ROOT/www/*/subdomains/*/logs/*.log {" "$LOGROTATE_CONFIG" || {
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
# Persisted compression toggle via CLI, respected by later ensures.
"$ROOT_DIR/bin/nginx-vhost-generator" --ensure-logrotate --logrotate-compress off || {
    printf '%s\n' 'CLI --logrotate-compress off should succeed.' >&2
    exit 1
}
grep -q '^logrotate_compress=off$' "$NVM_LOGROTATE_SETTINGS" || {
    printf '%s\n' 'CLI must persist logrotate_compress=off.' >&2
    exit 1
}
grep -q '^    nocompress$' "$LOGROTATE_CONFIG" || {
    printf '%s\n' 'Rule must render nocompress after --logrotate-compress off.' >&2
    exit 1
}
"$ROOT_DIR/bin/nginx-vhost-generator" --ensure-logrotate || {
    printf '%s\n' 'CLI --ensure-logrotate should respect persisted off.' >&2
    exit 1
}
grep -q '^    nocompress$' "$LOGROTATE_CONFIG" || {
    printf '%s\n' 'Later ensure must not re-enable compression.' >&2
    exit 1
}
show_off="$("$ROOT_DIR/bin/nginx-vhost-generator" --show example.test)"
printf '%s\n' "$show_off" | grep -q '^Logrotate compress:[[:space:]]\+off$' || {
    printf '%s\n' '--show should report persisted logrotate compression off.' >&2
    exit 1
}
"$ROOT_DIR/bin/nginx-vhost-generator" --logrotate-compress on || {
    printf '%s\n' 'CLI --logrotate-compress on should succeed.' >&2
    exit 1
}
grep -q '^    compress$' "$LOGROTATE_CONFIG" || {
    printf '%s\n' 'Rule must render compress after --logrotate-compress on.' >&2
    exit 1
}
if "$ROOT_DIR/bin/nginx-vhost-generator" --logrotate-compress bogus >/dev/null 2>&1; then
    printf '%s\n' 'CLI --logrotate-compress must refuse invalid values.' >&2
    exit 1
fi
if "$ROOT_DIR/bin/nginx-vhost-generator" --show missing.example.test >/dev/null 2>&1; then
    printf '%s\n' 'CLI --show must refuse a missing VHost.' >&2
    exit 1
fi

printf '%s\n' 'VHost list/show and logrotate integration tests passed.'
