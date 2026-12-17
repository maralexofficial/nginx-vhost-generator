#!/usr/bin/env bash
# Shared installer steps for install.sh, update.sh and migrate.sh.
#
# This file is sourced from the validated source tree (local checkout,
# verified stable release payload or explicit dev archive), never
# downloaded on its own. The entrypoints keep their own policy:
# install refuses reinstall, update owns version comparison, backup,
# stub preservation and rollback, migrate is local-checkout only.
# The mechanics that must stay identical live here: source-file
# validation, module sourcing for the nginx gate, copying the program
# files, ownership marker, stub manifest, command links and the
# optional-dependency/logrotate step.
#
# The sourcing entrypoint defines info/success/warn/fail first.

# nvm_installer_require_source_files SOURCE_ROOT
nvm_installer_require_source_files() {
    local source_root="$1" required
    for required in \
        bin/nginx-vhost-generator \
        .env.example \
        VERSION \
        bootstrap.sh \
        install.sh \
        update.sh \
        migrate.sh \
        uninstall.sh \
        bootstrap/release-channel.sh \
        bootstrap/release-fetch.sh \
        bootstrap/release-dev-clone.sh \
        bootstrap/installer-common.sh \
        src/core/config.sh \
        src/core/helpers.sh \
        src/core/ui.sh \
        src/core/stubs.sh \
        src/core/stubs-options.sh \
        src/core/stubs-parse.sh \
        src/core/custom-stubs.sh \
        src/core/custom-stubs-validate.sh \
        src/core/custom-stubs-discover.sh \
        src/modules/dependencies.sh \
        src/modules/logrotate.sh; do
        [[ -f "$source_root/$required" ]] \
            || fail "Required source file is missing: $required"
    done
    [[ -d "$source_root/src/templates" ]] \
        || fail "Required source directory is missing: src/templates"
}

# nvm_installer_source_version SOURCE_ROOT
# Prints the validated plain MAJOR.MINOR.PATCH version of a source tree.
nvm_installer_source_version() {
    local version
    version="$(tr -d '[:space:]' < "$1/VERSION")"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || fail "Source version is not a plain MAJOR.MINOR.PATCH version: ${version:-none}"
    printf '%s' "$version"
}

# nvm_installer_source_modules SOURCE_ROOT
# Sources the application modules needed for the nginx hard-requirement
# gate and the optional-dependency step. Call exactly once per
# entrypoint run: config.sh declares readonly variables, so sourcing
# it a second time would fail.
nvm_installer_source_modules() {
    APP_ROOT="$1"
    export APP_ROOT
    # shellcheck disable=SC1091
    source "$1/src/core/config.sh"
    # shellcheck disable=SC1091
    source "$1/src/core/helpers.sh"
    # shellcheck disable=SC1091
    source "$1/src/core/ui.sh"
    # shellcheck disable=SC1091
    source "$1/src/modules/dependencies.sh"
    # shellcheck disable=SC1091
    source "$1/src/modules/logrotate.sh"
}

# nvm_installer_copy_source SOURCE_ROOT INSTALL_DIR
# Copies the program files. Local state that must never travel into an
# installation is excluded: VCS data, secrets, the inspection report,
# tests, a previous ownership marker/stub manifest and backups.
nvm_installer_copy_source() {
    local source_root="$1" install_dir="$2"
    local source_real install_real
    source_real="$(cd -- "$source_root" && pwd -P)"
    install_real="$(cd -- "$install_dir" && pwd -P)"
    [[ "$source_real" != "$install_real" ]] || return 0
    tar -C "$source_root" \
        --exclude=.git \
        --exclude=.env \
        --exclude=REPORT.md \
        --exclude=tests \
        --exclude=.nvm-install \
        --exclude=.stub-manifest \
        --exclude=backup \
        -cf - . | tar -C "$install_dir" -xf -
}

# nvm_installer_chmod_entrypoints INSTALL_DIR
nvm_installer_chmod_entrypoints() {
    chmod 0755 \
        "$1/bin/nginx-vhost-generator" \
        "$1/bootstrap.sh" \
        "$1/install.sh" \
        "$1/update.sh" \
        "$1/migrate.sh" \
        "$1/uninstall.sh" \
        "$1/bootstrap/release-channel.sh" \
        "$1/bootstrap/release-fetch.sh" \
        "$1/bootstrap/release-dev-clone.sh" \
        "$1/bootstrap/installer-common.sh"
}

