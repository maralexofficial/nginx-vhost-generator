#!/usr/bin/env bash
set -Eeuo pipefail

# Release-channel installer/updater integration tests. GitHub is
# mocked through a curl executable in the sandbox PATH; no network is
# used. The stable payload is a runtime-shaped fixture tarball built
# from this checkout with a fixture VERSION.

# shellcheck source=helper.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
test_init_root
test_fake_nginx_systemctl
test_export_sandbox_env

cat > "$TEST_ROOT/bin/apt-get" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "$TEST_ROOT/bin/apt-get"
# logrotate is a hard requirement like nginx: provide it so the
# installer gates pass deterministically on any host.
printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_ROOT/bin/logrotate"
chmod +x "$TEST_ROOT/bin/logrotate"

export MOCK_CURL_LOG="$TEST_ROOT/curl.log"
export MOCK_ASSET_FILE=""
export MOCK_SUMS_FILE="$TEST_ROOT/SHA256SUMS"
export MOCK_DEV_ARCHIVE=""
export MOCK_LATEST_VERSION="0.4.0"
export MOCK_API_EXIT=0
: > "$MOCK_CURL_LOG"

cat > "$TEST_ROOT/bin/curl" <<'SH'
#!/usr/bin/env bash
output_file=''
request_url=''
previous=''
for argument in "$@"; do
    if [[ "$previous" == -o ]]; then
        output_file="$argument"
    elif [[ "$previous" == -H ]]; then
        :
    elif [[ "$argument" == -o || "$argument" == -H ]]; then
        previous="$argument"
        continue
    elif [[ "$argument" != --* ]]; then
        request_url="$argument"
    fi
    previous=''
