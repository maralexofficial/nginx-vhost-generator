#!/usr/bin/env bash

CORE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
APP_ROOT="${APP_ROOT:-$(cd -- "${CORE_DIR}/../.." && pwd -P)}"
# shellcheck source=config.sh
source "${CORE_DIR}/config.sh"
# shellcheck source=helpers.sh
source "${CORE_DIR}/helpers.sh"
# shellcheck source=ui.sh
source "${CORE_DIR}/ui.sh"
# shellcheck source=stubs.sh
source "${CORE_DIR}/stubs.sh"
# shellcheck source=stubs-options.sh
source "${CORE_DIR}/stubs-options.sh"
# shellcheck source=stubs-parse.sh
source "${CORE_DIR}/stubs-parse.sh"
# shellcheck source=custom-stubs.sh
source "${CORE_DIR}/custom-stubs.sh"
# shellcheck source=custom-stubs-validate.sh
source "${CORE_DIR}/custom-stubs-validate.sh"
# shellcheck source=custom-stubs-discover.sh
source "${CORE_DIR}/custom-stubs-discover.sh"
# shellcheck source=../modules/certbot.sh
source "${APP_ROOT}/src/modules/certbot.sh"
# shellcheck source=../modules/certbot-issue.sh
source "${APP_ROOT}/src/modules/certbot-issue.sh"
# shellcheck source=../modules/certbot-renewal.sh
source "${APP_ROOT}/src/modules/certbot-renewal.sh"
# shellcheck source=../modules/vhost-ssl.sh
source "${APP_ROOT}/src/modules/vhost-ssl.sh"
# shellcheck source=../modules/vhost-create-site.sh
source "${APP_ROOT}/src/modules/vhost-create-site.sh"
# shellcheck source=../modules/vhost-create.sh
source "${APP_ROOT}/src/modules/vhost-server-options.sh"
# shellcheck source=../modules/vhost-server-render.sh
source "${APP_ROOT}/src/modules/vhost-server-render.sh"
source "${APP_ROOT}/src/modules/vhost-create.sh"
# shellcheck source=../modules/vhost-wizard-prompts.sh
source "${APP_ROOT}/src/modules/vhost-wizard-prompts.sh"
# shellcheck source=../modules/vhost-wizard.sh
source "${APP_ROOT}/src/modules/vhost-wizard.sh"
# shellcheck source=../modules/vhost-wizard-create.sh
source "${APP_ROOT}/src/modules/vhost-wizard-create.sh"
# shellcheck source=../modules/vhost-enable.sh
source "${APP_ROOT}/src/modules/vhost-enable.sh"
# shellcheck source=../modules/vhost-disable.sh
source "${APP_ROOT}/src/modules/vhost-disable.sh"
# shellcheck source=../modules/vhost-list.sh
source "${APP_ROOT}/src/modules/vhost-list.sh"
# shellcheck source=../modules/dependencies.sh
source "${APP_ROOT}/src/modules/dependencies.sh"
# shellcheck source=../modules/logrotate.sh
source "${APP_ROOT}/src/modules/logrotate.sh"
# shellcheck source=../modules/backup.sh
source "${APP_ROOT}/src/modules/backup.sh"
# shellcheck source=../modules/vhost-inspect-detect.sh
source "${APP_ROOT}/src/modules/vhost-inspect-detect.sh"
# shellcheck source=../modules/vhost-inspect-placeholders.sh
source "${APP_ROOT}/src/modules/vhost-inspect-placeholders.sh"
# shellcheck source=../modules/vhost-inspect-validate.sh
source "${APP_ROOT}/src/modules/vhost-inspect-validate.sh"
# shellcheck source=../modules/vhost-inspect-compare.sh
source "${APP_ROOT}/src/modules/vhost-inspect-compare.sh"
# shellcheck source=../modules/vhost-adopt-render.sh
source "${APP_ROOT}/src/modules/vhost-adopt-render.sh"
# shellcheck source=../modules/vhost-adopt-site.sh
source "${APP_ROOT}/src/modules/vhost-adopt-site.sh"
# shellcheck source=../modules/vhost-adopt-plan.sh
source "${APP_ROOT}/src/modules/vhost-adopt-plan.sh"
# shellcheck source=../modules/vhost-adopt-apply.sh
source "${APP_ROOT}/src/modules/vhost-adopt-apply.sh"
# shellcheck source=../modules/vhost-adopt.sh
source "${APP_ROOT}/src/modules/vhost-adopt.sh"
# shellcheck source=../modules/vhost-regenerate.sh
source "${APP_ROOT}/src/modules/vhost-regenerate.sh"
# shellcheck source=../modules/vhost-delete.sh
source "${APP_ROOT}/src/modules/vhost-delete.sh"

app_init() { ui_init; certbot_startup_check "${1:-false}"; }
# shellcheck source=help.sh
source "${CORE_DIR}/help.sh"
# shellcheck source=prompts.sh
source "${CORE_DIR}/prompts.sh"
