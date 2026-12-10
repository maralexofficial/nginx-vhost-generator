#!/usr/bin/env bash

# Log rotation for the per-VHost logs. The tool creates and checks the
# managed rule /etc/logrotate.d/nginx-vhosts, which rotates
# <web root>/*/logs/*.log (daily, 14 rotations). The logrotate binary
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

# Prints the expected content of the managed logrotate rule.
logrotate_rule_content() {
    printf '%s\n' \
        "$LOGROTATE_MANAGED_HEADER" \
        "${DEFAULT_WEB_ROOT}/*/logs/*.log {" \
        '    daily' \
        '    rotate 14' \
        '    create 0640 www-data adm' \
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
    expected="$(logrotate_rule_content)"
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
        backup="${rule_file}.bak-$(date +%Y%m%d-%H%M%S)"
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
    require_root || return 1
    logrotate_write_rule || return 1
    if logrotate_binary_available; then
        ui_success "Logrotate rule is configured: ${DEFAULT_LOGROTATE_CONFIG}"
    else
        ui_warning "logrotate is not installed: the rule ${DEFAULT_LOGROTATE_CONFIG} is in place, but no logs will be rotated until logrotate is installed."
        return 1
    fi
}