done
printf '%s\n' "$request_url" >> "$MOCK_CURL_LOG"
case "$request_url" in
    https://raw.githubusercontent.com/*/bootstrap/release-channel.sh)
        cp -- "$MOCK_BOOTSTRAP_DIR/release-channel.sh" "$output_file"
        ;;
    https://raw.githubusercontent.com/*/bootstrap/release-fetch.sh)
        cp -- "$MOCK_BOOTSTRAP_DIR/release-fetch.sh" "$output_file"
        ;;
    https://raw.githubusercontent.com/*/bootstrap/release-dev-clone.sh)
        cp -- "$MOCK_BOOTSTRAP_DIR/release-dev-clone.sh" "$output_file"
        ;;
    https://raw.githubusercontent.com/*/bootstrap/installer-common.sh)
        cp -- "$MOCK_BOOTSTRAP_DIR/installer-common.sh" "$output_file"
        ;;
    https://api.github.com/repos/*/releases/latest|https://api.github.com/repos/*/releases/tags/*)
        [[ "$MOCK_API_EXIT" == 0 ]] || exit "$MOCK_API_EXIT"
        version="$MOCK_LATEST_VERSION"
        if [[ "$request_url" == */releases/tags/v* ]]; then
            version="${request_url##*/releases/tags/v}"
        fi
        cat > "$output_file" <<EOF
{
  "tag_name": "v$version",
  "draft": false,
  "prerelease": false,
  "assets": [
    {"name": "nginx-vhost-generator-$version.tar.gz"},
    {"name": "SHA256SUMS"}
  ]
}
EOF
        ;;
    */releases/download/*/SHA256SUMS)
        cp -- "$MOCK_SUMS_FILE" "$output_file"
        ;;
    */releases/download/*/nginx-vhost-generator-*.tar.gz)
        cp -- "$MOCK_ASSET_FILE" "$output_file"
        ;;
    */archive/*.tar.gz)
        cp -- "$MOCK_DEV_ARCHIVE" "$output_file"
        ;;
    *)
        exit 22
        ;;
esac
SH
chmod +x "$TEST_ROOT/bin/curl"
export MOCK_BOOTSTRAP_DIR="$ROOT_DIR/bootstrap"

assert_contains() {
    grep -Fq -- "$2" "$1" || fail "$3 (missing '$2' in $1)"
}

assert_not_contains() {
    if grep -Fq -- "$2" "$1"; then
        fail "$3 (unexpected '$2' in $1)"
    fi
}

set_sandbox() {
    INSTALL_DIR="$TEST_ROOT/$1/opt/nginx-vhost-generator"
    BIN_DIR="$TEST_ROOT/$1/usr/local/bin"
    CONFIG_DIR="$TEST_ROOT/$1/etc/nginx-vhost-generator"
    export NVM_INSTALL_DIR="$INSTALL_DIR"
    export NVM_BIN_DIR="$BIN_DIR"
    export NVM_CONFIG_DIR="$CONFIG_DIR"
    export NVM_TEST_INSTALL=true
    export NVM_TEST_UPDATE=true
    unset NVM_CHANNEL NVM_VERSION NVM_REF NVM_REPO NVM_UPDATE_SOURCE_DIR
    MOCK_API_EXIT=0
    : > "$MOCK_CURL_LOG"
}

make_payload() {
    local version="$1" output="$2" top="${3:-nginx-vhost-generator-$1}"
    local note="${4:-}" dir
    dir="$(mktemp -d "$TEST_ROOT/payload.XXXXXX")"
    mkdir -p "$dir/$top"
    cp -a -- "$ROOT_DIR/bin" "$ROOT_DIR/bootstrap" "$ROOT_DIR/src" "$dir/$top/"
    cp -a -- "$ROOT_DIR/.env.example" "$ROOT_DIR/README.md" \
        "$ROOT_DIR/CHANGELOG.md" "$ROOT_DIR/LICENSE" \
        "$ROOT_DIR/bootstrap.sh" "$ROOT_DIR/install.sh" "$ROOT_DIR/update.sh" \
        "$ROOT_DIR/migrate.sh" "$ROOT_DIR/uninstall.sh" "$dir/$top/"
    printf '%s\n' "$version" > "$dir/$top/VERSION"
    if [[ -n "$note" ]]; then
        printf '%s\n' "$note" >> "$dir/$top/src/templates/static.http.stub"
        printf '%s\n' "$note" >> "$dir/$top/src/templates/proxy.http.stub"
    fi
    tar -czf "$output" -C "$dir" "$top"
}

set_release() {
    local version="$1" sums_mode="${2:-ok}" note="${3:-}"
    MOCK_ASSET_FILE="$TEST_ROOT/nginx-vhost-generator-$version.tar.gz"
    make_payload "$version" "$MOCK_ASSET_FILE" "nginx-vhost-generator-$version" "$note"
    if [[ "$sums_mode" == mismatch ]]; then
        printf '%064d  %s\n' 0 "nginx-vhost-generator-$version.tar.gz" > "$MOCK_SUMS_FILE"
    else
        (cd -- "$TEST_ROOT" && sha256sum "nginx-vhost-generator-$version.tar.gz" > "$MOCK_SUMS_FILE")
    fi
    MOCK_LATEST_VERSION="$version"
    export MOCK_ASSET_FILE MOCK_LATEST_VERSION
    : > "$MOCK_CURL_LOG"
}

backup_count() {
    if [[ -d "$INSTALL_DIR/backup" ]]; then
        find "$INSTALL_DIR/backup" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' '
    else
        printf '0'
    fi
}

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
# Bare origin + clone carrying the payload tree at version 0.4.2.
DEV_ORIGIN="$TEST_ROOT/dev-origin.git"
DEV_CLONE="$TEST_ROOT/dev-clone"
git init -q --bare -b main "$DEV_ORIGIN"
git clone -q "$DEV_ORIGIN" "$DEV_CLONE" 2>/dev/null
make_payload_tree() {
    rm -rf -- "$DEV_CLONE"/{bin,bootstrap,src}
    cp -a -- "$ROOT_DIR/bin" "$ROOT_DIR/bootstrap" "$ROOT_DIR/src" "$DEV_CLONE/"
    cp -a -- "$ROOT_DIR"/{bootstrap.sh,install.sh,update.sh,migrate.sh,uninstall.sh,.env.example} "$DEV_CLONE/"
    printf '%s\n' "$1" > "$DEV_CLONE/VERSION"
    printf '%s\n' "$2" > "$DEV_CLONE/.payload-revision"
    git -C "$DEV_CLONE" add -A
    git -C "$DEV_CLONE" -c user.email=t@t -c user.name=t commit -qm "payload $1 $2"
    git -C "$DEV_CLONE" push -q origin main
}
make_payload_tree 0.4.2 one
: > "$MOCK_CURL_LOG"
bash "$DEV_CLONE/bootstrap.sh" update --channel dev >"$TEST_ROOT/dev-update.out" 2>&1 \
    || fail "dev update should succeed: $(<"$TEST_ROOT/dev-update.out")"
assert_contains "$TEST_ROOT/dev-update.out" 'Dev channel' 'dev update warns'
[[ "$(<"$INSTALL_DIR/VERSION")" == 0.4.2 ]] || fail 'dev update version'
assert_contains "$INSTALL_DIR/.nvm-install" 'channel=dev' 'dev marker channel'
assert_contains "$INSTALL_DIR/.nvm-install" 'ref=main' 'dev marker ref'
assert_contains "$INSTALL_DIR/.nvm-install" "commit=$(git -C "$DEV_CLONE" rev-parse HEAD)" 'dev marker commit'
assert_not_contains "$MOCK_CURL_LOG" '/archive/' 'dev update downloads no archive'

# Same version, new commit: a real update, not a no-op.
make_payload_tree 0.4.2 two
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
[[ "$(<"$INSTALL_DIR/VERSION")" == 0.4.2 ]] || fail 'no-release failure keeps version'
[[ "$(<"$INSTALL_DIR/.nvm-install")" == "$marker_before" ]] || fail 'no-release failure keeps marker'
[[ "$(backup_count)" == "$backups_before" ]] || fail 'no-release failure creates no backup'
assert_not_contains "$MOCK_CURL_LOG" '/archive/main.tar.gz' 'no-release failure has no main fallback'
MOCK_API_EXIT=0

# --- Checksum mismatch: fail closed, installation unchanged -------------
set_release 0.4.3 mismatch
if bash "$INSTALL_DIR/bootstrap.sh" update >"$TEST_ROOT/checksum.out" 2>&1; then
    fail 'checksum mismatch must fail closed'
fi
[[ "$(<"$INSTALL_DIR/VERSION")" == 0.4.2 ]] || fail 'checksum failure keeps version'
[[ "$(<"$INSTALL_DIR/.nvm-install")" == "$marker_before" ]] || fail 'checksum failure keeps marker'
[[ "$(backup_count)" == "$backups_before" ]] || fail 'checksum failure creates no backup'
assert_not_contains "$MOCK_CURL_LOG" '/archive/main.tar.gz' 'checksum failure has no main fallback'

printf '%s\n' 'Release installer/updater integration tests passed.'
