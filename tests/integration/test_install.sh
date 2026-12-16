#!/usr/bin/env bash
set -Eeuo pipefail

# Integration test for install.sh / update.sh / migrate.sh /
# uninstall.sh. Runs against sandboxed directories (NVM_* overrides)
# with mocked apt-get, nginx and systemctl. Requires root (like the
# other integration tests): the installer creates root-owned
# directories and the CLI requires root for system changes.

# shellcheck source=helper.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
test_init_root
test_fake_nginx_systemctl
cat > "$TEST_ROOT/bin/apt-get" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "apt-get $*" >> "$FAKE_APT_LOG"
if [[ "$1" == install ]]; then
    # Simulate a successful install: provide the binary of the
    # installed package (package names match binary names here).
    pkg="${3:-}"
    if [[ -n "$pkg" ]]; then
        printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE_BIN/$pkg"
        chmod +x "$FAKE_BIN/$pkg"
    fi
fi
exit 0
SH
chmod +x "$TEST_ROOT/bin/apt-get"
test_export_sandbox_env
# Deterministic dependency preconditions: exclude /usr/sbin (real
# logrotate/nginx may live there) and provide a fake logrotate, a
# hard requirement like nginx. Certbot stays missing (optional).
export PATH="$TEST_ROOT/bin:/usr/bin:/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_ROOT/bin/logrotate"
chmod +x "$TEST_ROOT/bin/logrotate"
CURRENT_VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
NEXT_VERSION="$(printf '%s' "$CURRENT_VERSION" | awk -F. '{printf "%d.%d.0", $1, $2 + 1}')"
export FAKE_BIN="$TEST_ROOT/bin"
export FAKE_APT_LOG="$TEST_ROOT/apt.log"

INSTALL_DIR="$TEST_ROOT/opt/nginx-vhost-generator"
BIN_DIR="$TEST_ROOT/usr/local/bin"
CONFIG_DIR="$TEST_ROOT/etc/nginx-vhost-generator"
export NVM_INSTALL_DIR="$INSTALL_DIR"
export NVM_BIN_DIR="$BIN_DIR"
export NVM_CONFIG_DIR="$CONFIG_DIR"
export NVM_TEST_INSTALL=true
export NVM_TEST_UPDATE=true

# --- 1. Fresh install from the local checkout -------------------------
# No terminal and no NVM_AUTO_INSTALL_DEPS: hard requirements
# (nginx, logrotate) are present; missing optional Certbot is
# warned about, never installed silently, and the install succeeds.
install_output="$(bash "$ROOT_DIR/install.sh")" || fail "install.sh should succeed"
printf '%s\n' "$install_output" | grep -q 'Continuing without Certbot' || fail "install.sh should warn about the missing Certbot, got: $install_output"
printf '%s\n' "$install_output" | grep -q 'Continuing without logrotate' && fail "install.sh must not treat logrotate as optional, got: $install_output"
[[ ! -s "$FAKE_APT_LOG" ]] || fail "install.sh must not call APT without a terminal and without NVM_AUTO_INSTALL_DEPS"
[[ -x "$INSTALL_DIR/bin/nginx-vhost-generator" ]] || fail "installed CLI should exist and be executable"
[[ -f "$INSTALL_DIR/VERSION" ]] || fail "installed VERSION should exist"
[[ "$(<"$INSTALL_DIR/VERSION")" == "$CURRENT_VERSION" ]] || fail "installed version should be $CURRENT_VERSION"
[[ -f "$INSTALL_DIR/.nvm-install" ]] || fail "ownership marker should exist"
[[ "$(stat -c '%a' "$INSTALL_DIR/.nvm-install")" == 600 ]] || fail "ownership marker should be 0600"
[[ -f "$INSTALL_DIR/.stub-manifest" ]] || fail "stub manifest should exist"
grep -q 'static.http.stub' "$INSTALL_DIR/.stub-manifest" || fail "stub manifest should list the stubs"
[[ -L "$BIN_DIR/nginx-vhost-generator" ]] || fail "CLI symlink should exist"
[[ -L "$BIN_DIR/nginx-vhost-generator-uninstall" ]] || fail "uninstall symlink should exist"
[[ -d "$CONFIG_DIR" ]] || fail "config directory should exist"
[[ "$(stat -c '%a' "$CONFIG_DIR")" == 700 ]] || fail "config directory should be 0700"
[[ -f "$CONFIG_DIR/.env" ]] || fail ".env should be created from the template"
[[ "$(stat -c '%a' "$CONFIG_DIR/.env")" == 600 ]] || fail ".env should be 0600"
[[ -d "$CONFIG_DIR/stubs/locations" ]] || fail "installer should create the custom stubs directory"
[[ "$(stat -c '%a' "$CONFIG_DIR/stubs")" == 700 ]] || fail "custom stubs directory should be 0700"
env -u NVM_STUBS_DIR "$BIN_DIR/nginx-vhost-generator" --list-stubs >/dev/null \
    || fail "installed CLI --list-stubs should work"
