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

# --- 1. Binary already present: no prompt, no APT call --------------
printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_ROOT/bin/nginx"
chmod +x "$TEST_ROOT/bin/nginx"
dependencies_prompt_install nginx nginx "the web server" "Continuing without nginx." || fail "a present binary must return 0"
[[ "$(apt_install_calls)" == "0" ]] || fail "a present binary must not trigger APT"
rm -f -- "$TEST_ROOT/bin/nginx"

# --- 2. NVM_AUTO_INSTALL_DEPS installs without asking --------------
export NVM_AUTO_INSTALL_DEPS=true
dependencies_prompt_install logrotate logrotate "rotating logs" "Continuing without logrotate." || fail "auto-install must return 0 when APT succeeds"
[[ -x "$TEST_ROOT/bin/logrotate" ]] || fail "auto-install must provide the logrotate binary"
grep -q '^install --yes logrotate$' "$APT_LOG" || fail "auto-install must call apt-get install --yes logrotate"
grep -q '^update$' "$APT_LOG" || fail "auto-install must refresh the APT metadata first"
rm -f -- "$TEST_ROOT/bin/logrotate" "$APT_LOG"
unset NVM_AUTO_INSTALL_DEPS

# NVM_AUTO_INSTALL_DEPS=false must NOT auto-install (covered by the
# no-TTY case below, which runs with the variable unset).

# --- 3. No terminal: warn, continue, no APT call, no hang ----------
write_case "$TEST_ROOT/case-notty.sh"
cat >> "$TEST_ROOT/case-notty.sh" <<'SH'
out="$(dependencies_prompt_install certbot certbot "certificate issuance" "Continuing without Certbot." 2>&1)" || code=$?
code="${code:-0}"
printf '%s' "$code" > "$TEST_ROOT/notty.code"
printf '%s' "$out" > "$TEST_ROOT/notty.out"
SH
# Run detached from any controlling terminal: /dev/tty is
# unavailable, so the prompt function must not hang or prompt.
setsid bash "$TEST_ROOT/case-notty.sh" < /dev/null > /dev/null 2>&1 || fail "no-TTY case must not fail the script itself"
[[ "$(<"$TEST_ROOT/notty.code")" == "1" ]] || fail "no-TTY case must return 1, got: $(<"$TEST_ROOT/notty.code")"
grep -q 'Continuing without Certbot' "$TEST_ROOT/notty.out" || fail "no-TTY case must print the consequence warning"
grep -q 'No terminal is available' "$TEST_ROOT/notty.out" || fail "no-TTY case must explain why it did not ask"
[[ "$(apt_install_calls)" == "0" ]] || fail "no-TTY case must not call APT"

# dependencies_ensure_optional must still return 0 when everything is
# declined (no terminal): a declined optional dependency never fails
# the run. nginx is NOT part of it — the gate settles nginx before
# this runs, so it must neither warn about nor install nginx.
write_case "$TEST_ROOT/case-notty-all.sh"
cat >> "$TEST_ROOT/case-notty-all.sh" <<'SH'
dependencies_ensure_optional > "$TEST_ROOT/notty-all.out" 2>&1
printf '%s' "$?" > "$TEST_ROOT/notty-all.code"
SH
setsid bash "$TEST_ROOT/case-notty-all.sh" < /dev/null > /dev/null 2>&1 || fail "no-TTY ensure-optional case must not fail the script itself"
[[ "$(<"$TEST_ROOT/notty-all.code")" == "0" ]] || fail "ensure-optional must return 0 even when every dependency is declined"
grep -q 'Continuing without Certbot' "$TEST_ROOT/notty-all.out" || fail "ensure-optional must warn about Certbot"
grep -q 'logrotate' "$TEST_ROOT/notty-all.out" && fail "ensure-optional must never mention logrotate (the gate settles it)"
grep -q 'nginx' "$TEST_ROOT/notty-all.out" && fail "ensure-optional must never mention nginx (the gate settles it)"
[[ "$(apt_install_calls)" == "0" ]] || fail "no-TTY ensure-optional must not call APT"

