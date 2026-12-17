#!/usr/bin/env bash

# Log rotation for the per-VHost logs. The tool creates and checks the
# managed rule /etc/logrotate.d/nginx-vhosts, which rotates
# <web root>/*/logs/*.log (daily, 14 rotations, missingok, notifempty,
# sharedscripts; compression on by default). The logrotate binary
# itself is installed only by install.sh / update.sh / migrate.sh and
# only after the user explicitly confirmed it
# (src/modules/dependencies.sh); --ensure-logrotate and --create only
# warn when the binary is missing and never install packages
# themselves. The rule file is written even when the binary is
# missing (it becomes effective once logrotate is installed), but a
# missing binary is warned about loudly and reported as a failure —
# silently pretending rotation works would be worse than a loud
# warning.

LOGROTATE_MANAGED_HEADER='# Managed by nginx-vhost-generator. Do not edit manually; run --ensure-logrotate to regenerate.'

# Prints the persisted compression setting (on|off). Default is on:
# rotated logs are compressed (delaycompress keeps the newest rotation
# plain until the next cycle, matching the Debian nginx convention).
# The settings file is parsed as data, never sourced; unknown or
# invalid content fails closed instead of silently changing behaviour.
logrotate_compress_setting() {
    local settings_file="${DEFAULT_LOGROTATE_SETTINGS}" line value=''
    [[ -e "$settings_file" || -L "$settings_file" ]] || { printf 'on\n'; return 0; }
    [[ -f "$settings_file" && ! -L "$settings_file" ]] || {
        ui_error "Logrotate settings path is not a regular file: ${settings_file}"
        return 1
    }
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in
            ''|'#'*) ;;
            logrotate_compress=on|logrotate_compress=off)
                [[ -z "$value" ]] || {
                    ui_error "Duplicate logrotate_compress in ${settings_file}."
                    return 1
                }
                value="${line#logrotate_compress=}"
                ;;
            *)
                ui_error "Invalid logrotate setting in ${settings_file}: ${line}"
                return 1
                ;;
        esac
    done < "$settings_file"
    printf '%s\n' "${value:-on}"
}

# Persists the compression setting atomically in the configuration
# tree, so install/update/migrate and every later --ensure-logrotate
# (including the best-effort ensure on --create) respect it.
logrotate_set_compress() {
    local value="${1:-}" settings_file="${DEFAULT_LOGROTATE_SETTINGS}"
    local settings_dir tmp
    [[ "$value" == on || "$value" == off ]] || {
        ui_error "--logrotate-compress must be on or off."
        return 2
    }
    if [[ -e "$settings_file" || -L "$settings_file" ]]; then
        [[ -f "$settings_file" && ! -L "$settings_file" ]] || {
            ui_error "Logrotate settings path is not a regular file: ${settings_file}"
            return 1
        }
        # Refuse to overwrite settings we cannot parse.
        logrotate_compress_setting >/dev/null || return 1
    fi
    settings_dir="$(dirname -- "$settings_file")"
    mkdir -p -- "$settings_dir" || {
        ui_error "Unable to create ${settings_dir}."
        return 1
    }
    tmp="$(mktemp "${settings_dir}/.logrotate.conf.XXXXXX")" || return 1
    if ! printf '%s\n' \
        '# Managed by nginx-vhost-generator. Parsed as data, never sourced.' \
        '# Change with: nginx-vhost-generator --ensure-logrotate --logrotate-compress on|off' \
        "logrotate_compress=${value}" > "$tmp"; then
        rm -f -- "$tmp"
        ui_error "Unable to write logrotate settings: ${settings_file}"
        return 1
    fi
    chmod 0600 "$tmp"
    mv -f -- "$tmp" "$settings_file" || {
        rm -f -- "$tmp"
        ui_error "Unable to write logrotate settings: ${settings_file}"
        return 1
    }
}

