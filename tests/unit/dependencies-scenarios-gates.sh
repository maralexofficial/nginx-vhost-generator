#!/usr/bin/env bash
# Sourced scenario fragment; setup lives in the entry test.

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