# --- 4. Interactive answers via a real PTY --------------------------
# One prompt per dependency; the answer is read from /dev/tty, not
# from stdin (stdin here is the pipe feeding `script`).
if ! command -v script >/dev/null 2>&1; then
    fail "the 'script' command (util-linux) is required for the PTY tests"
fi

# 4a. Answer "yes" for certbot: APT is called, binary appears.
write_case "$TEST_ROOT/case-pty-yes.sh"
cat >> "$TEST_ROOT/case-pty-yes.sh" <<'SH'
dependencies_prompt_install certbot certbot "certificate issuance" "Continuing without Certbot." > "$TEST_ROOT/pty-yes.out" 2>&1 || code=$?
code="${code:-0}"
printf '%s' "$code" > "$TEST_ROOT/pty-yes.code"
SH
printf 'y\n' | script -qec "bash $TEST_ROOT/case-pty-yes.sh" /dev/null > /dev/null 2>&1 || true
[[ "$(<"$TEST_ROOT/pty-yes.code")" == "0" ]] || fail "PTY yes-answer must return 0"
grep -q '^install --yes certbot$' "$APT_LOG" || fail "PTY yes-answer must call apt-get install --yes certbot"
[[ -x "$TEST_ROOT/bin/certbot" ]] || fail "PTY yes-answer must provide the certbot binary"
rm -f -- "$TEST_ROOT/bin/certbot" "$APT_LOG"

# 4b. Answer "no" for nginx: no APT call, warning, return 1.
write_case "$TEST_ROOT/case-pty-no.sh"
cat >> "$TEST_ROOT/case-pty-no.sh" <<'SH'
dependencies_prompt_install nginx nginx "the web server" "Continuing without nginx." > "$TEST_ROOT/pty-no.out" 2>&1 || code=$?
code="${code:-0}"
printf '%s' "$code" > "$TEST_ROOT/pty-no.code"
SH
printf 'n\n' | script -qec "bash $TEST_ROOT/case-pty-no.sh" /dev/null > /dev/null 2>&1 || true
[[ "$(<"$TEST_ROOT/pty-no.code")" == "1" ]] || fail "PTY no-answer must return 1"
grep -q 'Continuing without nginx' "$TEST_ROOT/pty-no.out" || fail "PTY no-answer must print the consequence warning"
grep -q 'starts the nginx service immediately and binds ports 80/443' "$TEST_ROOT/pty-no.out" || fail "PTY nginx prompt must warn that installing nginx starts the service and binds ports 80/443"
[[ "$(apt_install_calls)" == "0" ]] || fail "PTY no-answer must not call APT"

# 4c. Optional dependency declined (certbot no): the answer is
# respected. nginx/logrotate are not asked about here — the hard
# gates settle them before this runs.
write_case "$TEST_ROOT/case-pty-mixed.sh"
cat >> "$TEST_ROOT/case-pty-mixed.sh" <<'SH'
dependencies_ensure_optional > "$TEST_ROOT/pty-mixed.out" 2>&1
printf '%s' "$?" > "$TEST_ROOT/pty-mixed.code"
SH
printf 'n\n' | script -qec "bash $TEST_ROOT/case-pty-mixed.sh" /dev/null > /dev/null 2>&1 || true
[[ "$(<"$TEST_ROOT/pty-mixed.code")" == "0" ]] || fail "PTY mixed-answers ensure-optional must return 0"
[[ -f "$APT_LOG" ]] && grep -q '^install --yes logrotate$' "$APT_LOG" && fail "PTY mixed answers must NOT install logrotate (the gate settles it)"
[[ -f "$APT_LOG" ]] && grep -q '^install --yes certbot$' "$APT_LOG" && fail "PTY mixed answers must NOT install certbot (no)"
[[ -f "$APT_LOG" ]] && grep -q '^install --yes nginx$' "$APT_LOG" && fail "PTY mixed answers must NOT install nginx (the gate settles it)"
grep -q 'Continuing without Certbot' "$TEST_ROOT/pty-mixed.out" || fail "PTY mixed answers must warn about the declined Certbot"
grep -q 'nginx' "$TEST_ROOT/pty-mixed.out" && fail "PTY mixed answers must never mention nginx (the gate settles it)"
[[ ! -e "$TEST_ROOT/bin/logrotate" ]] || fail "PTY mixed answers must not provide a logrotate binary"
[[ ! -e "$TEST_ROOT/bin/certbot" ]] || fail "PTY mixed answers must not provide a certbot binary"
[[ ! -e "$TEST_ROOT/bin/nginx" ]] || fail "PTY mixed answers must not provide an nginx binary"
rm -f -- "$TEST_ROOT/bin/logrotate" "$APT_LOG"

