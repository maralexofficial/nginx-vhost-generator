#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
APP_ROOT="$ROOT_DIR"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/bin"

# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

cat > "$TEST_ROOT/debian-13" <<'EOF'
ID=debian
VERSION_ID=13
EOF
cat > "$TEST_ROOT/debian-12" <<'EOF'
ID=debian
VERSION_ID=12
EOF
CERTBOT_OS_RELEASE_FILE="$TEST_ROOT/debian-13"
certbot_is_supported_system || fail "Debian 13 should be supported"
CERTBOT_OS_RELEASE_FILE="$TEST_ROOT/debian-12"
! certbot_is_supported_system || fail "Debian 12 must not be supported for automatic installation"

cat > "$TEST_ROOT/bin/certbot" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == --version ]] || exit 2
printf '%s\n' 'certbot 5.0.0'
EOF
chmod +x "$TEST_ROOT/bin/certbot"
PATH="$TEST_ROOT/bin:$PATH"
export PATH
certbot_is_available || fail "A working Certbot executable should be detected"

mv "$TEST_ROOT/bin/certbot" "$TEST_ROOT/bin/certbot.disabled"
! certbot_is_available || fail "A missing Certbot executable must not be detected"
certbot_startup_check false

cat > "$TEST_ROOT/bin/apt-get" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$APT_LOG"
EOF
chmod +x "$TEST_ROOT/bin/apt-get"
export APT_LOG="$TEST_ROOT/apt.log"
CERTBOT_OS_RELEASE_FILE="$TEST_ROOT/debian-13"
is_root() { return 0; }
require_root() { is_root; }
certbot_is_available() { [[ -x "$TEST_ROOT/bin/certbot.disabled" ]]; }
certbot_install
[[ "$(sed -n '1p' "$APT_LOG")" == update ]] || fail "APT metadata must be refreshed first"
[[ "$(sed -n '2p' "$APT_LOG")" == 'install --yes certbot' ]] || fail "Certbot must be installed from APT"

printf '%s\n' "All Certbot integration tests passed."
