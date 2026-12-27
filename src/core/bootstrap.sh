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
# shellcheck source=../modules/certbot/certbot.sh
source "${APP_ROOT}/src/modules/certbot/certbot.sh"
# shellcheck source=../modules/certbot/certbot-issue.sh
source "${APP_ROOT}/src/modules/certbot/certbot-issue.sh"
# shellcheck source=../modules/certbot/certbot-renewal.sh
source "${APP_ROOT}/src/modules/certbot/certbot-renewal.sh"
# shellcheck source=../modules/vhost/vhost-ssl.sh
source "${APP_ROOT}/src/modules/vhost/vhost-ssl.sh"
# shellcheck source=../modules/vhost/vhost-create-site.sh
source "${APP_ROOT}/src/modules/vhost/vhost-create-site.sh"
# shellcheck source=../modules/vhost/vhost-create.sh
source "${APP_ROOT}/src/modules/vhost/vhost-server-options.sh"
# shellcheck source=../modules/vhost/vhost-server-render.sh
source "${APP_ROOT}/src/modules/vhost/vhost-server-render.sh"
source "${APP_ROOT}/src/modules/vhost/vhost-create.sh"
# shellcheck source=../modules/wizard/vhost-wizard-prompts.sh
source "${APP_ROOT}/src/modules/wizard/vhost-wizard-prompts.sh"
# shellcheck source=../modules/wizard/vhost-wizard.sh
source "${APP_ROOT}/src/modules/wizard/vhost-wizard.sh"
# shellcheck source=../modules/wizard/vhost-wizard-create.sh
source "${APP_ROOT}/src/modules/wizard/vhost-wizard-create.sh"
# shellcheck source=../modules/vhost/vhost-enable.sh
source "${APP_ROOT}/src/modules/vhost/vhost-enable.sh"
# shellcheck source=../modules/vhost/vhost-disable.sh
source "${APP_ROOT}/src/modules/vhost/vhost-disable.sh"
# shellcheck source=../modules/vhost/vhost-list.sh
source "${APP_ROOT}/src/modules/vhost/vhost-list.sh"
# shellcheck source=../modules/system/dependencies.sh
source "${APP_ROOT}/src/modules/system/dependencies.sh"
# shellcheck source=../modules/system/logrotate.sh
source "${APP_ROOT}/src/modules/system/logrotate.sh"
# shellcheck source=../modules/system/backup.sh
source "${APP_ROOT}/src/modules/system/backup.sh"
# shellcheck source=../modules/adopt/vhost-inspect-detect.sh
source "${APP_ROOT}/src/modules/adopt/vhost-inspect-detect.sh"
# shellcheck source=../modules/adopt/vhost-inspect-placeholders.sh
source "${APP_ROOT}/src/modules/adopt/vhost-inspect-placeholders.sh"
# shellcheck source=../modules/adopt/vhost-inspect-validate.sh
source "${APP_ROOT}/src/modules/adopt/vhost-inspect-validate.sh"
# shellcheck source=../modules/adopt/vhost-inspect-compare.sh
source "${APP_ROOT}/src/modules/adopt/vhost-inspect-compare.sh"
# shellcheck source=../modules/adopt/vhost-adopt-render.sh
source "${APP_ROOT}/src/modules/adopt/vhost-adopt-render.sh"
# shellcheck source=../modules/adopt/vhost-adopt-site.sh
source "${APP_ROOT}/src/modules/adopt/vhost-adopt-site.sh"
# shellcheck source=../modules/adopt/vhost-adopt-plan.sh
source "${APP_ROOT}/src/modules/adopt/vhost-adopt-plan.sh"
# shellcheck source=../modules/adopt/vhost-adopt-apply.sh
source "${APP_ROOT}/src/modules/adopt/vhost-adopt-apply.sh"
# shellcheck source=../modules/adopt/vhost-adopt.sh
source "${APP_ROOT}/src/modules/adopt/vhost-adopt.sh"
# shellcheck source=../modules/vhost/vhost-regenerate.sh
source "${APP_ROOT}/src/modules/vhost/vhost-regenerate.sh"
# shellcheck source=../modules/vhost/vhost-delete.sh
source "${APP_ROOT}/src/modules/vhost/vhost-delete.sh"

app_init() { ui_init; certbot_startup_check "${1:-false}"; }
# shellcheck source=help.sh
source "${CORE_DIR}/help.sh"
# shellcheck source=prompts.sh
source "${CORE_DIR}/prompts.sh"