[[ -f "$LOGROTATE_CONFIG" ]] || fail "install.sh should ensure the logrotate rule"
"$BIN_DIR/nginx-vhost-generator" --version | grep -q "^Nginx VHost Manager $CURRENT_VERSION$" || fail "installed CLI --version via symlink should work"
"$BIN_DIR/nginx-vhost-generator" --list >/dev/null || fail "installed CLI --list should work"

# --- 1b. NVM_AUTO_INSTALL_DEPS installs missing deps unattended -----
INSTALL_DIR3="$TEST_ROOT/opt3/nginx-vhost-generator"
BIN_DIR3="$TEST_ROOT/usr3/local/bin"
CONFIG_DIR3="$TEST_ROOT/etc3/nginx-vhost-generator"
export NVM_INSTALL_DIR="$INSTALL_DIR3"
export NVM_BIN_DIR="$BIN_DIR3"
export NVM_CONFIG_DIR="$CONFIG_DIR3"
export NVM_AUTO_INSTALL_DEPS=true
rm -f -- "$TEST_ROOT/bin/logrotate"
bash "$ROOT_DIR/install.sh" || fail "install.sh with NVM_AUTO_INSTALL_DEPS should succeed"
grep -q 'apt-get install --yes logrotate' "$FAKE_APT_LOG" || fail "NVM_AUTO_INSTALL_DEPS must install the missing logrotate from APT"
grep -q 'apt-get install --yes certbot' "$FAKE_APT_LOG" || fail "NVM_AUTO_INSTALL_DEPS must install the missing Certbot from APT"
[[ -x "$FAKE_BIN/logrotate" ]] || fail "auto-install must provide the logrotate binary"
[[ -x "$FAKE_BIN/certbot" ]] || fail "auto-install must provide the certbot binary"
[[ -f "$LOGROTATE_CONFIG" ]] || fail "auto-install must still ensure the logrotate rule"
"$BIN_DIR3/nginx-vhost-generator" --version | grep -q "^Nginx VHost Manager $CURRENT_VERSION$" || fail "auto-installed CLI --version should work"
unset NVM_AUTO_INSTALL_DEPS
export NVM_INSTALL_DIR="$INSTALL_DIR"
export NVM_BIN_DIR="$BIN_DIR"
export NVM_CONFIG_DIR="$CONFIG_DIR"

# Re-running install.sh must be refused.
if bash "$ROOT_DIR/install.sh" >/dev/null 2>&1; then
    fail "install.sh must refuse an existing installation"
fi

apt_log_lines() {
    if [[ -f "$FAKE_APT_LOG" ]]; then
        wc -l < "$FAKE_APT_LOG" | tr -d ' '
    else
        printf '0'
    fi
}

# --- 1c. install.sh without nginx: the gate aborts before the
# first write, and nothing is left behind, so install.sh can simply
# be re-run after nginx is installed manually.
INSTALL_DIR4="$TEST_ROOT/opt4/nginx-vhost-generator"
BIN_DIR4="$TEST_ROOT/usr4/local/bin"
CONFIG_DIR4="$TEST_ROOT/etc4/nginx-vhost-generator"
export NVM_INSTALL_DIR="$INSTALL_DIR4"
export NVM_BIN_DIR="$BIN_DIR4"
export NVM_CONFIG_DIR="$CONFIG_DIR4"
mv -- "$TEST_ROOT/bin/nginx" "$TEST_ROOT/bin/nginx.disabled"
apt_before="$(apt_log_lines)"
if bash "$ROOT_DIR/install.sh" >"$TEST_ROOT/install-no-nginx.out" 2>&1; then
    fail "install.sh without nginx must abort"
