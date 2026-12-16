#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=helper.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
test_init_root
mkdir -p "$TEST_ROOT/certs/certbot.example.test"
test_fake_nginx_systemctl
test_export_sandbox_env
test_source_bootstrap

backup_count() {
    if [[ -d "$BACKUP_ROOT" ]]; then
        find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d | wc -l
    else
        printf '0'
    fi
}


# Scenarios live in sourced fragments split by responsibility; the
# order is the original section order (basic, advanced, options).
adopt_test_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=adopt-scenarios-basic.sh
source "$adopt_test_dir/adopt-scenarios-basic.sh"
# shellcheck source=adopt-scenarios-advanced.sh
source "$adopt_test_dir/adopt-scenarios-advanced.sh"
# shellcheck source=adopt-scenarios-options.sh
source "$adopt_test_dir/adopt-scenarios-options.sh"
