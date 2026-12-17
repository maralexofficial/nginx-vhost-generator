#!/usr/bin/env bash
# Sourced scenario fragment; setup lives in the entry test.

# --- Embedded bootstrap hashes must match the shipped helpers --------
for script in bootstrap.sh; do
    for helper in release-channel release-fetch release-dev-clone; do
        var="NVM_$(printf '%s' "$helper" | tr 'a-z-' 'A-Z_')_SHA256"
        embedded="$(sed -n "s/.*$var=\"\([0-9a-f]*\)\".*/\1/p" "$ROOT_DIR/$script" | head -n 1)"
        actual="$(sha256sum "$ROOT_DIR/bootstrap/$helper.sh" | awk '{print $1}')"
        [[ "$embedded" == "$actual" ]] \
            || fail "$script embedded hash for $helper.sh is stale"
    done
done

# --- Help and removed positional ref ----------------------------------
bash "$ROOT_DIR/bootstrap.sh" --help > "$TEST_ROOT/install-help.out"
assert_contains "$TEST_ROOT/install-help.out" '--channel stable' 'bootstrap help documents stable'
assert_contains "$TEST_ROOT/install-help.out" '--version vX.Y.Z' 'bootstrap help documents pinning'
# Piped install/update alone must refuse and point at the bootstrap.
for script in install.sh update.sh; do
    if cat "$ROOT_DIR/$script" | bash >"$TEST_ROOT/piped-$script.out" 2>&1; then
        fail "piped $script alone must refuse"
    fi
    assert_contains "$TEST_ROOT/piped-$script.out" 'bootstrap.sh' "piped $script points at bootstrap"
done
bash "$ROOT_DIR/update.sh" --help > "$TEST_ROOT/update-help.out"
assert_contains "$TEST_ROOT/update-help.out" '--allow-downgrade' 'update help documents downgrade guard'
if bash "$ROOT_DIR/update.sh" main >"$TEST_ROOT/positional.out" 2>&1; then
    fail 'positional update ref must be refused'
fi
assert_contains "$TEST_ROOT/positional.out" 'Positional refs are not accepted' \
    'positional ref refusal explains the replacement'

# --- Local checkout install records channel=local ----------------------
set_sandbox local
bash "$ROOT_DIR/install.sh" >"$TEST_ROOT/local-install.out" 2>&1 \
    || fail "local install should succeed: $(<"$TEST_ROOT/local-install.out")"
assert_contains "$INSTALL_DIR/.nvm-install" 'channel=local' 'local marker channel'
assert_contains "$INSTALL_DIR/.nvm-install" "version=$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")" 'local marker version'

# --- Piped stable install into an empty tree ---------------------------
set_sandbox stable
set_release 0.4.0
cat "$ROOT_DIR/bootstrap.sh" | bash -s -- install >"$TEST_ROOT/stable-install.out" 2>&1 \
    || fail "piped stable install should succeed: $(<"$TEST_ROOT/stable-install.out")"
[[ "$(<"$INSTALL_DIR/VERSION")" == 0.4.0 ]] || fail 'stable install version'
assert_contains "$INSTALL_DIR/.nvm-install" 'channel=stable' 'stable marker channel'
assert_contains "$INSTALL_DIR/.nvm-install" 'tag=v0.4.0' 'stable marker tag'
[[ -f "$INSTALL_DIR/bootstrap/release-channel.sh" ]] || fail 'installed release helper missing'
[[ -f "$INSTALL_DIR/bootstrap/release-fetch.sh" ]] || fail 'installed release fetch helper missing'
[[ -f "$INSTALL_DIR/bootstrap/release-dev-clone.sh" ]] || fail 'installed release dev-clone helper missing'
[[ -f "$INSTALL_DIR/bootstrap/installer-common.sh" ]] || fail 'installed installer helper missing'
[[ -x "$INSTALL_DIR/bin/nginx-vhost-generator" ]] || fail 'installed CLI not executable'
[[ -L "$BIN_DIR/nginx-vhost-generator" ]] || fail 'CLI symlink missing'
[[ "$(stat -c '%a' "$CONFIG_DIR/.env")" == 600 ]] || fail '.env must be 0600'
"$BIN_DIR/nginx-vhost-generator" --version | grep -q '^Nginx VHost Manager 0.4.0$' \
    || fail 'installed CLI --version via symlink'
"$BIN_DIR/nginx-vhost-generator" --list >/dev/null || fail 'installed CLI --list'
assert_contains "$MOCK_CURL_LOG" '/bootstrap/release-channel.sh' 'piped loader downloads helper'
assert_contains "$MOCK_CURL_LOG" '/bootstrap/release-fetch.sh' 'piped loader downloads fetch helper'
assert_contains "$MOCK_CURL_LOG" '/bootstrap/release-dev-clone.sh' 'piped loader downloads dev-clone helper'
assert_contains "$MOCK_CURL_LOG" '/releases/latest' 'stable install resolves latest'
assert_contains "$MOCK_CURL_LOG" '/releases/download/v0.4.0/SHA256SUMS' 'stable install downloads sums'
assert_not_contains "$MOCK_CURL_LOG" '/archive/' 'stable install never downloads a branch'

# --- Stable update from the installed tree -----------------------------
printf '%s\n' '# local customization' >> "$INSTALL_DIR/src/templates/static.http.stub"
printf 'CLOUDFLARE_API_TOKEN=%s\n' 'fixture-token' > "$CONFIG_DIR/.env"
chmod 0600 "$CONFIG_DIR/.env"
set_release 0.4.1 ok '# upstream change in 0.4.1'
bash "$INSTALL_DIR/bootstrap.sh" update >"$TEST_ROOT/stable-update.out" 2>&1 \
    || fail "stable update should succeed: $(<"$TEST_ROOT/stable-update.out")"
[[ "$(<"$INSTALL_DIR/VERSION")" == 0.4.1 ]] || fail 'stable update version'
assert_contains "$INSTALL_DIR/.nvm-install" 'tag=v0.4.1' 'updated marker tag'
grep -q 'local customization' "$INSTALL_DIR/src/templates/static.http.stub" \
    || fail 'edited stub must be preserved'
grep -q 'upstream change in 0.4.1' "$INSTALL_DIR/src/templates/static.http.stub.new" \
    || fail 'new edited-stub version must land as .stub.new'
grep -q 'upstream change in 0.4.1' "$INSTALL_DIR/src/templates/proxy.http.stub" \
    || fail 'untouched stub must be replaced'
grep -q '^CLOUDFLARE_API_TOKEN=fixture-token$' "$CONFIG_DIR/.env" || fail '.env must be preserved'
[[ "$(stat -c '%a' "$CONFIG_DIR/.env")" == 600 ]] || fail '.env mode must stay 0600'
[[ "$(backup_count)" == 1 ]] || fail 'stable update must create one backup'

# --- Stable no-op still downloads and verifies first -------------------
set_release 0.4.1
update_output="$(bash "$INSTALL_DIR/bootstrap.sh" update)" || fail 'stable no-op should succeed'
printf '%s\n' "$update_output" | grep -q 'already up to date' || fail 'stable no-op message'
assert_contains "$MOCK_CURL_LOG" '/releases/latest' 'no-op still resolves latest'
assert_contains "$MOCK_CURL_LOG" '/SHA256SUMS' 'no-op still verifies checksum'
[[ "$(backup_count)" == 1 ]] || fail 'no-op must not create a backup'