fi
grep -q 'Aborting: nginx is not installed' "$TEST_ROOT/install-no-nginx.out" || fail "install.sh without nginx must print the abort message, got: $(<"$TEST_ROOT/install-no-nginx.out")"
grep -q 'Install nginx first' "$TEST_ROOT/install-no-nginx.out" || fail "install.sh without nginx must tell the user to install nginx first and re-run"
[[ ! -e "$INSTALL_DIR4" ]] || fail "aborted install must not create the install directory"
[[ ! -e "$BIN_DIR4/nginx-vhost-generator" ]] || fail "aborted install must not create the CLI symlink"
[[ ! -e "$CONFIG_DIR4" ]] || fail "aborted install must not create the config directory"
[[ "$(apt_log_lines)" == "$apt_before" ]] || fail "aborted install must not call APT"
mv -- "$TEST_ROOT/bin/nginx.disabled" "$TEST_ROOT/bin/nginx"
bash "$ROOT_DIR/install.sh" || fail "install.sh must succeed after nginx is installed manually"
[[ -f "$INSTALL_DIR4/.nvm-install" ]] || fail "install after manual nginx install must write the ownership marker"
"$BIN_DIR4/nginx-vhost-generator" --version | grep -q "^Nginx VHost Manager $CURRENT_VERSION$" || fail "install after manual nginx install must provide a working CLI"
export NVM_INSTALL_DIR="$INSTALL_DIR"
export NVM_BIN_DIR="$BIN_DIR"
export NVM_CONFIG_DIR="$CONFIG_DIR"


# --- 1c2. install.sh without logrotate: hard gate aborts before
# the first write, like nginx.
INSTALL_DIR4B="$TEST_ROOT/opt4b/nginx-vhost-generator"
export NVM_INSTALL_DIR="$INSTALL_DIR4B"
export NVM_BIN_DIR="$TEST_ROOT/usr4b/local/bin"
export NVM_CONFIG_DIR="$TEST_ROOT/etc4b/nginx-vhost-generator"
mv -- "$TEST_ROOT/bin/logrotate" "$TEST_ROOT/bin/logrotate.disabled"
apt_before="$(apt_log_lines)"
if bash "$ROOT_DIR/install.sh" >"$TEST_ROOT/install-no-logrotate.out" 2>&1; then
    fail "install.sh without logrotate must abort"
fi
grep -q 'Aborting: logrotate is not installed' "$TEST_ROOT/install-no-logrotate.out" || fail "install.sh without logrotate must print the abort message, got: $(<"$TEST_ROOT/install-no-logrotate.out")"
[[ ! -e "$INSTALL_DIR4B" ]] || fail "aborted install (logrotate) must not create the install directory"
[[ "$(apt_log_lines)" == "$apt_before" ]] || fail "aborted install (logrotate) must not call APT"
mv -- "$TEST_ROOT/bin/logrotate.disabled" "$TEST_ROOT/bin/logrotate"
bash "$ROOT_DIR/install.sh" || fail "install.sh must succeed after logrotate is installed manually"
[[ -f "$INSTALL_DIR4B/.nvm-install" ]] || fail "install after manual logrotate install must write the marker"
export NVM_INSTALL_DIR="$INSTALL_DIR"
export NVM_BIN_DIR="$BIN_DIR"
export NVM_CONFIG_DIR="$CONFIG_DIR"

