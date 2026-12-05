#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/bin"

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
WEB_OWNER="$(id -un)"
export WEB_OWNER
WEB_GROUP="$(id -gn)"
export WEB_GROUP
APP_ROOT="$ROOT_DIR"
source "$ROOT_DIR/src/core/bootstrap.sh"
ui_init

vhost_create example.test static
[[ -d "$TEST_ROOT/www/example.test/htmldocs" ]]
[[ -d "$TEST_ROOT/www/example.test/logs" ]]
[[ -d "$TEST_ROOT/www/example.test/files" ]]
[[ -f "$TEST_ROOT/www/example.test/logs/access.log" ]]
[[ -f "$TEST_ROOT/nginx/available/example.test.conf" ]]
[[ ! -e "$TEST_ROOT/nginx/enabled/example.test.conf" && ! -L "$TEST_ROOT/nginx/enabled/example.test.conf" ]]
grep -q 'root .*htmldocs;' "$TEST_ROOT/nginx/available/example.test.conf"
if grep -q '/files' "$TEST_ROOT/nginx/available/example.test.conf"; then
    printf '%s\n' 'Private files path leaked into Nginx config.' >&2
    exit 1
fi

vhost_create php.example.test php /run/php/php8.4-fpm.sock
grep -q 'fastcgi_pass unix:/run/php/php8.4-fpm.sock;' "$TEST_ROOT/nginx/available/php.example.test.conf"
vhost_create app.example.test laravel /run/php/php8.4-fpm.sock
grep -q 'try_files \\$uri \\$uri/ /index.php?\\$query_string;' "$TEST_ROOT/nginx/available/app.example.test.conf"

if vhost_create bad.example.test php '$(touch /tmp/injected)'; then
    printf '%s\n' 'Unsafe PHP socket was accepted.' >&2
    exit 1
fi
[[ ! -e /tmp/injected ]]

vhost_enable example.test
[[ -L "$TEST_ROOT/nginx/enabled/example.test.conf" ]]
vhost_disable example.test
[[ ! -e "$TEST_ROOT/nginx/enabled/example.test.conf" && ! -L "$TEST_ROOT/nginx/enabled/example.test.conf" ]]

export FAKE_NGINX_FAIL=1
if vhost_create rejected.example.test static; then
    printf '%s\n' 'Invalid Nginx config test should fail creation.' >&2
    exit 1
fi
[[ ! -e "$TEST_ROOT/nginx/available/rejected.example.test.conf" ]]
[[ ! -e "$TEST_ROOT/www/rejected.example.test" ]]
printf '%s\n' 'VHost creation, templates, enable/disable, and rollback integration tests passed.'
