#!/usr/bin/env bash
set -Eeuo pipefail

# Build the reproducible stable-release artifact.
#
# The tarball is built from an explicit runtime allowlist, never from
# "everything in the checkout": tests, CI configuration, the code
# guard, local reports and secrets cannot leak into a release. The
# same source tree and SOURCE_DATE_EPOCH always produce the same
# bytes (sorted entries, owner/group 0:0, fixed mtime, gzip -n,
# normalized modes).
#
# Usage:
#   bash scripts/build-release.sh [--tag vX.Y.Z] [--output-dir DIR]
#   bash scripts/build-release.sh --check-only [--tag vX.Y.Z]
#
# Outputs in the output directory (default: dist/):
#   nginx-vhost-generator-X.Y.Z.tar.gz
#   bootstrap.sh, install.sh, update.sh  (standalone assets)
#   SHA256SUMS  (covers every asset)
#   RELEASE-NOTES.md   (extracted from CHANGELOG.md, not an asset)

ROOT_DIR="${NVM_RELEASE_SOURCE_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)}"
OUTPUT_DIR="dist"
TAG=""
CHECK_ONLY=false
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-}"

fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }

usage() {
    printf 'Usage: bash scripts/build-release.sh [--tag vX.Y.Z] [--output-dir DIR] [--check-only]\n'
    printf '  --tag vX.Y.Z      Release tag; must match the VERSION file.\n'
    printf '  --output-dir DIR  Artifact directory (default: dist).\n'
    printf '  --check-only      Validate tag/VERSION/CHANGELOG/allowlist only.\n'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --tag)
            [[ $# -ge 2 ]] || fail "--tag requires a value (vX.Y.Z)."
            TAG="$2"; shift 2 ;;
        --tag=*) TAG="${1#--tag=}"; shift ;;
        --output-dir)
            [[ $# -ge 2 ]] || fail "--output-dir requires a value."
            OUTPUT_DIR="$2"; shift 2 ;;
        --output-dir=*) OUTPUT_DIR="${1#--output-dir=}"; shift ;;
        --check-only) CHECK_ONLY=true; shift ;;
        *) fail "Unknown option: $1. See build-release.sh --help." ;;
    esac
done

[[ -f "$ROOT_DIR/VERSION" ]] || fail "VERSION file is missing: $ROOT_DIR/VERSION"
VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || fail "VERSION is not a plain MAJOR.MINOR.PATCH version: ${VERSION:-none}"
if [[ -n "$TAG" && "$TAG" != "v$VERSION" ]]; then
    fail "Release tag $TAG does not match VERSION $VERSION."
fi
TAG="v$VERSION"
ASSET="nginx-vhost-generator-$VERSION.tar.gz"
TOP_DIR="nginx-vhost-generator-$VERSION"

# Runtime allowlist: exactly what an installed tree needs.
ALLOWLIST_FILES=(
    .env.example
    CHANGELOG.md
    LICENSE
    README.md
    VERSION
    bootstrap.sh
    install.sh
    update.sh
    migrate.sh
    uninstall.sh
)
ALLOWLIST_DIRS=(
    bin
    bootstrap
    docs
    src
)
ENTRYPOINTS=(
    bin/nginx-vhost-generator
    bootstrap.sh
    install.sh
    update.sh
    migrate.sh
    uninstall.sh
    bootstrap/release-channel.sh
    bootstrap/release-fetch.sh
    bootstrap/release-dev-clone.sh
    bootstrap/installer-common.sh
    bootstrap/installer-checks.sh
)

for file in "${ALLOWLIST_FILES[@]}"; do
    [[ -f "$ROOT_DIR/$file" && ! -L "$ROOT_DIR/$file" ]] \
        || fail "Allowlisted release file is missing or a symlink: $file"
done
for dir in "${ALLOWLIST_DIRS[@]}"; do
    [[ -d "$ROOT_DIR/$dir" && ! -L "$ROOT_DIR/$dir" ]] \
        || fail "Allowlisted release directory is missing or a symlink: $dir"
    if find "$ROOT_DIR/$dir" -type l -print -quit | grep -q .; then
        fail "Allowlisted release directory contains a symlink: $dir"
    fi
    if find "$ROOT_DIR/$dir" ! -type d ! -type f -print -quit | grep -q .; then
        fail "Allowlisted release directory contains a special file: $dir"
    fi