# --- 1d. NVM_AUTO_INSTALL_DEPS installs nginx without asking -----
INSTALL_DIR5="$TEST_ROOT/opt5/nginx-vhost-generator"
BIN_DIR5="$TEST_ROOT/usr5/local/bin"
CONFIG_DIR5="$TEST_ROOT/etc5/nginx-vhost-generator"
export NVM_INSTALL_DIR="$INSTALL_DIR5"
export NVM_BIN_DIR="$BIN_DIR5"
export NVM_CONFIG_DIR="$CONFIG_DIR5"
mv -- "$TEST_ROOT/bin/nginx" "$TEST_ROOT/bin/nginx.disabled"
export NVM_AUTO_INSTALL_DEPS=true
bash "$ROOT_DIR/install.sh" || fail "install.sh with NVM_AUTO_INSTALL_DEPS must succeed without nginx"
unset NVM_AUTO_INSTALL_DEPS
grep -q 'apt-get install --yes nginx' "$FAKE_APT_LOG" || fail "NVM_AUTO_INSTALL_DEPS must install the missing nginx from APT"
[[ -x "$FAKE_BIN/nginx" ]] || fail "auto-install must provide the nginx binary"
[[ -f "$INSTALL_DIR5/.nvm-install" ]] || fail "auto-installed ownership marker should exist"
"$BIN_DIR5/nginx-vhost-generator" --version | grep -q "^Nginx VHost Manager $CURRENT_VERSION$" || fail "auto-installed CLI --version should work"
export NVM_INSTALL_DIR="$INSTALL_DIR"
export NVM_BIN_DIR="$BIN_DIR"
export NVM_CONFIG_DIR="$CONFIG_DIR"

# --- 2. update.sh: no-op when current ---------------------------------
export NVM_UPDATE_SOURCE_DIR="$ROOT_DIR"
update_output="$(bash "$ROOT_DIR/update.sh")" || fail "update.sh should succeed when up to date"
printf '%s\n' "$update_output" | grep -q 'already up to date' || fail "update.sh should report up to date, got: $update_output"

# --- 3. update.sh: upgrade to next minor, stub preservation --------
# A custom stub in the configuration tree must survive the update
# byte-identical (updates never overwrite custom stubs).
printf '%s\n' '# operator custom stub, do not touch' > "$CONFIG_DIR/stubs/keep.http.stub"
custom_stub_sum="$(sha256sum -- "$CONFIG_DIR/stubs/keep.http.stub" | awk '{print $1}')"
# Locally edit an installed stub, and ship a different change for the
# same stub plus a change for an untouched stub in the next source.
printf '%s\n' '# local customization' >> "$INSTALL_DIR/src/templates/static.http.stub"
SRC_NEXT="$TEST_ROOT/src-next"
cp -a -- "$ROOT_DIR" "$SRC_NEXT"
rm -rf -- "$SRC_NEXT/.git"
printf '%s\n' "$NEXT_VERSION" > "$SRC_NEXT/VERSION"
printf '%s\n' '# upstream change in next version' >> "$SRC_NEXT/src/templates/static.http.stub"
printf '%s\n' '# upstream change in next version' >> "$SRC_NEXT/src/templates/proxy.http.stub"
export NVM_UPDATE_SOURCE_DIR="$SRC_NEXT"
update_output="$(bash "$ROOT_DIR/update.sh")" || fail "update.sh to next version should succeed"
printf '%s\n' "$update_output" | grep -q "$CURRENT_VERSION -> $NEXT_VERSION" || fail "update.sh should show old -> new version, got: $update_output"
[[ "$(<"$INSTALL_DIR/VERSION")" == "$NEXT_VERSION" ]] || fail "installed version should be $NEXT_VERSION after update"
[[ -d "$INSTALL_DIR/backup" ]] || fail "update.sh should create a backup directory"
backup_tar="$(find "$INSTALL_DIR/backup" -name install.tar.gz | head -n 1)"
[[ -n "$backup_tar" ]] || fail "update.sh should back up the previous installation"
grep -q 'local customization' "$INSTALL_DIR/src/templates/static.http.stub" || fail "a user-edited stub must be kept by update.sh"
[[ -f "$INSTALL_DIR/src/templates/static.http.stub.new" ]] || fail "the new version of an edited stub must be installed as .stub.new"
grep -q 'upstream change in next version' "$INSTALL_DIR/src/templates/static.http.stub.new" || fail ".stub.new should contain the new stub version"
grep -q 'upstream change in next version' "$INSTALL_DIR/src/templates/proxy.http.stub" || fail "an untouched stub must be replaced by the new version"
[[ "$(sha256sum -- "$CONFIG_DIR/stubs/keep.http.stub" | awk '{print $1}')" == "$custom_stub_sum" ]] \
    || fail "update.sh must never overwrite custom stubs"