# Prints the expected content of the managed logrotate rule.
# missingok/notifempty/sharedscripts are always rendered: a missing
# or empty log must not error or rotate, and postrotate must run once
# for all matched logs. Compression on renders compress+delaycompress;
# off renders explicit nocompress so a global logrotate.conf compress
# default cannot silently re-enable it.
logrotate_rule_content() {
    local compress
    [[ "$DEFAULT_WEB_OWNER" =~ ^[A-Za-z_][A-Za-z0-9_-]*$ \
        && "$DEFAULT_WEB_GROUP" =~ ^[A-Za-z_][A-Za-z0-9_-]*$ ]] || {
        ui_error "Invalid web owner/group for logrotate rule."
        return 1
    }
    compress="$(logrotate_compress_setting)" || return 1
    printf '%s\n' \
        "$LOGROTATE_MANAGED_HEADER" \
        "${DEFAULT_WEB_ROOT}/*/logs/*.log ${DEFAULT_WEB_ROOT}/*/subdomains/*/logs/*.log {" \
        '    daily' \
        '    rotate 14' \
        '    missingok' \
        '    notifempty'
    if [[ "$compress" == on ]]; then
        printf '%s\n' '    compress' '    delaycompress'
    else
        printf '%s\n' '    nocompress'
    fi
    printf '%s\n' \
        '    sharedscripts' \
        "    create 0640 ${DEFAULT_WEB_OWNER} ${DEFAULT_WEB_GROUP}" \
        '    postrotate' \
        '        invoke-rc.d nginx rotate' \
        '    endscript' \
        '}'
}

# True when the logrotate binary is available on this host.
logrotate_binary_available() {
    command_exists logrotate
}

# Writes or updates the managed logrotate rule file. Returns 0 when the
# file now contains the expected content. A rule file without the managed
# header is not owned by this tool and is refused unchanged; a changed
# managed file is backed up before it is replaced.
logrotate_write_rule() {
    local rule_file="${DEFAULT_LOGROTATE_CONFIG}"
    local rule_dir expected backup
    expected="$(logrotate_rule_content)" || return 1
    rule_dir="$(dirname -- "$rule_file")"
    if [[ -e "$rule_file" || -L "$rule_file" ]]; then
        [[ -f "$rule_file" && ! -L "$rule_file" ]] || {
            ui_error "Logrotate rule path is not a regular file: ${rule_file}"
            return 1
        }
        if ! grep -q -F -- "$LOGROTATE_MANAGED_HEADER" "$rule_file"; then
            ui_error "Logrotate rule ${rule_file} is not managed by this tool. Remove or rename it, then run --ensure-logrotate again."
            return 1
        fi
        [[ "$(<"$rule_file")" == "$expected" ]] && return 0
        # Backups must NOT live in logrotate.d: logrotate parses
        # every non-taboo file there and a .bak-<timestamp> copy
        # makes the whole rotation fail with duplicate log entries.
        mkdir -p -- "$DEFAULT_BACKUP_ROOT" || {
            ui_error "Unable to create backup directory: ${DEFAULT_BACKUP_ROOT}"
            return 1
        }
        backup="${DEFAULT_BACKUP_ROOT}/logrotate-rule-$(date +%Y%m%d-%H%M%S)-$$"
        cp -p -- "$rule_file" "$backup" || {
            ui_error "Unable to back up the logrotate rule: ${rule_file}"
            return 1
        }
        ui_warning "Logrotate rule changed; previous version saved as ${backup}."
    else
        mkdir -p -- "$rule_dir" || {
            ui_error "Unable to create ${rule_dir}."
            return 1
        }
    fi
    printf '%s\n' "$expected" > "$rule_file" || {
        ui_error "Unable to write the logrotate rule: ${rule_file}"
        return 1
    }
    chmod 0644 "$rule_file"
}

# Creates or checks the managed logrotate rule and verifies the logrotate
# binary exists. Returns 1 when the binary is missing: the rule file is
# in place, but no logs are actually rotated until logrotate is installed.
logrotate_ensure_rule() {
    local compress="${1:-}"
    require_root || return 1
    if [[ -n "$compress" ]]; then
        logrotate_set_compress "$compress" || return $?
    fi
    logrotate_write_rule || return 1
    if logrotate_binary_available; then
        ui_success "Logrotate rule is configured: ${DEFAULT_LOGROTATE_CONFIG}"
    else
        ui_warning "logrotate is not installed: the rule ${DEFAULT_LOGROTATE_CONFIG} is in place, but no logs will be rotated until logrotate is installed."
        return 1
    fi
}
