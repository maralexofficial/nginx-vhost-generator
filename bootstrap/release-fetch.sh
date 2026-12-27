#!/usr/bin/env bash
# Stable-release fetch: SHA256, archive safety, payload version checks.
# Every failure is fail-closed, never a main fallback; update SHA256 in
# bootstrap.sh on change. See docs/RELEASING.md.

nvm_channel_sha256_of_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        nvm_channel_fail "sha256sum is required to verify the stable release archive (fail-closed)."
    fi
}

# Reject archives with absolute paths, parent-directory components
# or link entries before anything is extracted.
nvm_channel_validate_archive() {
    local archive="$1" entry listing
    listing="$(tar -tzf "$archive" 2>/dev/null)" \
        || nvm_channel_fail "Downloaded stable release archive is not a readable tar.gz (fail-closed)."
    while IFS= read -r entry; do
        [[ -n "$entry" ]] || continue
        case "$entry" in
            /*|../*|*/../*|*/..)
                nvm_channel_fail "Unsafe entry in stable release archive: $entry (fail-closed)." ;;
        esac
    done <<< "$listing"
    local verbose count total
    verbose="$(tar -tvzf "$archive" 2>/dev/null)" \
        || nvm_channel_fail "Downloaded stable release archive is not a readable tar.gz (fail-closed)."
    # Only regular files and directories; no links, FIFOs, devices,
    # sockets, and no setuid/setgid/sticky permission bits. Extraction
    # runs as root, so special entries must never reach the disk.
    if printf '%s\n' "$verbose" | grep -Eq '^[^d-]'; then
        nvm_channel_fail "Stable release archive contains non-file entries (fail-closed)."
        return 1
    fi
    if printf '%s\n' "$verbose" | awk '{print $1}' | grep -Eq '[sStT]'; then
        nvm_channel_fail "Stable release archive contains setuid/setgid/sticky entries (fail-closed)."
        return 1
    fi
    count="$(printf '%s\n' "$verbose" | grep -c .)"
    if [[ "$count" -gt 5000 ]]; then
        nvm_channel_fail "Stable release archive has too many entries (fail-closed)."
        return 1
    fi
    total="$(printf '%s\n' "$verbose" | awk '{s += $3} END {print s + 0}')"
    if [[ "$total" -gt 268435456 ]]; then
        nvm_channel_fail "Stable release archive is too large unpacked (fail-closed)."
        return 1
    fi
}

