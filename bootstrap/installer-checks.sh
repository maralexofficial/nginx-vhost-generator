#!/usr/bin/env bash
# Installer checks, traps and source resolution (split from installer-common.sh).
info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

NVM_INSTALLER_TRAP_LABEL="Installation"
nvm_installer_error_trap() {
    local exit_code=$?
    trap - ERR
    fail "$NVM_INSTALLER_TRAP_LABEL stopped after an unexpected command failure (exit code $exit_code). Review the preceding output."
}
nvm_installer_signal_trap() {
    trap - "$1"
    warn "$NVM_INSTALLER_TRAP_LABEL aborted by $1."
    exit "$2"
}
nvm_installer_cleanup() {
    if [[ -n "${TEMP_DIR:-}" && -d "$TEMP_DIR" ]]; then rm -rf -- "$TEMP_DIR"; fi
}
# nvm_installer_traps LABEL
nvm_installer_traps() {
    NVM_INSTALLER_TRAP_LABEL="$1"
    trap nvm_installer_error_trap ERR
    trap 'nvm_installer_signal_trap INT 130' INT
    trap 'nvm_installer_signal_trap TERM 143' TERM
    trap nvm_installer_cleanup EXIT
}

# nvm_installer_require_linux_root LABEL SCRIPT INSTALL_DIR BIN_DIR CONFIG_DIR
# SCRIPT may be empty (migrate.sh has no one-liner).
nvm_installer_require_linux_root() {
    [[ "$(uname -s)" == "Linux" ]] || fail "Nginx VHost Manager currently supports Linux only."
    if [[ "$(id -u)" -ne 0 && ( "$3" == "/opt/nginx-vhost-generator" || "$4" == "/usr/local/bin" || "$5" == "/etc/nginx-vhost-generator" ) ]]; then
        if [[ -n "$2" ]]; then
            fail "Run the $1 as root via the bootstrap: curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/bootstrap.sh | sudo bash -s -- ${2%.sh}"
        fi
        fail "Run the $1 as root."
    fi
}

nvm_installer_require_commands() {
    local command_name
    for command_name in bash tar install ln readlink; do
        command -v "$command_name" >/dev/null 2>&1 || fail "Required command not found: $command_name"
    done
}

