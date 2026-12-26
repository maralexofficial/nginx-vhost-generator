#!/usr/bin/env bash
set -Eeuo pipefail
# shellcheck source=helper.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
test_init_root
test_fake_nginx_systemctl
test_export_sandbox_env
test_source_bootstrap

# Static: underscored directory, htmldocs + logs + files.
vhost_create example.test static
[[ -d "$TEST_ROOT/www/example_test/htmldocs" ]]
[[ -d "$TEST_ROOT/www/example_test/logs" ]]
[[ -d "$TEST_ROOT/www/example_test/files" ]]
[[ -f "$TEST_ROOT/www/example_test/logs/access.log" ]]
[[ -f "$TEST_ROOT/nginx/available/example.test.conf" ]]
[[ ! -e "$TEST_ROOT/nginx/enabled/example.test.conf" && ! -L "$TEST_ROOT/nginx/enabled/example.test.conf" ]]
grep -q 'root .*htmldocs;' "$TEST_ROOT/nginx/available/example.test.conf"
if grep -q '/files' "$TEST_ROOT/nginx/available/example.test.conf"; then
    printf '%s\n' 'Private files path leaked into Nginx config.' >&2
    exit 1
fi

# PHP with an explicit socket; Laravel with the default socket
# (/run/php/php8.4-fpm.sock).
vhost_create php.example.test php /run/php/php8.4-fpm.sock
grep -q 'fastcgi_pass unix:/run/php/php8.4-fpm.sock;' "$TEST_ROOT/nginx/available/php.example.test.conf"
vhost_create app.example.test laravel
grep -q 'fastcgi_pass unix:/run/php/php8.4-fpm.sock;' "$TEST_ROOT/nginx/available/app.example.test.conf"
grep -q 'try_files \$uri \$uri/ /index.php?\$query_string;' "$TEST_ROOT/nginx/available/app.example.test.conf"
[[ -d "$TEST_ROOT/www/app_example_test/htmldocs/public" ]]
grep -q 'root .*/htmldocs/public;' "$TEST_ROOT/nginx/available/app.example.test.conf"
head -n 1 "$TEST_ROOT/nginx/available/example.test.conf" | grep -q '^# NVM type: static$'
head -n 1 "$TEST_ROOT/nginx/available/app.example.test.conf" | grep -q '^# NVM type: laravel$'

# Proxy: logs/ only (no htmldocs, no files), upstream required.
vhost_create proxy.example.test proxy 127.0.0.1:9000
[[ -d "$TEST_ROOT/www/proxy_example_test/logs" ]]
[[ ! -e "$TEST_ROOT/www/proxy_example_test/htmldocs" ]]
[[ ! -e "$TEST_ROOT/www/proxy_example_test/files" ]]
grep -q 'proxy_pass http://127.0.0.1:9000;' "$TEST_ROOT/nginx/available/proxy.example.test.conf"
grep -q 'proxy_buffering off;' "$TEST_ROOT/nginx/available/proxy.example.test.conf"
grep -q 'client_max_body_size 0;' "$TEST_ROOT/nginx/available/proxy.example.test.conf"
grep -q 'proxy_read_timeout 3600s;' "$TEST_ROOT/nginx/available/proxy.example.test.conf"
grep -q 'proxy_intercept_errors on;' "$TEST_ROOT/nginx/available/proxy.example.test.conf"
head -n 1 "$TEST_ROOT/nginx/available/proxy.example.test.conf" | grep -q '^# NVM type: proxy$'

# Node: same proxy mechanics, own type marker.
vhost_create node.example.test node 127.0.0.1:3000
[[ -d "$TEST_ROOT/www/node_example_test/logs" ]]
[[ ! -e "$TEST_ROOT/www/node_example_test/htmldocs" ]]
grep -q 'proxy_pass http://127.0.0.1:3000;' "$TEST_ROOT/nginx/available/node.example.test.conf"
head -n 1 "$TEST_ROOT/nginx/available/node.example.test.conf" | grep -q '^# NVM type: node$'

