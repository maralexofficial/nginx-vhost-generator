#!/usr/bin/env bash

# Shared setup for the integration tests. Each test sources this file,
# calls the setup helpers it needs and then runs against an isolated
# sandbox under TEST_ROOT with mocked nginx/systemctl. Nothing here
# touches the real system paths.

# Sets ROOT_DIR (repository root) and TEST_ROOT (fresh temp directory,
# removed on exit) and creates TEST_ROOT/bin for mocked commands.
test_init_root() {
    ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
    TEST_ROOT="$(mktemp -d)"
    trap 'rm -rf -- "$TEST_ROOT"' EXIT
    mkdir -p "$TEST_ROOT/bin"
}

# Provides mocked nginx (-t succeeds unless FAKE_NGINX_FAIL=1) and
# systemctl (only `reload nginx` succeeds) in TEST_ROOT/bin.
test_fake_nginx_systemctl() {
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
}

# Points every path the tool uses into the sandbox and puts the mocked
# commands first on PATH.
test_export_sandbox_env() {
    export PATH="$TEST_ROOT/bin:$PATH"
    export WEB_ROOT_BASE="$TEST_ROOT/www"
    export NGINX_SITES_AVAILABLE="$TEST_ROOT/nginx/available"
    export NGINX_SITES_ENABLED="$TEST_ROOT/nginx/enabled"
    export CERTBOT_LIVE_DIR="$TEST_ROOT/certs"
    export LOGROTATE_CONFIG="$TEST_ROOT/logrotate.d/nginx-vhosts"
    export NVM_LOGROTATE_SETTINGS="$TEST_ROOT/etc/nginx-vhost-generator/logrotate.conf"
    export BACKUP_ROOT="$TEST_ROOT/backups"
    export NVM_STUBS_DIR="$TEST_ROOT/etc/nginx-vhost-generator/stubs"
    mkdir -p "$NVM_STUBS_DIR/locations"
    WEB_OWNER="$(id -un)"
    export WEB_OWNER
    WEB_GROUP="$(id -gn)"
    export WEB_GROUP
}

# Sources the application bootstrap against the sandbox environment.
test_source_bootstrap() {
    export APP_ROOT="$ROOT_DIR"
    # shellcheck source=../../src/core/bootstrap.sh
    source "$ROOT_DIR/src/core/bootstrap.sh"
    ui_init
}

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}