"$BIN_DIR/nginx-vhost-generator" --version | grep -q "^Nginx VHost Manager $NEXT_VERSION$" || fail "updated CLI --version should report $NEXT_VERSION"

# Downgrade is refused, then allowed explicitly.
export NVM_UPDATE_SOURCE_DIR="$ROOT_DIR"
if bash "$ROOT_DIR/update.sh" >/dev/null 2>&1; then
    fail "update.sh must refuse a downgrade without --allow-downgrade"
fi
bash "$ROOT_DIR/update.sh" --allow-downgrade || fail "update.sh --allow-downgrade should succeed"
[[ "$(<"$INSTALL_DIR/VERSION")" == "$CURRENT_VERSION" ]] || fail "installed version should be $CURRENT_VERSION after the allowed downgrade"

# --- 3b. update.sh with nginx missing: the gate aborts the update
# before the backup, and the installed version is left untouched.
# The update can simply be re-run after nginx is installed manually.
backups_before="$(find "$INSTALL_DIR/backup" -mindepth 1 -maxdepth 1 -type d | sort)"
mv -- "$TEST_ROOT/bin/nginx" "$TEST_ROOT/bin/nginx.disabled"
export NVM_UPDATE_SOURCE_DIR="$SRC_NEXT"
if bash "$ROOT_DIR/update.sh" >"$TEST_ROOT/update-no-nginx.out" 2>&1; then
    fail "update.sh without nginx must abort"
fi
grep -q 'Aborting: nginx is not installed' "$TEST_ROOT/update-no-nginx.out" || fail "update.sh without nginx must print the abort message, got: $(<"$TEST_ROOT/update-no-nginx.out")"
grep -q 'Install nginx first' "$TEST_ROOT/update-no-nginx.out" || fail "update.sh without nginx must tell the user to install nginx first and re-run"
[[ "$(<"$INSTALL_DIR/VERSION")" == "$CURRENT_VERSION" ]] || fail "aborted update must leave the installed version at $CURRENT_VERSION"
backups_after="$(find "$INSTALL_DIR/backup" -mindepth 1 -maxdepth 1 -type d | sort)"
[[ "$backups_before" == "$backups_after" ]] || fail "aborted update must not create a backup"
mv -- "$TEST_ROOT/bin/nginx.disabled" "$TEST_ROOT/bin/nginx"
update_output="$(bash "$ROOT_DIR/update.sh")" || fail "update.sh must succeed after nginx is installed manually"
[[ "$(<"$INSTALL_DIR/VERSION")" == "$NEXT_VERSION" ]] || fail "installed version should be $NEXT_VERSION after the update with nginx"
export NVM_UPDATE_SOURCE_DIR="$ROOT_DIR"
bash "$ROOT_DIR/update.sh" --allow-downgrade || fail "update.sh --allow-downgrade should succeed after the nginx-less update"
[[ "$(<"$INSTALL_DIR/VERSION")" == "$CURRENT_VERSION" ]] || fail "installed version should be $CURRENT_VERSION after the allowed downgrade"

# --- 3c. migrate.sh with nginx missing: the gate aborts before
# anything is moved or copied.
INSTALL_DIR6="$TEST_ROOT/opt6/nginx-vhost-generator"
BIN_DIR6="$TEST_ROOT/usr6/local/bin"
CONFIG_DIR6="$TEST_ROOT/etc6/nginx-vhost-generator"
export NVM_INSTALL_DIR="$INSTALL_DIR6"
export NVM_BIN_DIR="$BIN_DIR6"
export NVM_CONFIG_DIR="$CONFIG_DIR6"
mv -- "$TEST_ROOT/bin/nginx" "$TEST_ROOT/bin/nginx.disabled"
if bash "$ROOT_DIR/migrate.sh" "$ROOT_DIR" >"$TEST_ROOT/migrate-no-nginx.out" 2>&1; then
    fail "migrate.sh without nginx must abort"
