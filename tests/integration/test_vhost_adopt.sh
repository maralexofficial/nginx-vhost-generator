#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=helper.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
test_init_root
mkdir -p "$TEST_ROOT/certs/certbot.example.test"
test_fake_nginx_systemctl
test_export_sandbox_env
test_source_bootstrap

backup_count() {
    if [[ -d "$BACKUP_ROOT" ]]; then
        find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d | wc -l
    else
        printf '0'
    fi
}

# --- 1. Adopt a hand-written static VHost (dotted site dir) ---------
mkdir -p "$TEST_ROOT/www/old.example.test/htmldocs" "$TEST_ROOT/www/old.example.test/logs" "$TEST_ROOT/www/old.example.test/files"
printf 'hello from the old site\n' > "$TEST_ROOT/www/old.example.test/htmldocs/index.html"
printf 'old log line\n' > "$TEST_ROOT/www/old.example.test/logs/access.log"
mkdir -p "$NGINX_SITES_AVAILABLE"
cat > "$NGINX_SITES_AVAILABLE/old.example.test.conf" <<'EOF'
server {
    listen 80;
    listen [::]:80;
    server_name old.example.test;
    root /var/www/old.example.test/htmldocs;
    index index.html;
    access_log /var/www/old.example.test/logs/access.log;
    error_log /var/www/old.example.test/logs/error.log;
    location / { try_files $uri $uri/ =404; }
}
EOF
# The fixture uses real /var/www paths; rewrite them to the test root.
sed -i "s#/var/www/#$TEST_ROOT/www/#g" "$NGINX_SITES_AVAILABLE/old.example.test.conf"

before="$(backup_count)"
printf 'yes\n' | vhost_adopt old.example.test || fail "adopt of the hand-written static VHost should succeed"
[[ "$(backup_count)" -gt "$before" ]] || fail "adopt should create a backup"
[[ -d "$TEST_ROOT/www/old_example_test/htmldocs" ]] || fail "site directory should move to the underscored name"
[[ ! -e "$TEST_ROOT/www/old.example.test" ]] || fail "the dotted site directory should be gone"
[[ "$(<"$TEST_ROOT/www/old_example_test/htmldocs/index.html")" == 'hello from the old site' ]] || fail "site content must survive the move"
[[ "$(<"$TEST_ROOT/www/old_example_test/logs/access.log")" == 'old log line' ]] || fail "log files inside the site directory must move with it"
head -n 1 "$NGINX_SITES_AVAILABLE/old.example.test.conf" | grep -q '^# NVM type: static$' || fail "adopted config should carry the type marker"
grep -q "root $TEST_ROOT/www/old_example_test/htmldocs;" "$NGINX_SITES_AVAILABLE/old.example.test.conf" || fail "adopted config should use the underscored document root"
backup_dir="$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d | sort | tail -n 1)"
[[ -f "$backup_dir/old.example.test.conf" ]] || fail "backup should contain the old config"
[[ -f "$backup_dir/site.tar.gz" ]] || fail "backup should contain the site archive"
tar -tzf "$backup_dir/site.tar.gz" | grep -q 'old.example.test/htmldocs/index.html' || fail "site archive should contain the old content"

# Adopting an already managed VHost must be refused.
if printf 'yes\n' | vhost_adopt old.example.test >/dev/null 2>&1; then
    fail "adopt must refuse an already managed VHost"
fi