# nvm_installer_validate_paths INSTALL_DIR BIN_DIR CONFIG_DIR TEST_MODE
nvm_installer_validate_paths() {
    if [[ "$4" != "true" ]]; then
        [[ "$1" == "/opt/nginx-vhost-generator" ]] || fail "Refusing a non-standard installation directory outside test mode: $1"
        [[ "$2" == "/usr/local/bin" && "$3" == "/etc/nginx-vhost-generator" ]] || fail "Refusing overridden system paths outside test mode."
    fi
    [[ "$1" == /* && "$1" != "/" && "$1" != "/opt" && "$1" != "/usr" && "$1" != "/usr/local" && "$1" != "/var" && "$1" != "/etc" ]] || fail "Unsafe installation directory path: $1"
    [[ "${1##*/}" == "nginx-vhost-generator" ]] || fail "Installation directory must be named nginx-vhost-generator."
    [[ ! -L "$1" ]] || fail "Refusing a symlinked installation directory: $1"
    if [[ -e "$1" && ! -d "$1" ]]; then fail "Installation path exists but is not a directory: $1"; fi
    if [[ -d "$1" ]]; then
        local existing_real
        existing_real="$(cd -- "$1" && pwd -P)"
        [[ "$existing_real" == "$1" ]] || fail "Installation path contains a symlink or non-canonical component: $1"
    fi
}

# nvm_installer_resolve_source SCRIPT_PATH INSTALL_DIR VERB [OFFLINE_DIR]
# Sets SOURCE_ROOT, SOURCE_CHANNEL, SOURCE_TAG, SOURCE_REF. Channel
# logic lives exactly once in bootstrap.sh: it passes the verified
# source tree via NVM_BOOTSTRAP_* env (selection consumed, never
nvm_installer_resolve_source() {
    local script_path="$1" install_dir="$2" verb="$3" offline_dir="${4:-}"
    # shellcheck disable=SC2034
    SOURCE_CHANNEL="local"
    # shellcheck disable=SC2034
    SOURCE_TAG=""
    # shellcheck disable=SC2034
    SOURCE_REF=""
    # shellcheck disable=SC2034
    SOURCE_COMMIT=""
    if [[ -n "${NVM_CHANNEL:-}" || -n "${NVM_VERSION:-}" || -n "${NVM_REF:-}" ]]; then
        fail "Channel selection lives in bootstrap.sh: bash bootstrap.sh install|update [--channel stable|dev] [--version vX.Y.Z]"
    fi
    if [[ -n "$offline_dir" ]]; then
        [[ -z "${NVM_BOOTSTRAP_SOURCE_ROOT:-}" ]] \
            || fail "NVM_UPDATE_SOURCE_DIR (offline/test hook) cannot be combined with a bootstrap source."
        [[ -d "$offline_dir" ]] || fail "Update source directory does not exist: $offline_dir"
        SOURCE_ROOT="$(cd -- "$offline_dir" && pwd -P)"
        [[ "$SOURCE_ROOT" != "$install_dir" ]] || fail "The installed tree cannot be its own update source."
        # shellcheck disable=SC2034
        SOURCE_COMMIT="$(git -c safe.directory='*' -C "$SOURCE_ROOT" rev-parse HEAD 2>/dev/null || true)"
        [[ "$SOURCE_COMMIT" =~ ^[0-9a-f]{40}$ ]] || SOURCE_COMMIT=""
        return 0
    fi
    if [[ -n "${NVM_BOOTSTRAP_SOURCE_ROOT:-}" ]]; then
        [[ -d "$NVM_BOOTSTRAP_SOURCE_ROOT" ]] \
            || fail "Bootstrap source tree does not exist: $NVM_BOOTSTRAP_SOURCE_ROOT"
        SOURCE_ROOT="$(cd -- "$NVM_BOOTSTRAP_SOURCE_ROOT" && pwd -P)"
        [[ "$SOURCE_ROOT" != "$install_dir" ]] \
            || fail "Bootstrap source tree must not be the installation directory."
        SOURCE_CHANNEL="${NVM_BOOTSTRAP_CHANNEL:-local}"
        # shellcheck disable=SC2034
        SOURCE_TAG="${NVM_BOOTSTRAP_TAG:-}"
        # shellcheck disable=SC2034
        SOURCE_REF="${NVM_BOOTSTRAP_REF:-}"
        # shellcheck disable=SC2034
        SOURCE_COMMIT="${NVM_BOOTSTRAP_COMMIT:-}"
        return 0
    fi
    [[ -n "$script_path" && -f "$script_path" ]] \
        || fail "Local-tree-only entrypoint: use bash bootstrap.sh install|update instead of piping this script."
    SOURCE_ROOT="$(cd -- "$(dirname -- "$script_path")" && pwd -P)"
    [[ "$SOURCE_ROOT" != "$install_dir" ]] \
        || fail "The installed tree cannot be its own source. Use bash bootstrap.sh update."
    # shellcheck disable=SC2034
    SOURCE_COMMIT="$(git -c safe.directory='*' -C "$SOURCE_ROOT" rev-parse HEAD 2>/dev/null || true)"
    [[ "$SOURCE_COMMIT" =~ ^[0-9a-f]{40}$ ]] || SOURCE_COMMIT=""
    info "$verb from local source tree: $SOURCE_ROOT (development checkout; use bash bootstrap.sh --channel stable or --version vX.Y.Z to download a release instead)."
}

# nvm_installer_load_validated_source SOURCE_ROOT SOURCE_CHANNEL
# Validates the source tree and sets NVM_INSTALLER_SOURCE_VERSION.
nvm_installer_load_validated_source() {
    nvm_installer_require_source_files "$1"
    NVM_INSTALLER_SOURCE_VERSION="$(nvm_installer_source_version "$1")"
    if [[ "$2" == "stable" && "$NVM_INSTALLER_SOURCE_VERSION" == *-dev ]]; then
        fail "Stable channel source is a development version ($NVM_INSTALLER_SOURCE_VERSION); bare MAJOR.MINOR.PATCH exists only on the tagged release (fail-closed)."
    fi
    if [[ "$2" == "dev" && "$NVM_INSTALLER_SOURCE_VERSION" != *-dev ]]; then
        fail "Dev channel source is a bare release version ($NVM_INSTALLER_SOURCE_VERSION); main must carry MAJOR.MINOR.PATCH-dev (fail-closed)."
    fi
    if [[ "$2" != "local" && -n "${NVM_BOOTSTRAP_VERSION:-}" \
        && "$NVM_INSTALLER_SOURCE_VERSION" != "$NVM_BOOTSTRAP_VERSION" ]]; then
        fail "Downloaded source version $NVM_INSTALLER_SOURCE_VERSION does not match the resolved version $NVM_BOOTSTRAP_VERSION (fail-closed)."
    fi
}

# Refuses a non-empty installation directory without our ownership
# marker: install/migrate must never take over a foreign directory.
nvm_installer_refuse_foreign_install_dir() {
    local install_dir="$1"
    [[ -d "$install_dir" ]] || return 0
    if [[ -f "$install_dir/.nvm-install" && ! -L "$install_dir/.nvm-install" \
        && "$(head -n 1 "$install_dir/.nvm-install")" == "nginx-vhost-generator:system:v1" ]]; then
        return 0
    fi
    if [[ -n "$(find "$install_dir" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
        fail "Installation directory exists and is not managed by this tool (no ownership marker): $install_dir. Refusing to take it over; move it away first."
    fi
}
