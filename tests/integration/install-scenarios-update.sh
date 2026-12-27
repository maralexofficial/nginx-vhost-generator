#!/usr/bin/env bash
# Sourced scenario fragment; setup lives in the entry test.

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
printf '%s\n' "$update_output" | grep -q "$CURRENT_VERSION\+.* -> $NEXT_VERSION" || fail "update.sh should show old -> new version, got: $update_output"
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

# --- 3b2. update failure after the wipe restores the backup -------
# A special file in the source templates makes the copy fail after
# the program tree was wiped; rollback must restore the old version.
SRC_BAD="$TEST_ROOT/src-bad"
cp -a -- "$SRC_NEXT" "$SRC_BAD"
mkfifo "$SRC_BAD/src/templates/bad.stub"
export NVM_UPDATE_SOURCE_DIR="$SRC_BAD"
if bash "$ROOT_DIR/update.sh" >"$TEST_ROOT/update-bad.out" 2>&1; then
    fail "update.sh with a special file in the source must fail"
fi
grep -q 'was restored' "$TEST_ROOT/update-bad.out" || fail "failed update must report the rollback, got: $(<"$TEST_ROOT/update-bad.out")"
[[ "$(<"$INSTALL_DIR/VERSION")" == "$CURRENT_VERSION" ]] || fail "rolled-back update must restore version $CURRENT_VERSION"
"$BIN_DIR/nginx-vhost-generator" --version >/dev/null || fail "rolled-back CLI must respond"
export NVM_UPDATE_SOURCE_DIR="$ROOT_DIR"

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

# --- 6. bootstrap uninstall + foreign CLI file protection ---------
bash "$ROOT_DIR/migrate.sh" "$ROOT_DIR" || fail "migrate.sh should succeed before bootstrap uninstall"
rm -f -- "$BIN_DIR2/nginx-vhost-generator"
printf '%s\n' 'foreign tool, do not delete' > "$BIN_DIR2/nginx-vhost-generator"
bash "$ROOT_DIR/bootstrap.sh" uninstall --yes >"$TEST_ROOT/bootstrap-uninstall.out" 2>&1 \
    || fail "bash bootstrap.sh uninstall should succeed: $(<"$TEST_ROOT/bootstrap-uninstall.out")"
[[ ! -e "$INSTALL_DIR2" ]] || fail "bootstrap uninstall should remove the install directory"
[[ "$(<"$BIN_DIR2/nginx-vhost-generator")" == 'foreign tool, do not delete' ]] \
    || fail "uninstall must never delete a foreign file at the CLI path"
grep -q 'Foreign file at CLI path left untouched' "$TEST_ROOT/bootstrap-uninstall.out" \
    || fail "uninstall must report the foreign CLI file"