# --- 2. Adopt a Certbot-touched proxy VHost ---------------------------
mkdir -p "$TEST_ROOT/www/wg.example.test" "$TEST_ROOT/www/wg.example.test/logs"
printf 'test certificate' > "$TEST_ROOT/certs/certbot.example.test/fullchain.pem"
printf 'test private key' > "$TEST_ROOT/certs/certbot.example.test/privkey.pem"
mkdir -p "$TEST_ROOT/certs/wg.example.test"
printf 'test certificate' > "$TEST_ROOT/certs/wg.example.test/fullchain.pem"
printf 'test private key' > "$TEST_ROOT/certs/wg.example.test/privkey.pem"
cat > "$NGINX_SITES_AVAILABLE/wg.example.test.conf" <<EOF
server {
    if (\$host = wg.example.test) {
        return 301 https://\$host\$request_uri;
    } # managed by Certbot
    listen 80;
    listen [::]:80;
    server_name wg.example.test;
    root $TEST_ROOT/www/wg.example.test;
    access_log $TEST_ROOT/www/wg.example.test/logs/access.log;
    error_log $TEST_ROOT/www/wg.example.test/logs/error.log;
    location / {
        proxy_pass http://127.0.0.1:9000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host \$host;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_connect_timeout 3600s;
        proxy_buffering off;
        client_max_body_size 0;
        proxy_intercept_errors on;
    }
    listen 443 ssl;
    listen [::]:443 ssl;
    # ssl_certificate $TEST_ROOT/certs/wg.example.test/fullchain.pem;
    # ssl_certificate_key $TEST_ROOT/certs/wg.example.test/privkey.pem;
    ssl_certificate $TEST_ROOT/certs/wg.example.test/fullchain.pem; # managed by Certbot
    ssl_certificate_key $TEST_ROOT/certs/wg.example.test/privkey.pem; # managed by Certbot
}
EOF
printf 'yes\n' | vhost_adopt wg.example.test || fail "adopt of the Certbot-touched proxy VHost should succeed"
grep -q 'managed by Certbot' "$NGINX_SITES_AVAILABLE/wg.example.test.conf" && fail "adopted config must not contain Certbot markers"
grep -q 'if (\$host' "$NGINX_SITES_AVAILABLE/wg.example.test.conf" && fail "adopted config must not contain the Certbot redirect block"
grep -q "proxy_pass http://127.0.0.1:9000;" "$NGINX_SITES_AVAILABLE/wg.example.test.conf" || fail "adopted config should keep the upstream"
grep -q 'http2 on;' "$NGINX_SITES_AVAILABLE/wg.example.test.conf" || fail "adopted config should use http2"
grep -q "ssl_certificate $TEST_ROOT/certs/wg.example.test/fullchain.pem;" "$NGINX_SITES_AVAILABLE/wg.example.test.conf" || fail "adopted config should keep the certificate path"
head -n 1 "$NGINX_SITES_AVAILABLE/wg.example.test.conf" | grep -q '^# NVM type: proxy$' || fail "adopted proxy config should carry the type marker"

# --- 3. Unrepresentable directives: refuse, then --force --------------
mkdir -p "$TEST_ROOT/www/extra.example.test/htmldocs" "$TEST_ROOT/www/extra.example.test/logs"
cat > "$NGINX_SITES_AVAILABLE/extra.example.test.conf" <<EOF
server {
    listen 80;
    server_name extra.example.test;
    root $TEST_ROOT/www/extra.example.test/htmldocs;
    access_log $TEST_ROOT/www/extra.example.test/logs/access.log;
    error_log $TEST_ROOT/www/extra.example.test/logs/error.log;
    location / { try_files \$uri \$uri/ =404; }
    location /api/ {
        proxy_pass http://127.0.0.1:8080;
    }
}
EOF
if printf 'yes\n' | vhost_adopt extra.example.test >/dev/null 2>&1; then
    fail "adopt must refuse a config with directives the stubs cannot represent"
fi
grep -q 'location /api/' "$NGINX_SITES_AVAILABLE/extra.example.test.conf" || fail "refused adopt must leave the config unchanged"
if printf 'yes\n' | vhost_adopt extra.example.test --force >/dev/null 2>&1; then
    :
else
    fail "adopt with --force should succeed after the warning"
fi
grep -q 'location /api/' "$NGINX_SITES_AVAILABLE/extra.example.test.conf" && fail "adopt with --force should drop the unrepresentable location"

# --- 4. Regenerate ------------------------------------------------------
vhost_create regen.example.test static
before="$(backup_count)"
regen_output="$(vhost_regenerate regen.example.test)" || fail "regenerate of an unchanged VHost should succeed"
printf '%s\n' "$regen_output" | grep -q 'already up to date' || fail "regenerate should report an unchanged VHost as up to date, got: $regen_output"
[[ "$(backup_count)" == "$before" ]] || fail "regenerate without changes must not create a backup"

# A hand edit is reverted by regenerate (diff first, confirm, backup).
printf '%s\n' '    # hand-written tweak' >> "$NGINX_SITES_AVAILABLE/regen.example.test.conf"
before="$(backup_count)"
printf 'yes\n' | vhost_regenerate regen.example.test || fail "regenerate of a changed VHost should succeed"
[[ "$(backup_count)" -gt "$before" ]] || fail "regenerate with changes should create a backup"
if grep -q 'hand-written tweak' "$NGINX_SITES_AVAILABLE/regen.example.test.conf"; then
    fail "regenerate should restore the stub version"
fi

# Regenerate --all: one changed, one unchanged.
vhost_create other.example.test static
printf '%s\n' '    # hand-written tweak' >> "$NGINX_SITES_AVAILABLE/other.example.test.conf"
all_output="$(printf 'yes\n' | vhost_regenerate --all)" || fail "regenerate --all should succeed"
printf '%s\n' "$all_output" | grep -q 'already up to date' || fail "regenerate --all should report unchanged VHosts, got: $all_output"
if grep -q 'hand-written tweak' "$NGINX_SITES_AVAILABLE/other.example.test.conf"; then
    fail "regenerate --all should restore the changed VHost"
fi

