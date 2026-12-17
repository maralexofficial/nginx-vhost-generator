#!/usr/bin/env bash
# Sourced scenario fragment; setup lives in the entry test.

# --- logrotate rule content ---

rule="$(logrotate_rule_content)" || fail "logrotate_rule_content should print the rule"
printf '%s\n' "$rule" | grep -q '^# Managed by nginx-vhost-generator' || fail "logrotate rule should carry the managed header"
printf '%s\n' "$rule" | grep -Fq "$TEST_ROOT/www/*/logs/*.log $TEST_ROOT/www/*/subdomains/*/logs/*.log {" || fail "logrotate rule should cover the per-VHost logs"
printf '%s\n' "$rule" | grep -q '^    daily$' || fail "logrotate rule should rotate daily"
printf '%s\n' "$rule" | grep -q '^    rotate 14$' || fail "logrotate rule should keep 14 rotations"
for directive in missingok notifempty compress delaycompress sharedscripts; do
    printf '%s\n' "$rule" | grep -q "^    ${directive}$" || fail "logrotate rule should render ${directive} by default"
done
printf '%s\n' "$rule" | grep -q '^    create 0640 www-data www-data$' || fail "logrotate rule should create logs as 0640 www-data adm"
printf '%s\n' "$rule" | grep -q '^    postrotate$' || fail "logrotate rule should have a postrotate block"
printf '%s\n' "$rule" | grep -q '^        invoke-rc.d nginx rotate$' || fail "logrotate rule should rotate nginx after rotation"
printf '%s\n' "$rule" | grep -q '^    endscript$' || fail "logrotate rule should close the postrotate block"

# --- logrotate_write_rule: create, no-op, update with backup, refuse foreign files ---

logrotate_write_rule || fail "logrotate_write_rule should create the rule file"
[[ -f "$LOGROTATE_CONFIG" ]] || fail "logrotate rule file should exist after writing"
[[ "$(stat -c '%a' -- "$LOGROTATE_CONFIG")" == '644' ]] || fail "logrotate rule file should be mode 0644"
[[ "$(<"$LOGROTATE_CONFIG")" == "$rule" ]] || fail "logrotate rule file content should match the generated rule"

logrotate_write_rule || fail "logrotate_write_rule should succeed when the rule is already up to date"

printf '%s\n' '# Managed by nginx-vhost-generator. Do not edit manually; run --ensure-logrotate to regenerate.' 'old content' > "$LOGROTATE_CONFIG"
logrotate_write_rule || fail "logrotate_write_rule should update a changed managed rule"
[[ "$(<"$LOGROTATE_CONFIG")" == "$rule" ]] || fail "logrotate rule file should be updated to the generated rule"
backup_count="$(find "$BACKUP_ROOT" -maxdepth 1 -name "logrotate-rule-*" | wc -l)"; [[ -z "$(find "$(dirname -- "$LOGROTATE_CONFIG")" -maxdepth 1 -name "*.bak-*")" ]] || fail "logrotate backup must not live in logrotate.d"
[[ "$backup_count" -eq 1 ]] || fail "updating a changed managed rule should keep one backup"

printf '%s\n' '/some/other/path/*.log {' '    daily' '}' > "$LOGROTATE_CONFIG"
if logrotate_write_rule >/dev/null 2>&1; then
    fail "logrotate_write_rule must refuse a rule file without the managed header"
fi
[[ "$(<"$LOGROTATE_CONFIG")" == '/some/other/path/*.log {
    daily
}' ]] || fail "a refused logrotate rule file must stay unchanged"

rm -- "$LOGROTATE_CONFIG"
ln -s -- /etc/passwd "$LOGROTATE_CONFIG"
if logrotate_write_rule >/dev/null 2>&1; then
    fail "logrotate_write_rule must refuse a symlinked rule path"
fi
rm -- "$LOGROTATE_CONFIG"

# --- logrotate compression setting: default on, persisted off/on ---
[[ "$(logrotate_compress_setting)" == on ]] || fail "logrotate compression must default to on"
logrotate_set_compress off || fail "logrotate_set_compress off should succeed"
[[ "$(logrotate_compress_setting)" == off ]] || fail "logrotate compression off must persist"
[[ "$(stat -c '%a' -- "$NVM_LOGROTATE_SETTINGS")" == '600' ]] || fail "logrotate settings should be mode 0600"
rule_off="$(logrotate_rule_content)" || fail "logrotate_rule_content off should print"
printf '%s\n' "$rule_off" | grep -q '^    nocompress$' || fail "off must render explicit nocompress"
if printf '%s\n' "$rule_off" | grep -qE '^    (compress|delaycompress)$'; then
    fail "off must not render compress/delaycompress"
fi
for directive in missingok notifempty sharedscripts; do
    printf '%s\n' "$rule_off" | grep -q "^    ${directive}$" || fail "off rule should still render ${directive}"
done
logrotate_write_rule || fail "logrotate_write_rule should write the off rule"
grep -q '^    nocompress$' "$LOGROTATE_CONFIG" || fail "written rule must respect persisted off"
if logrotate_set_compress bogus >/dev/null 2>&1; then
    fail "logrotate_set_compress must refuse invalid values"
fi
[[ "$(logrotate_compress_setting)" == off ]] || fail "invalid value must not change the setting"
printf '%s\n' 'logrotate_compress=maybe' > "$NVM_LOGROTATE_SETTINGS"
if logrotate_compress_setting >/dev/null 2>&1; then
    fail "invalid persisted setting must fail closed"
fi
if logrotate_rule_content >/dev/null 2>&1; then
    fail "invalid persisted setting must not render a rule"
fi
rm -- "$NVM_LOGROTATE_SETTINGS"
ln -s -- /etc/passwd "$NVM_LOGROTATE_SETTINGS"
if logrotate_compress_setting >/dev/null 2>&1; then
    fail "symlinked logrotate settings must be refused"
fi
rm -- "$NVM_LOGROTATE_SETTINGS" "$LOGROTATE_CONFIG"
logrotate_set_compress on || fail "logrotate_set_compress on should succeed"
[[ "$(logrotate_compress_setting)" == on ]] || fail "logrotate compression on must persist"

# --- logrotate binary detection (PATH-controlled) ---

cat > "$TEST_ROOT/bin/logrotate" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "$TEST_ROOT/bin/logrotate"
ORIGINAL_PATH="$PATH"
PATH="$TEST_ROOT/bin:/usr/bin:/bin"
logrotate_binary_available || fail "logrotate_binary_available should find the fake logrotate binary"
PATH="/usr/bin:/bin"
if logrotate_binary_available; then
    fail "logrotate_binary_available must not find logrotate without it on PATH"
fi
PATH="$ORIGINAL_PATH"