fi
grep -q 'Aborting: nginx is not installed' "$TEST_ROOT/migrate-no-nginx.out" || fail "migrate.sh without nginx must print the abort message, got: $(<"$TEST_ROOT/migrate-no-nginx.out")"
grep -q 'Install nginx first' "$TEST_ROOT/migrate-no-nginx.out" || fail "migrate.sh without nginx must tell the user to install nginx first and re-run"
[[ ! -e "$INSTALL_DIR6" ]] || fail "aborted migrate must not create the install directory"
[[ ! -e "$BIN_DIR6/nginx-vhost-generator" ]] || fail "aborted migrate must not create the CLI symlink"
[[ ! -e "$CONFIG_DIR6" ]] || fail "aborted migrate must not create the config directory"
mv -- "$TEST_ROOT/bin/nginx.disabled" "$TEST_ROOT/bin/nginx"

# --- 4. migrate.sh into a second sandbox ------------------------------
INSTALL_DIR2="$TEST_ROOT/opt2/nginx-vhost-generator"
BIN_DIR2="$TEST_ROOT/usr2/local/bin"
CONFIG_DIR2="$TEST_ROOT/etc2/nginx-vhost-generator"
export NVM_INSTALL_DIR="$INSTALL_DIR2"
export NVM_BIN_DIR="$BIN_DIR2"
export NVM_CONFIG_DIR="$CONFIG_DIR2"
mkdir -p "$CONFIG_DIR2"
printf '%s\n' 'CLOUDFLARE_API_TOKEN=existing-token' > "$CONFIG_DIR2/.env"
chmod 0600 "$CONFIG_DIR2/.env"
bash "$ROOT_DIR/migrate.sh" "$ROOT_DIR" || fail "migrate.sh should succeed"
[[ -x "$INSTALL_DIR2/bin/nginx-vhost-generator" ]] || fail "migrated CLI should exist"
[[ "$(<"$INSTALL_DIR2/VERSION")" == "$CURRENT_VERSION" ]] || fail "migrated version should be $CURRENT_VERSION"
[[ "$(<"$CONFIG_DIR2/.env")" == 'CLOUDFLARE_API_TOKEN=existing-token' ]] || fail "migrate.sh must leave an existing .env untouched"
if bash "$ROOT_DIR/migrate.sh" "$ROOT_DIR" >/dev/null 2>&1; then
    fail "migrate.sh must refuse an existing installation"
fi

# --- 5. uninstall.sh (keeps config and VHosts) ------------------------
# A live VHost must survive uninstalling the tool.
mkdir -p "$NGINX_SITES_AVAILABLE" "$TEST_ROOT/www/keep_example_test"
printf '%s\n' 'server { listen 80; server_name keep.example.test; }' > "$NGINX_SITES_AVAILABLE/keep.example.test.conf"
bash "$ROOT_DIR/uninstall.sh" --yes || fail "uninstall.sh should succeed"
[[ ! -e "$INSTALL_DIR2" ]] || fail "uninstall.sh should remove the install directory"
[[ ! -e "$BIN_DIR2/nginx-vhost-generator" ]] || fail "uninstall.sh should remove the CLI symlink"
[[ -d "$CONFIG_DIR2" ]] || fail "uninstall.sh should keep the config directory without --purge"
[[ -f "$NGINX_SITES_AVAILABLE/keep.example.test.conf" ]] || fail "uninstall.sh must never remove VHost configurations"
[[ -d "$TEST_ROOT/www/keep_example_test" ]] || fail "uninstall.sh must never remove site directories"

# Reinstall via migrate, then purge.
bash "$ROOT_DIR/migrate.sh" "$ROOT_DIR" || fail "migrate.sh should succeed again after uninstall"
bash "$ROOT_DIR/uninstall.sh" --purge --yes || fail "uninstall.sh --purge should succeed"
[[ ! -e "$INSTALL_DIR2" ]] || fail "uninstall --purge should remove the install directory"
[[ ! -e "$CONFIG_DIR2" ]] || fail "uninstall --purge should remove the config directory"
[[ -f "$NGINX_SITES_AVAILABLE/keep.example.test.conf" ]] || fail "uninstall --purge must still never remove VHost configurations"

printf '%s\n' 'Installer/updater/migration/uninstaller integration tests passed.'
