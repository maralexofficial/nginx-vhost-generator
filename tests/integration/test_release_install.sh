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
    cp -a -- "$ROOT_DIR/bin" "$ROOT_DIR/bootstrap" "$ROOT_DIR/docs" "$ROOT_DIR/src" "$dir/$top/"
    cp -a -- "$ROOT_DIR/.env.example" "$ROOT_DIR/README.md" \
        "$ROOT_DIR/CHANGELOG.md" "$ROOT_DIR/LICENSE" \
        "$ROOT_DIR/bootstrap.sh" "$ROOT_DIR/install.sh" "$ROOT_DIR/update.sh" \
        "$ROOT_DIR/migrate.sh" "$ROOT_DIR/uninstall.sh" "$dir/$top/"
    printf '%s\n' "$version" > "$dir/$top/VERSION"
    if [[ -n "$note" ]]; then
        printf '%s\n' "$note" >> "$dir/$top/src/templates/static.http.stub"
        printf '%s\n' "$note" >> "$dir/$top/src/templates/proxy.http.stub"
    fi
    # Normalize modes like scripts/build-release.sh: the workspace
    # may carry setgid directories, which archive validation refuses.
    find "$dir/$top" -type d -exec chmod a-st,u=rwx,go=rx {} +
    find "$dir/$top" -type f -exec chmod a-st,u=rw,go=r {} +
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


# Scenarios live in sourced fragments split by responsibility; the
# order is the original section order.
test_release_install_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=release-install-scenarios-stable.sh
source "$test_release_install_dir/release-install-scenarios-stable.sh"
# shellcheck source=release-install-scenarios-rollback.sh
source "$test_release_install_dir/release-install-scenarios-rollback.sh"

printf '%s\n' 'Release installer/updater integration tests passed.'
