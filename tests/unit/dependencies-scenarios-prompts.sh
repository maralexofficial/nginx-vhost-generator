#!/usr/bin/env bash
# Sourced scenario fragment; setup lives in the entry test.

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

