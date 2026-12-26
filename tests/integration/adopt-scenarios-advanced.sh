#!/usr/bin/env bash

# Advanced adopt integration scenarios, split from
# test_vhost_adopt.sh by responsibility. Sourced by that entry
# point after the shared sandbox setup; not run standalone.

# --- 7. Redirect adopt creates logs/ (bug: nginx -t log dir) ---------
cat > "$NGINX_SITES_AVAILABLE/redir.example.test.conf" <<EOF
server {
    listen 80;
    server_name redir.example.test;
    access_log $TEST_ROOT/www/redir.example.test/logs/access.log;
    error_log $TEST_ROOT/www/redir.example.test/logs/error.log;
    return 301 https://target.example.test\$request_uri;
}
EOF
vhost_adopt redir.example.test redirect https://target.example.test/ --yes --force >/dev/null || fail "redirect adopt should succeed"
[[ -d "$TEST_ROOT/www/redir_example_test/logs" ]] || fail "redirect adopt must create logs/ before nginx -t"

# --- 8. Proxy adopt whose only root is the ACME webroot --------------
mkdir -p "$TEST_ROOT/www/letsencrypt/.well-known/acme-challenge"
cat > "$NGINX_SITES_AVAILABLE/acmeproxy.example.test.conf" <<EOF
server {
    listen 80;
    server_name acmeproxy.example.test;
    root $TEST_ROOT/www/letsencrypt;
    access_log $TEST_ROOT/www/acmeproxy.example.test/logs/access.log;
    error_log $TEST_ROOT/www/acmeproxy.example.test/logs/error.log;
    location ^~ /.well-known/acme-challenge/ { root $TEST_ROOT/www/letsencrypt; try_files \$uri =404; }
    location / { proxy_pass http://127.0.0.1:9000; }
}
EOF
vhost_adopt acmeproxy.example.test proxy 127.0.0.1:9000 --yes --force >/dev/null || fail "proxy adopt with ACME-only root should succeed"
[[ -d "$TEST_ROOT/www/letsencrypt" ]] || fail "shared ACME webroot must not be moved"
[[ -d "$TEST_ROOT/www/acmeproxy_example_test/logs" ]] || fail "proxy adopt must create standard site logs/"

# --- 9. CLI: --adopt DOMAIN TYPE EXTRA --yes --force (6 args) --------
cat > "$NGINX_SITES_AVAILABLE/cli6.example.test.conf" <<EOF
server {
    listen 80;
    server_name cli6.example.test;
    root $TEST_ROOT/www/letsencrypt;
    access_log $TEST_ROOT/www/cli6.example.test/logs/access.log;
    error_log $TEST_ROOT/www/cli6.example.test/logs/error.log;
    location / { proxy_pass http://127.0.0.1:9001; }
}
EOF
"$ROOT_DIR/bin/nginx-vhost-generator" --adopt cli6.example.test proxy 127.0.0.1:9001 --yes --force >/dev/null || fail "CLI adopt with EXTRA + --yes + --force should succeed"


# --- 10. Multi-VHost file: adopt refuses, even with --force ----------
cat > "$NGINX_SITES_AVAILABLE/multi.example.test.conf" <<EOF
server {
    listen 80;
    server_name api.multi.example.test;
    location / { proxy_pass http://127.0.0.1:9002; }
}
server {
    listen 80;
    server_name multi.example.test www.multi.example.test;
    root $TEST_ROOT/www/multi.example.test/htmldocs;
    location / { try_files \$uri \$uri/ =404; }
}
EOF
multi_before="$(sha256sum "$NGINX_SITES_AVAILABLE/multi.example.test.conf")"
if multi_out="$(vhost_adopt multi.example.test --yes --force 2>&1)"; then
    fail "adopt must refuse a multi-VHost file even with --force"
fi
printf '%s\n' "$multi_out" | grep -q 'api.multi.example.test' || fail "refusal must name the foreign VHost, got: $multi_out"
[[ "$(sha256sum "$NGINX_SITES_AVAILABLE/multi.example.test.conf")" == "$multi_before" ]] || fail "refused multi-VHost adopt must leave the config unchanged"


# --- 11. Nested subdomain adopt (--layout subdomain) + delete safety -
mkdir -p "$TEST_ROOT/www/dev_example_test/htmldocs/cms/public" "$TEST_ROOT/www/dev_example_test/htmldocs" "$TEST_ROOT/www/dev_example_test/subdomains/sibling"
echo keep-parent > "$TEST_ROOT/www/dev_example_test/htmldocs/keep.txt"
echo keep-sibling > "$TEST_ROOT/www/dev_example_test/subdomains/sibling/keep.txt"
echo app > "$TEST_ROOT/www/dev_example_test/htmldocs/cms/public/index.php"
cat > "$NGINX_SITES_AVAILABLE/cms.dev.example.test.conf" <<EOF
server {
    listen 80;
    server_name cms.dev.example.test;
    root $TEST_ROOT/www/dev_example_test/htmldocs/cms/public;
    access_log $TEST_ROOT/www/dev_example_test/logs/cms-access.log;
    error_log $TEST_ROOT/www/dev_example_test/logs/cms-error.log;
    location / { try_files \$uri \$uri/ /index.php?\$query_string; }
    location ~ \.php$ { include snippets/fastcgi-php.conf; fastcgi_pass unix:/run/php/php8.4-fpm.sock; }
}
EOF
if vhost_adopt cms.dev.example.test laravel --parent dev.example.test --yes --force >/dev/null 2>&1; then fail "removed --parent option must be refused by adopt"; fi
vhost_adopt cms.dev.example.test laravel --layout subdomain --yes --force >/dev/null || fail "nested adopt should succeed"
[[ -f "$TEST_ROOT/www/dev_example_test/subdomains/cms/htmldocs/public/index.php" ]] || fail "app dir must become nested htmldocs"
[[ -d "$TEST_ROOT/www/dev_example_test/subdomains/cms/files" && -d "$TEST_ROOT/www/dev_example_test/subdomains/cms/logs" ]] || fail "nested structure incomplete"
grep -q '^# NVM parent: dev.example.test$' "$NGINX_SITES_AVAILABLE/cms.dev.example.test.conf" || fail "parent marker missing"
vhost_delete cms.dev.example.test --yes >/dev/null || fail "nested delete should succeed"
[[ ! -e "$TEST_ROOT/www/dev_example_test/subdomains/cms" ]] || fail "nested site dir must be removed"
[[ -f "$TEST_ROOT/www/dev_example_test/htmldocs/keep.txt" ]] || fail "delete must not touch parent content"
[[ -f "$TEST_ROOT/www/dev_example_test/subdomains/sibling/keep.txt" ]] || fail "delete must not touch siblings"

# --- 12. Delete must not trust a foreign root in the config --------
mkdir -p "$TEST_ROOT/www/victim_example_test/htmldocs"
echo victim > "$TEST_ROOT/www/victim_example_test/htmldocs/keep.txt"
cat > "$NGINX_SITES_AVAILABLE/evil.example.test.conf" <<EOF
# NVM type: static
server {
    listen 80;
    server_name evil.example.test;
    root $TEST_ROOT/www/victim_example_test/htmldocs;
    access_log $TEST_ROOT/www/evil_example_test/logs/access.log;
    error_log $TEST_ROOT/www/evil_example_test/logs/error.log;
    location / { try_files \$uri \$uri/ =404; }
}
EOF
vhost_delete evil.example.test --yes >/dev/null || fail "foreign-root delete should succeed config-only"
[[ ! -e "$NGINX_SITES_AVAILABLE/evil.example.test.conf" ]] || fail "foreign-root delete must remove the config"
[[ -f "$TEST_ROOT/www/victim_example_test/htmldocs/keep.txt" ]] || fail "delete must never remove a foreign site directory"

# --- 13. Adopt detects / sets access-log + forwarded-for toggles ----
# Existing access_log off + X-Forwarded-For overwrite are detected and
# preserved independently, without flags and without --force.
mkdir -p "$TEST_ROOT/www/auth_example_test/logs"
cat > "$NGINX_SITES_AVAILABLE/auth.example.test.conf" <<EOF
server {
    listen 80;
    server_name auth.example.test;
    root $TEST_ROOT/www/auth_example_test;
    access_log off;
    error_log $TEST_ROOT/www/auth_example_test/logs/error.log;
    location / {
        proxy_pass http://127.0.0.1:8787;
        proxy_set_header X-Forwarded-For \$remote_addr;
    }
}
EOF
vhost_adopt auth.example.test proxy 127.0.0.1:8787 --yes --force >/dev/null || fail "adopt detecting toggles should succeed"
grep -q '^# NVM access-log: off$' "$NGINX_SITES_AVAILABLE/auth.example.test.conf" || fail "adopt must record detected access_log off"
grep -q '^# NVM forwarded-for: overwrite$' "$NGINX_SITES_AVAILABLE/auth.example.test.conf" || fail "adopt must record detected forwarded-for overwrite"
grep -q 'access_log off;' "$NGINX_SITES_AVAILABLE/auth.example.test.conf" || fail "adopt must keep access_log off"
grep -q 'proxy_set_header X-Forwarded-For \$remote_addr;' "$NGINX_SITES_AVAILABLE/auth.example.test.conf" || fail "adopt must keep X-Forwarded-For overwrite"
# Regenerate after adopt is a no-op (markers preserved).
vhost_regenerate auth.example.test --yes > "$TEST_ROOT/regen-auth.out" 2>&1 || fail "regenerate after adopt should succeed"
grep -q 'already up to date' "$TEST_ROOT/regen-auth.out" || fail "regenerate must preserve adopted toggles"

# Explicit flags on a plain proxy config set each toggle.
mkdir -p "$TEST_ROOT/www/plain_example_test/logs"
cat > "$NGINX_SITES_AVAILABLE/plain.example.test.conf" <<EOF
server {
    listen 80;
    server_name plain.example.test;
    root $TEST_ROOT/www/plain_example_test;
    access_log $TEST_ROOT/www/plain_example_test/logs/access.log;
    error_log $TEST_ROOT/www/plain_example_test/logs/error.log;
    location / {
        proxy_pass http://127.0.0.1:9006;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
}
EOF
vhost_adopt plain.example.test proxy 127.0.0.1:9006 --no-access-log --forwarded-for overwrite --yes --force >/dev/null || fail "adopt with toggle flags should succeed"
grep -q 'access_log off;' "$NGINX_SITES_AVAILABLE/plain.example.test.conf" || fail "adopt --no-access-log must render access_log off"
grep -q 'proxy_set_header X-Forwarded-For \$remote_addr;' "$NGINX_SITES_AVAILABLE/plain.example.test.conf" || fail "adopt --forwarded-for overwrite must apply"

# Toggling back explicitly: --access-log + --forwarded-for append on a
# config that has both off/overwrite.
mkdir -p "$TEST_ROOT/www/back_example_test/logs"
cat > "$NGINX_SITES_AVAILABLE/back.example.test.conf" <<EOF
server {
    listen 80;
    server_name back.example.test;
    root $TEST_ROOT/www/back_example_test;
    access_log off;
    error_log $TEST_ROOT/www/back_example_test/logs/error.log;
    location / {
        proxy_pass http://127.0.0.1:9007;
        proxy_set_header X-Forwarded-For \$remote_addr;
    }
}
EOF
vhost_adopt back.example.test proxy 127.0.0.1:9007 --access-log --forwarded-for append --yes --force >/dev/null || fail "adopt toggling back should succeed"
grep -q "access_log $TEST_ROOT/www/back_example_test/logs/access.log;" "$NGINX_SITES_AVAILABLE/back.example.test.conf" || fail "--access-log must restore the access log path"
grep -q 'proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;' "$NGINX_SITES_AVAILABLE/back.example.test.conf" || fail "--forwarded-for append must restore appending"
if grep -q '^# NVM access-log:' "$NGINX_SITES_AVAILABLE/back.example.test.conf"; then
    fail "default access log needs no marker"
fi