nvm_channel_download_archive() {
    local archive="$1" staging="$2"
    local repository="https://github.com/$NVM_RELEASE_REPO"
    local api_url api_json tag version asset asset_pattern
    local expected actual matches
    api_json="$staging/release.json"
    if [[ -n "$NVM_RELEASE_VERSION_PIN" ]]; then
        api_url="https://api.github.com/repos/$NVM_RELEASE_REPO/releases/tags/v$NVM_RELEASE_VERSION_PIN"
    else
        api_url="https://api.github.com/repos/$NVM_RELEASE_REPO/releases/latest"
    fi

    curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --connect-timeout 15 --max-time 120 \
        -H "Accept: application/vnd.github+json" \
        -H "User-Agent: nginx-vhost-generator-installer" \
        --max-filesize 5242880 "$api_url" -o "$api_json" \
        || nvm_channel_fail "Could not resolve a stable Nginx VHost Manager release from GitHub. Refusing to fall back to main (fail-closed); check connectivity, or use --channel dev explicitly for a development build."

    if grep -Eq '"draft"[[:space:]]*:[[:space:]]*true' "$api_json"; then
        nvm_channel_fail "Resolved GitHub release is a draft. Refusing to fall back to main (fail-closed)."
    fi
    if grep -Eq '"prerelease"[[:space:]]*:[[:space:]]*true' "$api_json"; then
        nvm_channel_fail "Resolved GitHub release is a prerelease, not a stable release. Refusing to fall back to main (fail-closed)."
    fi

    tag="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$api_json" | head -n 1)"
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || nvm_channel_fail "Stable release tag is missing or invalid: '${tag:-none}'. Refusing to fall back to main (fail-closed)."
    if [[ -n "$NVM_RELEASE_VERSION_PIN" && "$tag" != "v$NVM_RELEASE_VERSION_PIN" ]]; then
        nvm_channel_fail "Requested release v$NVM_RELEASE_VERSION_PIN was not found (resolved: $tag). Refusing to fall back to main (fail-closed)."
    fi

    version="${tag#v}"
    asset="nginx-vhost-generator-$version.tar.gz"
    asset_pattern="${asset//./\\.}"
    grep -Eq "\"name\"[[:space:]]*:[[:space:]]*\"$asset_pattern\"" "$api_json" \
        || nvm_channel_fail "Stable release $tag does not provide the asset $asset. Refusing to fall back to main (fail-closed)."
    grep -Eq '"name"[[:space:]]*:[[:space:]]*"SHA256SUMS"' "$api_json" \
        || nvm_channel_fail "Stable release $tag does not provide SHA256SUMS. Refusing to fall back to main (fail-closed)."

    nvm_channel_info "Downloading Nginx VHost Manager $tag from GitHub (stable channel)..."
    curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --connect-timeout 15 --max-time 120 \
        --max-filesize 67108864 "$repository/releases/download/$tag/$asset" -o "$archive" \
        || nvm_channel_fail "Could not download the stable release asset $asset. Refusing to fall back to main (fail-closed)."
    curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --connect-timeout 15 --max-time 120 \
        --max-filesize 1048576 "$repository/releases/download/$tag/SHA256SUMS" -o "$staging/SHA256SUMS" \
        || nvm_channel_fail "Could not download SHA256SUMS for stable release $tag. Refusing to install an unverified archive (fail-closed)."

    matches="$(awk -v f="$asset" '$2 == f || $2 == "*" f {print $1}' "$staging/SHA256SUMS")"
    [[ "$(printf '%s\n' "$matches" | grep -c .)" == "1" && "$matches" =~ ^[0-9a-fA-F]{64}$ ]] \
        || nvm_channel_fail "SHA256SUMS for stable release $tag has no unique valid entry for $asset. Refusing to install an unverified archive (fail-closed)."
    expected="$(printf '%s' "$matches" | tr '[:upper:]' '[:lower:]')"
    actual="$(nvm_channel_sha256_of_file "$archive")"
    [[ "$actual" == "$expected" ]] \
        || nvm_channel_fail "SHA256 mismatch for $asset (expected $expected, got $actual). Refusing to install a corrupted or tampered archive."
    nvm_channel_success "SHA256 verified for $asset."

    nvm_channel_validate_archive "$archive"
    NVM_RELEASE_RESOLVED_VERSION="$version"
    NVM_RELEASE_RESOLVED_TAG="$tag"
}

nvm_channel_verify_source_version() {
    local source_root="$1" found=""
    [[ -f "$source_root/VERSION" ]] && found="$(tr -d '[:space:]' < "$source_root/VERSION")"
    [[ "$found" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-dev)?$ ]] \
        || nvm_channel_fail "Downloaded source contains no valid VERSION (found: '${found:-none}'). Refusing to continue (fail-closed)."
    if [[ "$NVM_RELEASE_CHANNEL" == "stable" && "$found" == *-dev ]]; then
        nvm_channel_fail "Stable release contains a development version ($found); bare MAJOR.MINOR.PATCH exists only on the tagged release. Refusing to continue (fail-closed)."
    fi
    if [[ "$NVM_RELEASE_CHANNEL" == "dev" && "$found" != *-dev ]]; then
        nvm_channel_fail "Dev channel source contains a bare release version ($found); main must carry MAJOR.MINOR.PATCH-dev. Refusing to continue (fail-closed)."
    fi
    if [[ "$NVM_RELEASE_CHANNEL" == "stable" && "$found" != "$NVM_RELEASE_RESOLVED_VERSION" ]]; then
        nvm_channel_fail "Downloaded stable release contains version $found, expected $NVM_RELEASE_RESOLVED_VERSION. Refusing to continue (fail-closed)."
    fi
    NVM_RELEASE_RESOLVED_VERSION="$found"
}

# nvm_channel_clone_root_in DIR: top level of the git clone
# containing DIR, only when that tree is this project and has an