# --- 5. nginx hard-requirement gate ------------------------------------
# nginx is present in the PATH again from here on unless a case
# removes it; every gate case starts from "nginx missing" unless
# stated otherwise.
rm -f -- "$TEST_ROOT/bin/nginx"

# 5a. nginx present: silent proceed, no prompt, no APT call.
printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_ROOT/bin/nginx"
chmod +x "$TEST_ROOT/bin/nginx"
gate_out="$(dependencies_require_nginx 2>&1)" || fail "gate with nginx present must return 0"
[[ -z "$gate_out" ]] || fail "gate with nginx present must stay silent, got: $gate_out"
[[ "$(apt_install_calls)" == "0" ]] || fail "gate with nginx present must not call APT"
rm -f -- "$TEST_ROOT/bin/nginx"

# 5b. nginx missing + PTY yes: APT installs nginx, gate proceeds.
# The gate must state the consequence and the service warning.
write_case "$TEST_ROOT/case-gate-pty-yes.sh"
cat >> "$TEST_ROOT/case-gate-pty-yes.sh" <<'SH'
dependencies_require_nginx > "$TEST_ROOT/gate-pty-yes.out" 2>&1 || code=$?
code="${code:-0}"
printf '%s' "$code" > "$TEST_ROOT/gate-pty-yes.code"
SH
printf 'y\n' | script -qec "bash $TEST_ROOT/case-gate-pty-yes.sh" /dev/null > /dev/null 2>&1 || true
[[ "$(<"$TEST_ROOT/gate-pty-yes.code")" == "0" ]] || fail "gate PTY yes-answer must return 0"
grep -q '^install --yes nginx$' "$APT_LOG" || fail "gate PTY yes-answer must call apt-get install --yes nginx"
[[ -x "$TEST_ROOT/bin/nginx" ]] || fail "gate PTY yes-answer must provide the nginx binary"
grep -q 'no command works' "$TEST_ROOT/gate-pty-yes.out" || fail "gate must state that no command works without nginx"
grep -q 'will not proceed' "$TEST_ROOT/gate-pty-yes.out" || fail "gate must state that the script will not proceed without nginx"
grep -q 'starts the nginx service immediately and binds ports 80/443' "$TEST_ROOT/gate-pty-yes.out" || fail "gate PTY yes-answer must warn that installing nginx starts the service and binds ports 80/443"
rm -f -- "$TEST_ROOT/bin/nginx" "$APT_LOG"

