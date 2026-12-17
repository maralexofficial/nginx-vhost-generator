#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=helper.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/helper.sh"
unit_test_init

# Scenarios live in sourced fragments split by responsibility; the
# order is the original section order.
test_vhost_adopt_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=vhost-adopt-scenarios-fixtures.sh
source "$test_vhost_adopt_dir/vhost-adopt-scenarios-fixtures.sh"
# shellcheck source=vhost-adopt-scenarios-checks.sh
source "$test_vhost_adopt_dir/vhost-adopt-scenarios-checks.sh"

printf '%s\n' 'VHost adopt unit tests passed.'