# Redirect: logs/ only, target required.
vhost_create go.example.test redirect https://example.org/
[[ -d "$TEST_ROOT/www/go_example_test/logs" ]]
[[ ! -e "$TEST_ROOT/www/go_example_test/htmldocs" ]]
[[ ! -e "$TEST_ROOT/www/go_example_test/files" ]]
grep -q 'return 301 https://example.org/;' "$TEST_ROOT/nginx/available/go.example.test.conf"
head -n 1 "$TEST_ROOT/nginx/available/go.example.test.conf" | grep -q '^# NVM type: redirect$'

# Invalid upstreams and redirect targets are rejected.
if vhost_create bad1.example.test proxy 127.0.0.1; then
    printf '%s\n' 'Upstream without a port was accepted.' >&2
    exit 1
fi
if vhost_create bad2.example.test proxy 127.0.0.1:99999; then
    printf '%s\n' 'Upstream with an out-of-range port was accepted.' >&2
    exit 1
fi
if vhost_create bad3.example.test proxy; then
    printf '%s\n' 'Proxy without an upstream was accepted.' >&2
    exit 1
fi
if vhost_create bad4.example.test redirect example.org; then
    printf '%s\n' 'Redirect target without a scheme was accepted.' >&2
    exit 1
fi
if vhost_create bad5.example.test redirect 'https://example.org/; id'; then
    printf '%s\n' 'Redirect target with a semicolon was accepted.' >&2
    exit 1
fi
if vhost_create bad6.example.test redirect; then
    printf '%s\n' 'Redirect without a target was accepted.' >&2
    exit 1
fi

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
[[ ! -e "$TEST_ROOT/www/rejected_example_test" ]]

# Nested subdomain layout via --parent.
export FAKE_NGINX_FAIL=0
vhost_create cms.dev.example.test laravel --parent dev.example.test >/dev/null || { printf '%s\n' 'nested create failed' >&2; exit 1; }
[[ -d "$TEST_ROOT/www/dev_example_test/subdomains/cms/htmldocs/public" ]]
[[ -d "$TEST_ROOT/www/dev_example_test/subdomains/cms/files" ]]
[[ -d "$TEST_ROOT/www/dev_example_test/subdomains/cms/logs" ]]
grep -q '^# NVM parent: dev.example.test$' "$TEST_ROOT/nginx/available/cms.dev.example.test.conf"
grep -q "root $TEST_ROOT/www/dev_example_test/subdomains/cms/htmldocs/public;" "$TEST_ROOT/nginx/available/cms.dev.example.test.conf"
if vhost_create other.example.test static --parent dev.example.test >/dev/null 2>&1; then
    printf '%s\n' '--parent with non-subdomain was accepted' >&2; exit 1
fi
# Explicit layout choice: domain = own dir, subdomain = nested
# (parent derived), --parent compatible, conflicts refused.
vhost_create plain.example.test static --layout domain >/dev/null || { printf '%s\n' 'layout domain failed' >&2; exit 1; }
[[ -d "$TEST_ROOT/www/plain_example_test/htmldocs" ]]
vhost_create blog.example.test static --layout subdomain >/dev/null || { printf '%s\n' 'layout subdomain failed' >&2; exit 1; }
[[ -d "$TEST_ROOT/www/example_test/subdomains/blog/htmldocs" ]]
grep -q '^# NVM parent: example.test$' "$TEST_ROOT/nginx/available/blog.example.test.conf"
if vhost_create clash.example.test static --layout domain --parent example.test >/dev/null 2>&1; then
    printf '%s\n' '--layout domain with --parent was accepted' >&2; exit 1
fi
if vhost_create bad.example.test static --layout sideways >/dev/null 2>&1; then
    printf '%s\n' 'invalid --layout was accepted' >&2; exit 1
fi
printf '%s\n' 'VHost creation, templates, enable/disable, and rollback integration tests passed.'