# 5c. nginx missing + PTY no: abort (return 1), no APT call, the
# abort message states the consequence and what to do instead.
write_case "$TEST_ROOT/case-gate-pty-no.sh"
cat >> "$TEST_ROOT/case-gate-pty-no.sh" <<'SH'
dependencies_require_nginx > "$TEST_ROOT/gate-pty-no.out" 2>&1 || code=$?
code="${code:-0}"
printf '%s' "$code" > "$TEST_ROOT/gate-pty-no.code"
SH
printf 'n\n' | script -qec "bash $TEST_ROOT/case-gate-pty-no.sh" /dev/null > /dev/null 2>&1 || true
[[ "$(<"$TEST_ROOT/gate-pty-no.code")" == "1" ]] || fail "gate PTY no-answer must return 1"
grep -q 'Aborting: nginx is required' "$TEST_ROOT/gate-pty-no.out" || fail "gate PTY no-answer must print the abort message"
grep -q 'Install nginx first' "$TEST_ROOT/gate-pty-no.out" || fail "gate PTY no-answer must tell the user to install nginx first and re-run"
grep -q 'cannot do anything without nginx' "$TEST_ROOT/gate-pty-no.out" || fail "gate PTY no-answer must state that the tool cannot do anything without nginx"
[[ "$(apt_install_calls)" == "0" ]] || fail "gate PTY no-answer must not call APT"

# 5d. nginx missing + no terminal: abort (return 1), no APT call,
# no hang, abort message plus guidance.
write_case "$TEST_ROOT/case-gate-notty.sh"
cat >> "$TEST_ROOT/case-gate-notty.sh" <<'SH'
dependencies_require_nginx > "$TEST_ROOT/gate-notty.out" 2>&1 || code=$?
code="${code:-0}"
printf '%s' "$code" > "$TEST_ROOT/gate-notty.code"
SH
setsid bash "$TEST_ROOT/case-gate-notty.sh" < /dev/null > /dev/null 2>&1 || fail "gate no-TTY case must not fail the script itself"
[[ "$(<"$TEST_ROOT/gate-notty.code")" == "1" ]] || fail "gate no-TTY case must return 1, got: $(<"$TEST_ROOT/gate-notty.code")"
grep -q 'Aborting: nginx is not installed' "$TEST_ROOT/gate-notty.out" || fail "gate no-TTY case must print the abort message"
grep -q 'No terminal is available' "$TEST_ROOT/gate-notty.out" || fail "gate no-TTY case must explain why it did not ask"
grep -q 'Install nginx first' "$TEST_ROOT/gate-notty.out" || fail "gate no-TTY case must tell the user to install nginx first and re-run"
[[ "$(apt_install_calls)" == "0" ]] || fail "gate no-TTY case must not call APT"

# 5e. NVM_AUTO_INSTALL_DEPS installs nginx without asking.
export NVM_AUTO_INSTALL_DEPS=true
dependencies_require_nginx || fail "gate auto-install must return 0 when APT succeeds"
[[ -x "$TEST_ROOT/bin/nginx" ]] || fail "gate auto-install must provide the nginx binary"
grep -q '^install --yes nginx$' "$APT_LOG" || fail "gate auto-install must call apt-get install --yes nginx"
rm -f -- "$TEST_ROOT/bin/nginx" "$APT_LOG"
unset NVM_AUTO_INSTALL_DEPS

# 5f. nginx missing + PTY yes + APT failure: abort (return 1).
# The APT failure is simulated with a function shadowing the
# mocked apt-get binary inside the case script.
write_case "$TEST_ROOT/case-gate-apt-fail.sh"
cat >> "$TEST_ROOT/case-gate-apt-fail.sh" <<'SH'
apt-get() { printf 'apt-get %s\n' "$*" >> "$APT_LOG"; if [[ "$1" == install ]]; then return 1; fi; return 0; }
dependencies_require_nginx > "$TEST_ROOT/gate-apt-fail.out" 2>&1 || code=$?
code="${code:-0}"
printf '%s' "$code" > "$TEST_ROOT/gate-apt-fail.code"
SH
printf 'y\n' | script -qec "bash $TEST_ROOT/case-gate-apt-fail.sh" /dev/null > /dev/null 2>&1 || true
[[ "$(<"$TEST_ROOT/gate-apt-fail.code")" == "1" ]] || fail "gate with failing APT must return 1"
grep -q 'nginx installation failed' "$TEST_ROOT/gate-apt-fail.out" || fail "gate with failing APT must report the failed installation"
grep -q 'Install nginx first' "$TEST_ROOT/gate-apt-fail.out" || fail "gate with failing APT must tell the user to install nginx first and re-run"
[[ ! -e "$TEST_ROOT/bin/nginx" ]] || fail "gate with failing APT must not provide an nginx binary"