# nvm_installer_write_marker INSTALL_DIR SOURCE CHANNEL VERSION TAG REF [COMMIT]
# The marker proves ownership and records where the installed tree came
# from. It never contains secrets. TAG/REF may be empty.
nvm_installer_write_marker() {
    local install_dir="$1" source="$2" channel="$3" version="$4"
    local tag="${5:-}" ref="${6:-}" commit="${7:-}" marker="$1/.nvm-install"
    if [[ -e "$marker" || -L "$marker" ]]; then
        [[ -f "$marker" && ! -L "$marker" \
            && "$(head -n 1 "$marker")" == "nginx-vhost-generator:system:v1" ]] \
            || fail "Installation ownership marker is invalid: $marker"
    fi
    {
        printf 'nginx-vhost-generator:system:v1\n'
        printf 'source=%s\n' "$source"
        printf 'channel=%s\n' "$channel"
        printf 'version=%s\n' "$version"
        printf 'tag=%s\n' "$tag"
        printf 'ref=%s\n' "$ref"
        printf 'commit=%s\n' "$commit"
    } > "$marker"
    chmod 0600 "$marker"
}

# nvm_installer_write_stub_manifest INSTALL_DIR
# Checksums of the installed stubs. update.sh uses them to tell
# user-edited stubs (kept, new version installed as .stub.new) from
# untouched stubs (replaced).
nvm_installer_write_stub_manifest() {
    (
        cd -- "$1/src/templates" || fail "Installed templates directory is missing."
        find . -name '*.stub' -type f | sort | xargs sha256sum > "$1/.stub-manifest"
    )
}

# nvm_installer_ensure_config_dirs CONFIG_DIR
# Creates the configuration directory and the custom-stubs directory
# inside it (stubs/ + stubs/locations/). Existing content is never
# touched: custom stubs survive every update byte-identical because
# they live in the configuration tree, not the program tree.
# Symlinks or plain files in their place are refused.
nvm_installer_ensure_config_dirs() {
    local config_dir="$1" dir
    for dir in "$config_dir" "$config_dir/stubs" "$config_dir/stubs/locations"; do
        [[ ! -L "$dir" ]] || fail "Refusing a symlinked configuration directory: $dir"
        if [[ -e "$dir" && ! -d "$dir" ]]; then
            fail "Configuration path exists but is not a directory: $dir"
        fi
    done
    install -d -o root -g root -m 0700 "$config_dir"
    install -d -o root -g root -m 0700 "$config_dir/stubs" "$config_dir/stubs/locations"
}

# nvm_installer_install_links INSTALL_DIR BIN_DIR
nvm_installer_install_links() {
    install -d -m 0755 "$2"
    ln -sf -- "$1/bin/nginx-vhost-generator" "$2/nginx-vhost-generator"
    ln -sf -- "$1/uninstall.sh" "$2/nginx-vhost-generator-uninstall"
}

# nvm_installer_ensure_optional INSTALL_DIR TARGET
# The optional dependency (certbot) is never installed silently:
# dependencies_ensure_optional asks first (default No, prompt on
# /dev/tty, NVM_AUTO_INSTALL_DEPS=true installs without asking)
# and declining only warns. The managed logrotate rule is ensured
# either way. nginx and logrotate are settled by the
# hard-requirement gates before this runs and are not asked about
# again.
nvm_installer_ensure_optional() {
    APP_ROOT="$1"
    export APP_ROOT
    dependencies_ensure_optional
    logrotate_ensure_rule >/dev/null 2>&1 \
        || warn "Continuing without a logrotate rule: run '$2 --ensure-logrotate' later."
}

# --- Entrypoint bootstrap shared by install.sh/update.sh/migrate.sh ---
# install.sh, update.sh and migrate.sh source this file from
# their local tree; bootstrap.sh owns all downloading.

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
# forwarded). Without it, the local tree next to the entrypoint is
# the source and nothing is downloaded. OFFLINE_DIR is update.sh's
# offline/test hook.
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
        return 0
    fi
    if [[ -n "${NVM_BOOTSTRAP_SOURCE_ROOT:-}" ]]; then
        [[ -d "$NVM_BOOTSTRAP_SOURCE_ROOT" ]] \
            || fail "Bootstrap source tree does not exist: $NVM_BOOTSTRAP_SOURCE_ROOT"
        SOURCE_ROOT="$(cd -- "$NVM_BOOTSTRAP_SOURCE_ROOT" && pwd -P)"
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
    info "$verb from local source tree: $SOURCE_ROOT (development checkout; use bash bootstrap.sh --channel stable or --version vX.Y.Z to download a release instead)."
}

# nvm_installer_load_validated_source SOURCE_ROOT SOURCE_CHANNEL
# Validates the source tree and sets NVM_INSTALLER_SOURCE_VERSION.
nvm_installer_load_validated_source() {
    nvm_installer_require_source_files "$1"
    NVM_INSTALLER_SOURCE_VERSION="$(nvm_installer_source_version "$1")"
    if [[ "$2" != "local" && -n "${NVM_BOOTSTRAP_VERSION:-}" \
        && "$NVM_INSTALLER_SOURCE_VERSION" != "$NVM_BOOTSTRAP_VERSION" ]]; then
        fail "Downloaded source version $NVM_INSTALLER_SOURCE_VERSION does not match the resolved version $NVM_BOOTSTRAP_VERSION (fail-closed)."
    fi
}
