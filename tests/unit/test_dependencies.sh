#!/usr/bin/env bash
set -Eeuo pipefail

# Unit tests for src/modules/dependencies.sh: interactive dependency
# prompts for install.sh / update.sh / migrate.sh, and the nginx +
# logrotate hard-requirement gates those scripts
# run before their first write.
#
# Covered: binary already present (no prompt, no APT call);
# NVM_AUTO_INSTALL_DEPS installs without asking; no terminal
# available (setsid: no controlling TTY) warns and continues without
# hanging and without an APT call; interactive answers via a real
# PTY (script) — yes installs, no declines, mixed answers across the
# optional dependencies are respected one prompt at a time.
# Gate cases: nginx present (silent proceed); nginx missing + PTY
# yes (APT install, proceed); nginx missing + PTY no (abort, exit
# code 1, no APT call); nginx missing + no terminal (abort, exit
# code 1, no APT call, no hang); nginx missing + auto-install (no
# prompt, proceed); APT failure after yes (abort, exit code 1).
# `dependencies_ensure_optional` covers only certbot — nginx and
# logrotate are settled by the gates before it runs, so it must
# never mention or install either.
#
# The prompt reads from /dev/tty, so the interactive cases run in
# subprocesses: `script` provides the PTY, `setsid` removes the
# controlling terminal. The test file itself never blocks on a
# prompt. Unit tests run as non-root in CI, so require_root is
# stubbed (same pattern as tests/unit/test_certbot.sh).

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/bin"

# shellcheck source=../../src/core/bootstrap.sh
source "$ROOT_DIR/src/core/bootstrap.sh"
ui_init

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

require_root() { return 0; }

# Mocked apt-get: logs every call; `install --yes <pkg>` provides a
# fake binary of the same name (package names match binary names
# for nginx, certbot and logrotate).
cat > "$TEST_ROOT/bin/apt-get" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$APT_LOG"
if [[ "$1" == install ]]; then
    pkg="${3:-}"
    if [[ -n "$pkg" ]]; then
        printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE_BIN/$pkg"
        chmod +x "$FAKE_BIN/$pkg"
    fi
fi
exit 0
SH
chmod +x "$TEST_ROOT/bin/apt-get"

export FAKE_BIN="$TEST_ROOT/bin"
export APT_LOG="$TEST_ROOT/apt.log"
# Restricted PATH: the fake bin dir plus the plain system dirs.
# /usr/sbin is deliberately excluded — CI runners ship logrotate
# (and possibly nginx) there, which would break the "missing"
# preconditions below.
export PATH="$TEST_ROOT/bin:/usr/bin:/bin"
for dep in nginx certbot logrotate; do
    command_exists "$dep" && fail "test precondition: $dep must be missing from PATH"
done

apt_install_calls() {
    if [[ -f "$APT_LOG" ]]; then
        grep -c '^install --yes ' "$APT_LOG" || true
    else
        printf '0'
    fi
}

# Header shared by the subprocess case scripts. It is written with
# printf (so $ROOT_DIR/$TEST_ROOT expand now) and the case body is
# appended with a quoted heredoc (so nothing expands early).
write_case() {
    printf '%s\n' 'set -Eeuo pipefail' \
        "ROOT_DIR=\"$ROOT_DIR\"" \
        "TEST_ROOT=\"$TEST_ROOT\"" \
        'export FAKE_BIN="$TEST_ROOT/bin"' \
        'export APT_LOG="$TEST_ROOT/apt.log"' \
        'export PATH="$TEST_ROOT/bin:/usr/bin:/bin"' \
        'source "$ROOT_DIR/src/core/bootstrap.sh"' \
        'ui_init' \
        'require_root() { return 0; }' > "$1"
}


# Scenarios live in sourced fragments split by responsibility; the
# order is the original section order.
test_dependencies_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=dependencies-scenarios-prompts.sh
source "$test_dependencies_dir/dependencies-scenarios-prompts.sh"
# shellcheck source=dependencies-scenarios-gates.sh
source "$test_dependencies_dir/dependencies-scenarios-gates.sh"

printf '%s\n' 'Dependency prompt unit tests passed.'