# --- 6. logrotate hard-requirement gate ------------------------------
# Same semantics as nginx: present proceeds silently, missing +
# no terminal aborts, auto-install installs, PTY no aborts,
# PTY yes installs.
printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_ROOT/bin/logrotate"
chmod +x "$TEST_ROOT/bin/logrotate"
gate_out="$(dependencies_require_logrotate 2>&1)" || fail "logrotate gate with binary present must return 0"
[[ -z "$gate_out" ]] || fail "logrotate gate with binary present must stay silent, got: $gate_out"
rm -f -- "$TEST_ROOT/bin/logrotate" "$APT_LOG"

write_case "$TEST_ROOT/case-lr-notty.sh"
cat >> "$TEST_ROOT/case-lr-notty.sh" <<'SH'
dependencies_require_logrotate > "$TEST_ROOT/lr-notty.out" 2>&1 || code=$?
code="${code:-0}"
printf '%s' "$code" > "$TEST_ROOT/lr-notty.code"
SH
setsid bash "$TEST_ROOT/case-lr-notty.sh" < /dev/null > /dev/null 2>&1 || fail "logrotate gate no-TTY case must not fail the script itself"
[[ "$(<"$TEST_ROOT/lr-notty.code")" == "1" ]] || fail "logrotate gate no-TTY must return 1"
grep -q 'Aborting: logrotate is not installed' "$TEST_ROOT/lr-notty.out" || fail "logrotate gate no-TTY must print the abort message"
grep -q 'Install logrotate first' "$TEST_ROOT/lr-notty.out" || fail "logrotate gate must tell the user to install logrotate first"
[[ "$(apt_install_calls)" == "0" ]] || fail "logrotate gate no-TTY must not call APT"

export NVM_AUTO_INSTALL_DEPS=true
dependencies_require_logrotate || fail "logrotate gate auto-install must return 0"
[[ -x "$TEST_ROOT/bin/logrotate" ]] || fail "logrotate gate auto-install must provide the binary"
grep -q '^install --yes logrotate$' "$APT_LOG" || fail "logrotate gate auto-install must call apt-get install --yes logrotate"
rm -f -- "$TEST_ROOT/bin/logrotate" "$APT_LOG"
unset NVM_AUTO_INSTALL_DEPS

write_case "$TEST_ROOT/case-lr-pty.sh"
cat >> "$TEST_ROOT/case-lr-pty.sh" <<'SH'
dependencies_require_logrotate > "$TEST_ROOT/lr-pty.out" 2>&1 || code=$?
code="${code:-0}"
printf '%s' "$code" > "$TEST_ROOT/lr-pty.code"
SH
printf 'n\n' | script -qec "bash $TEST_ROOT/case-lr-pty.sh" /dev/null > /dev/null 2>&1 || true
[[ "$(<"$TEST_ROOT/lr-pty.code")" == "1" ]] || fail "logrotate gate PTY no-answer must return 1"
grep -q 'Aborting: logrotate is required' "$TEST_ROOT/lr-pty.out" || fail "logrotate gate PTY no must print the abort message"
[[ "$(apt_install_calls)" == "0" ]] || fail "logrotate gate PTY no must not call APT"
printf 'y\n' | script -qec "bash $TEST_ROOT/case-lr-pty.sh" /dev/null > /dev/null 2>&1 || true
[[ "$(<"$TEST_ROOT/lr-pty.code")" == "0" ]] || fail "logrotate gate PTY yes-answer must return 0"
[[ -x "$TEST_ROOT/bin/logrotate" ]] || fail "logrotate gate PTY yes must provide the binary"
rm -f -- "$TEST_ROOT/bin/logrotate" "$APT_LOG"

printf '%s\n' 'Dependency prompt unit tests passed.'