# --- 5. Delete ----------------------------------------------------------
vhost_create gone.example.test static
[[ -d "$TEST_ROOT/www/gone_example_test" ]] || fail "test VHost directory should exist before delete"
before="$(backup_count)"
delete_output="$(printf 'yes\n' | vhost_delete gone.example.test)" || fail "delete should succeed"
[[ "$(backup_count)" -gt "$before" ]] || fail "delete should create a backup"
[[ ! -e "$NGINX_SITES_AVAILABLE/gone.example.test.conf" ]] || fail "delete should remove the config"
[[ ! -e "$TEST_ROOT/www/gone_example_test" ]] || fail "delete should remove the site directory"
backup_dir="$(printf '%s\n' "$delete_output" | grep -o "$BACKUP_ROOT/gone.example.test-[0-9-]*" | head -n 1)"
[[ -n "$backup_dir" ]] || fail "delete should print its backup directory"
[[ -f "$backup_dir/gone.example.test.conf" ]] || fail "delete backup should contain the config"
[[ -f "$backup_dir/site.tar.gz" ]] || fail "delete backup should contain the site archive"

# Delete refuses unmanaged configs and cancelled deletes change nothing.
printf '%s\n' 'server { listen 80; server_name foreign.example.test; }' > "$NGINX_SITES_AVAILABLE/foreign.example.test.conf"
if printf 'yes\n' | vhost_delete foreign.example.test >/dev/null 2>&1; then
    fail "delete must refuse an unmanaged configuration"
fi
vhost_create keep.example.test static
if printf 'no\n' | vhost_delete keep.example.test >/dev/null 2>&1; then
    fail "a cancelled delete must not succeed"
fi
[[ -f "$NGINX_SITES_AVAILABLE/keep.example.test.conf" ]] || fail "a cancelled delete must leave the config"
[[ -d "$TEST_ROOT/www/keep_example_test" ]] || fail "a cancelled delete must leave the site directory"

# --- 6. CLI smoke test through the real entry point --------------------
# Symlink invocation must work (installer creates a CLI symlink).
ln -sf -- "$ROOT_DIR/bin/nginx-vhost-generator" "$TEST_ROOT/bin/nginx-vhost-generator"
cli_version="$("$TEST_ROOT/bin/nginx-vhost-generator" --version)" || fail "CLI --version via symlink should work"
printf '%s\n' "$cli_version" | grep -q "Nginx VHost Manager $(tr -d '[:space:]' < "$ROOT_DIR/VERSION")" || fail "CLI --version via symlink should print the version, got: $cli_version"

# Adopt via the CLI (piped confirmation).
mkdir -p "$TEST_ROOT/www/cli.example.test/htmldocs" "$TEST_ROOT/www/cli.example.test/logs"
cat > "$NGINX_SITES_AVAILABLE/cli.example.test.conf" <<EOF
server {
    listen 80;
    server_name cli.example.test;
    root $TEST_ROOT/www/cli.example.test/htmldocs;
    access_log $TEST_ROOT/www/cli.example.test/logs/access.log;
    error_log $TEST_ROOT/www/cli.example.test/logs/error.log;
    location / { try_files \$uri \$uri/ =404; }
}
EOF
printf 'yes\n' | "$ROOT_DIR/bin/nginx-vhost-generator" --adopt cli.example.test || fail "CLI --adopt should succeed"
head -n 1 "$NGINX_SITES_AVAILABLE/cli.example.test.conf" | grep -q '^# NVM type: static$' || fail "CLI --adopt should mark the config"

# Regenerate and delete via the CLI.
cli_regen="$("$ROOT_DIR/bin/nginx-vhost-generator" --regenerate cli.example.test)" || fail "CLI --regenerate should succeed"
printf '%s\n' "$cli_regen" | grep -q 'already up to date' || fail "CLI --regenerate should report up to date, got: $cli_regen"
printf 'yes\n' | "$ROOT_DIR/bin/nginx-vhost-generator" --delete cli.example.test || fail "CLI --delete should succeed"
[[ ! -e "$NGINX_SITES_AVAILABLE/cli.example.test.conf" ]] || fail "CLI --delete should remove the config"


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


# --- 11. Nested subdomain adopt (--parent) + delete safety -----------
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
vhost_adopt cms.dev.example.test laravel --parent dev.example.test --yes --force >/dev/null || fail "nested adopt should succeed"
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

