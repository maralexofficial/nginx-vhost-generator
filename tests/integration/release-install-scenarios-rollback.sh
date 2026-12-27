#!/usr/bin/env bash
# Sourced scenario fragment; setup lives in the entry test.

# --- Pinned rollback: downgrade guard, then explicit allow -------------
set_release 0.4.0
if bash "$INSTALL_DIR/bootstrap.sh" update --version v0.4.0 >"$TEST_ROOT/downgrade.out" 2>&1; then
    fail 'pinned downgrade without --allow-downgrade must be refused'
fi
[[ "$(<"$INSTALL_DIR/VERSION")" == 0.4.1 ]] || fail 'refused downgrade changes nothing'
bash "$INSTALL_DIR/bootstrap.sh" update --version v0.4.0 --allow-downgrade \
    >"$TEST_ROOT/rollback.out" 2>&1 \
    || fail "pinned rollback should succeed: $(<"$TEST_ROOT/rollback.out")"
[[ "$(<"$INSTALL_DIR/VERSION")" == 0.4.0 ]] || fail 'pinned rollback version'
assert_contains "$MOCK_CURL_LOG" '/releases/tags/v0.4.0' 'pinned update uses tag endpoint'

# --- Dev update: local clone pull, same-version commit update ----------
# Bare origin + clone carrying the payload tree at version 0.4.2-dev.
DEV_ORIGIN="$TEST_ROOT/dev-origin.git"
DEV_CLONE="$TEST_ROOT/dev-clone"
git init -q --bare -b main "$DEV_ORIGIN"
git clone -q "$DEV_ORIGIN" "$DEV_CLONE" 2>/dev/null
make_payload_tree() {
    rm -rf -- "$DEV_CLONE"/{bin,bootstrap,docs,src}
    cp -a -- "$ROOT_DIR/bin" "$ROOT_DIR/bootstrap" "$ROOT_DIR/docs" "$ROOT_DIR/src" "$DEV_CLONE/"
    cp -a -- "$ROOT_DIR"/{bootstrap.sh,install.sh,update.sh,migrate.sh,uninstall.sh,.env.example,CHANGELOG.md,LICENSE,README.md} "$DEV_CLONE/"
    printf '%s\n' "$1" > "$DEV_CLONE/VERSION"
    printf '%s\n' "$2" > "$DEV_CLONE/.payload-revision"
    git -C "$DEV_CLONE" add -A
    git -C "$DEV_CLONE" -c user.email=t@t -c user.name=t commit -qm "payload $1 $2"
    git -C "$DEV_CLONE" push -q origin main
}
make_payload_tree 0.4.2-dev one
: > "$MOCK_CURL_LOG"
bash "$DEV_CLONE/bootstrap.sh" update --channel dev >"$TEST_ROOT/dev-update.out" 2>&1 \
    || fail "dev update should succeed: $(<"$TEST_ROOT/dev-update.out")"
assert_contains "$TEST_ROOT/dev-update.out" 'Dev channel' 'dev update warns'
assert_contains "$TEST_ROOT/dev-update.out" "0.4.2-dev+$(git -C "$DEV_CLONE" rev-parse --short=8 HEAD)" 'dev update shows version with commit'
[[ "$(<"$INSTALL_DIR/VERSION")" == 0.4.2-dev ]] || fail 'dev update version'
assert_contains "$INSTALL_DIR/.nvm-install" 'channel=dev' 'dev marker channel'
assert_contains "$INSTALL_DIR/.nvm-install" 'ref=main' 'dev marker ref'
assert_contains "$INSTALL_DIR/.nvm-install" "commit=$(git -C "$DEV_CLONE" rev-parse HEAD)" 'dev marker commit'
assert_not_contains "$MOCK_CURL_LOG" '/archive/' 'dev update downloads no archive'

# Same version, new commit: a real update, not a no-op.
make_payload_tree 0.4.2-dev two
bash "$DEV_CLONE/bootstrap.sh" update --channel dev >"$TEST_ROOT/dev-same.out" 2>&1 \
    || fail "same-version dev update should succeed: $(<"$TEST_ROOT/dev-same.out")"
assert_contains "$TEST_ROOT/dev-same.out" 'new commit' 'same-version dev update runs'
assert_contains "$INSTALL_DIR/.nvm-install" "commit=$(git -C "$DEV_CLONE" rev-parse HEAD)" 'marker commit updated'

# Same version, same commit: no-op.
bash "$DEV_CLONE/bootstrap.sh" update --channel dev >"$TEST_ROOT/dev-noop.out" 2>&1 \
    || fail "dev no-op should succeed: $(<"$TEST_ROOT/dev-noop.out")"
assert_contains "$TEST_ROOT/dev-noop.out" 'already up to date' 'same commit is a no-op'

# --- No release: fail closed, installation unchanged --------------------
marker_before="$(<"$INSTALL_DIR/.nvm-install")"
backups_before="$(backup_count)"
MOCK_API_EXIT=22
: > "$MOCK_CURL_LOG"
if bash "$INSTALL_DIR/bootstrap.sh" update >"$TEST_ROOT/no-release.out" 2>&1; then
    fail 'update without a stable release must fail closed'
fi
[[ "$(<"$INSTALL_DIR/VERSION")" == 0.4.2-dev ]] || fail 'no-release failure keeps version'
[[ "$(<"$INSTALL_DIR/.nvm-install")" == "$marker_before" ]] || fail 'no-release failure keeps marker'
[[ "$(backup_count)" == "$backups_before" ]] || fail 'no-release failure creates no backup'
assert_not_contains "$MOCK_CURL_LOG" '/archive/main.tar.gz' 'no-release failure has no main fallback'
MOCK_API_EXIT=0

# --- Checksum mismatch: fail closed, installation unchanged -------------
set_release 0.4.3 mismatch
if bash "$INSTALL_DIR/bootstrap.sh" update >"$TEST_ROOT/checksum.out" 2>&1; then
    fail 'checksum mismatch must fail closed'
fi
[[ "$(<"$INSTALL_DIR/VERSION")" == 0.4.2-dev ]] || fail 'checksum failure keeps version'
[[ "$(<"$INSTALL_DIR/.nvm-install")" == "$marker_before" ]] || fail 'checksum failure keeps marker'
[[ "$(backup_count)" == "$backups_before" ]] || fail 'checksum failure creates no backup'
assert_not_contains "$MOCK_CURL_LOG" '/archive/main.tar.gz' 'checksum failure has no main fallback'
