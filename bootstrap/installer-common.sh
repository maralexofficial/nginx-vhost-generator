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
        bootstrap/installer-checks.sh \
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
    # Explicit runtime allowlist (same set as scripts/build-release.sh),
    # never a denylist copy of the whole checkout: stray files or
    # symlinks in a checkout must not land in the installation.
    local -a allow_files=(.env.example CHANGELOG.md LICENSE README.md
        VERSION bootstrap.sh install.sh update.sh migrate.sh uninstall.sh)
    local -a allow_dirs=(bin bootstrap docs src)
    local item
    for item in "${allow_files[@]}"; do
        [[ -f "$source_root/$item" && ! -L "$source_root/$item" ]] \
            || fail "Allowlisted source file is missing or a symlink: $item"
    done
    for item in "${allow_dirs[@]}"; do
        [[ -d "$source_root/$item" && ! -L "$source_root/$item" ]] \
            || fail "Allowlisted source directory is missing or a symlink: $item"
        if find "$source_root/$item" -type l -print -quit | grep -q .; then
            fail "Allowlisted source directory contains a symlink: $item"
        fi
        if find "$source_root/$item" ! -type d ! -type f -print -quit | grep -q .; then
            fail "Allowlisted source directory contains a special file: $item"
        fi
    done
    # Only known runtime file kinds inside the allowlisted dirs are
    # copied; anything else in the checkout stays behind.
    local -a copy_list=("${allow_files[@]}")
    local found
    while IFS= read -r -d '' found; do
        case "$found" in
            bin/nginx-vhost-generator|bootstrap/*.sh|docs/*.md|\
            src/core/*.sh|src/modules/*.sh|src/templates/*.stub|\
            src/templates/locations/*.stub) copy_list+=("$found") ;;
        esac
    done < <(cd "$source_root" && find bin bootstrap docs src -type f -print0)
    tar -C "$source_root" -cf - "${copy_list[@]}" \
        | tar --no-same-owner --no-same-permissions -C "$install_dir" -xf -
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
        "$1/bootstrap/installer-common.sh" \
        "$1/bootstrap/installer-checks.sh"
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
    local link target
    for link in "$2/nginx-vhost-generator" "$2/nginx-vhost-generator-uninstall"; do
        case "$link" in
            *-uninstall) target="$1/uninstall.sh" ;;
            *) target="$1/bin/nginx-vhost-generator" ;;
        esac
        if [[ -e "$link" || -L "$link" ]]; then
            # Only replace our own link; a foreign file/link at the
            # CLI path is never silently overwritten.
            [[ -L "$link" && "$(readlink -- "$link")" == "$target" ]] \
                || fail "Refusing to overwrite foreign file at CLI path: $link"
        fi
        ln -sf -- "$target" "$link"
    done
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
# Checks/traps/source resolution live in the sibling module; sourced
# here so entrypoints keep loading a single file.
# shellcheck source=installer-checks.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/installer-checks.sh"
