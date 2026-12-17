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


# Scenarios live in sourced fragments split by responsibility; the
# order is the original section order.
test_install_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=install-scenarios-install.sh
source "$test_install_dir/install-scenarios-install.sh"
# shellcheck source=install-scenarios-update.sh
source "$test_install_dir/install-scenarios-update.sh"

printf '%s\n' 'Installer/updater/migration/uninstaller integration tests passed.'