done
# Directory allowlists are not wholesale: only known runtime file
# kinds may ship, so a stray src/token.txt cannot enter a release.
while IFS= read -r -d '' file; do
    case "$file" in
        bin/nginx-vhost-generator|bootstrap/*.sh|docs/*.md|\
        src/core/*.sh|src/modules/*.sh|src/templates/*.stub|\
        src/templates/locations/*.stub) ;;
        *) fail "File is not on the runtime allowlist: $file" ;;
    esac
done < <(cd "$ROOT_DIR" && find bin bootstrap docs src -type f -print0)
for entrypoint in "${ENTRYPOINTS[@]}"; do
    [[ -f "$ROOT_DIR/$entrypoint" ]] \
        || fail "Release entrypoint is missing: $entrypoint"
done

# A non-empty [Unreleased] section means the changelog was not cut
# for this release; building would ship stale release notes.
if awk '/^## \[Unreleased\]/{found=1;next} found && /^## \[/{exit} found && /[^[:space:]]/{print; exit}' \
        "$ROOT_DIR/CHANGELOG.md" | grep -q .; then
    fail "CHANGELOG.md [Unreleased] is not empty: cut it into the $VERSION section before releasing."
fi

# Release notes come from the CHANGELOG section for this version.
[[ -f "$ROOT_DIR/CHANGELOG.md" ]] || fail "CHANGELOG.md is missing."
NOTES_TMP="$(mktemp)"
trap 'rm -f -- "$NOTES_TMP"' EXIT
awk -v version="$VERSION" '
    $0 ~ "^## \\[" version "\\]" { found=1; next }
    found && /^## \[/ { exit }
    found { print }
' "$ROOT_DIR/CHANGELOG.md" > "$NOTES_TMP"
# Trim leading/trailing blank lines for the emptiness check.
if ! grep -q '[^[:space:]]' "$NOTES_TMP"; then
    fail "CHANGELOG.md has no non-empty section for $VERSION."
fi

if [[ "$CHECK_ONLY" == true ]]; then
    success "Release check passed for $TAG (VERSION and CHANGELOG agree, allowlist complete)."
    exit 0
fi

if [[ -z "$SOURCE_DATE_EPOCH" ]]; then
    if git -C "$ROOT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        SOURCE_DATE_EPOCH="$(git -C "$ROOT_DIR" log -1 --format=%ct)"
    else
        SOURCE_DATE_EPOCH=0
    fi
fi
[[ "$SOURCE_DATE_EPOCH" =~ ^[0-9]+$ ]] \
    || fail "SOURCE_DATE_EPOCH is not a Unix timestamp: $SOURCE_DATE_EPOCH"

mkdir -p -- "$OUTPUT_DIR"
OUTPUT_DIR="$(cd -- "$OUTPUT_DIR" && pwd -P)"
STAGING="$(mktemp -d)"
trap 'rm -rf -- "$STAGING"; rm -f -- "$NOTES_TMP"' EXIT
mkdir -p -- "$STAGING/$TOP_DIR"

for file in "${ALLOWLIST_FILES[@]}"; do
    cp -a -- "$ROOT_DIR/$file" "$STAGING/$TOP_DIR/$file"
done
for dir in "${ALLOWLIST_DIRS[@]}"; do
    cp -a -- "$ROOT_DIR/$dir" "$STAGING/$TOP_DIR/$dir"
done

# Normalize modes: directories and entrypoints 0755, everything else
# 0644. Snapshot pushes strip executable bits, so the artifact must
# not inherit whatever modes the checkout happens to have.
find "$STAGING/$TOP_DIR" -type d -exec chmod a-st,u=rwx,go=rx {} +
find "$STAGING/$TOP_DIR" -type f -exec chmod a-st,u=rw,go=r {} +
for entrypoint in "${ENTRYPOINTS[@]}"; do
    chmod a-st,u=rwx,go=rx "$STAGING/$TOP_DIR/$entrypoint"
done

# Sorted entry list + fixed owner/mtime + gzip -n = reproducible bytes.
(
    cd -- "$STAGING"
    find "$TOP_DIR" -print | LC_ALL=C sort > "$STAGING/file-list.txt"
    tar --sort=name --owner=0 --group=0 --numeric-owner \
        --mtime="@$SOURCE_DATE_EPOCH" --no-recursion \
        -cf - -T "$STAGING/file-list.txt" | gzip -n > "$OUTPUT_DIR/$ASSET"
)
cp -- "$NOTES_TMP" "$OUTPUT_DIR/RELEASE-NOTES.md"
# Standalone entrypoint assets next to the tarball, always.
for asset_script in bootstrap.sh install.sh update.sh; do
    cp -- "$ROOT_DIR/$asset_script" "$OUTPUT_DIR/$asset_script"
    chmod 0755 "$OUTPUT_DIR/$asset_script"
done
(
    cd -- "$OUTPUT_DIR"
    sha256sum "$ASSET" bootstrap.sh install.sh update.sh > SHA256SUMS
    sha256sum --check SHA256SUMS >/dev/null
)

# Verify the artifact we just built: no forbidden paths, VERSION
# inside matches, entrypoints executable.
listing="$(tar -tzf "$OUTPUT_DIR/$ASSET")"
if printf '%s\n' "$listing" | sort | uniq -d | grep -q .; then
    fail "Release artifact contains duplicate entries."
fi
for forbidden in '/tests/' '/.github/' '/.git/' '/REPORT\.md$' '/\.env$' \
    '/scripts/guard\.py$' '/guard\.json$' '\.stub\.new$'; do
    if printf '%s\n' "$listing" | grep -Eq "$forbidden"; then
        fail "Release artifact contains a forbidden path matching: $forbidden"
    fi
done
printf '%s\n' "$listing" | grep -Fxq "$TOP_DIR/VERSION" \
    || fail "Release artifact does not contain $TOP_DIR/VERSION."
extracted_version="$(tar -xzOf "$OUTPUT_DIR/$ASSET" "$TOP_DIR/VERSION" | tr -d '[:space:]')"
[[ "$extracted_version" == "$VERSION" ]] \
    || fail "Release artifact VERSION is $extracted_version, expected $VERSION."
verbose="$(tar -tvzf "$OUTPUT_DIR/$ASSET")"
for entrypoint in "${ENTRYPOINTS[@]}"; do
    printf '%s\n' "$verbose" | grep -E "^-rwxr-xr-x .* $TOP_DIR/$entrypoint\$" >/dev/null \
        || fail "Release entrypoint is not 0755 in the artifact: $entrypoint"
done

info "Release artifact: $OUTPUT_DIR/$ASSET"
info "Entrypoint assets: $OUTPUT_DIR/bootstrap.sh, install.sh, update.sh"
info "Checksum file:    $OUTPUT_DIR/SHA256SUMS"
info "Release notes:    $OUTPUT_DIR/RELEASE-NOTES.md"
success "Built $ASSET for $TAG (SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH)."