# --- 14. Adopt detects / sets / clears local-only paths -------------
mkdir -p "$TEST_ROOT/www/health_example_test/logs"
cat > "$NGINX_SITES_AVAILABLE/health.example.test.conf" <<EOF
server {
    listen 80;
    server_name health.example.test;
    root $TEST_ROOT/www/health_example_test;
    access_log $TEST_ROOT/www/health_example_test/logs/access.log;
    error_log $TEST_ROOT/www/health_example_test/logs/error.log;
    location / {
        proxy_pass http://127.0.0.1:9010;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
    location = /healthz {
        allow 127.0.0.1;
        allow ::1;
        deny all;
        proxy_pass http://127.0.0.1:9010;
    }
}
EOF
vhost_adopt health.example.test proxy 127.0.0.1:9010 --yes --force >/dev/null || fail "adopt detecting local path should succeed"
grep -q '^# NVM local-path: /healthz$' "$NGINX_SITES_AVAILABLE/health.example.test.conf" || fail "adopt must record detected local path"
grep -q 'location = /healthz {' "$NGINX_SITES_AVAILABLE/health.example.test.conf" || fail "adopt must keep local-only location"
vhost_regenerate health.example.test --yes > "$TEST_ROOT/regen-health.out" 2>&1 || fail "regenerate after local-path adopt should succeed"
grep -q 'already up to date' "$TEST_ROOT/regen-health.out" || fail "regenerate must preserve adopted local path"

# Explicit --local-path on adopt sets the list; --no-local-paths clears.
mkdir -p "$TEST_ROOT/www/setlocal_example_test/logs"
cat > "$NGINX_SITES_AVAILABLE/setlocal.example.test.conf" <<EOF
server {
    listen 80;
    server_name setlocal.example.test;
    root $TEST_ROOT/www/setlocal_example_test;
    access_log $TEST_ROOT/www/setlocal_example_test/logs/access.log;
    error_log $TEST_ROOT/www/setlocal_example_test/logs/error.log;
    location / { proxy_pass http://127.0.0.1:9011; }
}
EOF
vhost_adopt setlocal.example.test proxy 127.0.0.1:9011 --local-path /healthz --yes --force >/dev/null || fail "adopt with --local-path should succeed"
grep -q 'location = /healthz {' "$NGINX_SITES_AVAILABLE/setlocal.example.test.conf" || fail "adopt --local-path must render"

mkdir -p "$TEST_ROOT/www/clearlocal_example_test/logs"
cat > "$NGINX_SITES_AVAILABLE/clearlocal.example.test.conf" <<EOF
server {
    listen 80;
    server_name clearlocal.example.test;
    root $TEST_ROOT/www/clearlocal_example_test;
    access_log $TEST_ROOT/www/clearlocal_example_test/logs/access.log;
    error_log $TEST_ROOT/www/clearlocal_example_test/logs/error.log;
    location / { proxy_pass http://127.0.0.1:9012; }
    location = /healthz {
        allow 127.0.0.1;
        deny all;
        proxy_pass http://127.0.0.1:9012;
    }
}
EOF
vhost_adopt clearlocal.example.test proxy 127.0.0.1:9012 --no-local-paths --yes --force >/dev/null || fail "adopt with --no-local-paths should succeed"
if grep -q 'location = /healthz' "$NGINX_SITES_AVAILABLE/clearlocal.example.test.conf"; then
    fail "--no-local-paths must clear local-only locations"
fi

# --- 15. Adopt detects allow/intercept/body/timeout/websockets/error -
mkdir -p "$TEST_ROOT/www/broker_example_test/logs"
cat > "$NGINX_SITES_AVAILABLE/broker.example.test.conf" <<EOF
server {
    listen 80;
    server_name broker.example.test;
    root $TEST_ROOT/www/broker_example_test;
    access_log off;
    error_log off;
    location = /oauth/callback {
        limit_except GET { deny all; }
        proxy_pass http://127.0.0.1:9015;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_intercept_errors off;
        client_max_body_size 10m;
        proxy_read_timeout 60s;
        proxy_send_timeout 60s;
        proxy_connect_timeout 60s;
    }
    location / { return 404; }
}
EOF
vhost_adopt broker.example.test proxy 127.0.0.1:9015 --yes --force >/dev/null || fail "adopt detecting broker options should succeed"
for marker in '# NVM allow: GET =/oauth/callback' '# NVM intercept-errors: off' '# NVM max-body-size: 10m' '# NVM proxy-timeout: 60' '# NVM websockets: off' '# NVM error-log: off'; do
    grep -q "^${marker}$" "$NGINX_SITES_AVAILABLE/broker.example.test.conf" || fail "adopt must record marker: $marker"
done
grep -q 'location / { return 404; }' "$NGINX_SITES_AVAILABLE/broker.example.test.conf" || fail "adopt must keep allow 404 main location"
vhost_regenerate broker.example.test --yes > "$TEST_ROOT/regen-broker.out" 2>&1 || fail "regenerate after broker adopt should succeed"
grep -q 'already up to date' "$TEST_ROOT/regen-broker.out" || fail "regenerate must preserve broker options"

printf '%s\n' 'VHost adopt/regenerate/delete integration tests passed.'
