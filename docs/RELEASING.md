# Releasing nginx-vhost-generator

Production installs run tagged stable releases only. A push to
`main` never deploys anything; `main` is reachable solely through
the explicit `--channel dev`. This document is the maintainer
checklist for cutting a stable release.

## Release contract

- One repository, development directly on `main`, no release
  branches.
- On `main`, `VERSION` always carries the next release version with
  a `-dev` suffix (currently `0.4.0-dev`). A dev build or install
  reports itself everywhere a version is shown (`--version`, help,
  install/update/migrate messages, install marker) as
  `X.Y.Z-dev+<short-commit>`, so two different commits never present
  the same bare version. The bare `X.Y.Z` exists only on the tagged
  release; `scripts/build-release.sh` refuses a `-dev` `VERSION`,
  the stable channel refuses a `-dev` payload, the dev channel
  refuses a bare version, and `--version vX.Y.Z-dev` is rejected.
- A stable release is a tag `vX.Y.Z` whose version matches the
  `VERSION` file and a non-empty `## [X.Y.Z]` section in
  `CHANGELOG.md`.
- Release assets are exactly:
  - `nginx-vhost-generator-X.Y.Z.tar.gz`
  - `bootstrap.sh`, `install.sh`, `update.sh`, `uninstall.sh`,
    `migrate.sh` (standalone entrypoints)
  - `SHA256SUMS` covering every asset
- The tarball is built by `scripts/build-release.sh` from an
  explicit runtime allowlist (entrypoints, `bin/`, `bootstrap/`,
  `docs/`, `src/`, README, LICENSE, CHANGELOG, VERSION,
  `.env.example`). Tests, CI configuration, the code guard, local
  reports and `.env` files are never packaged.
- The build is reproducible: same tree and `SOURCE_DATE_EPOCH`
  produce byte-identical artifacts (sorted entries, owner/group
  `0:0`, fixed mtime, `gzip -n`, normalized modes, entrypoints
  `0755`).
- Release notes come from the `CHANGELOG.md` section, extracted to
  `RELEASE-NOTES.md` by the build script.
- A published tag is never moved. A bad stable release is fixed by
  a new patch release, not by rewriting history.

## Automated path (GitHub Actions)

`.github/workflows/release.yml` runs only on a `vX.Y.Z` tag push.
It verifies tag/`VERSION`/`CHANGELOG` agreement, runs the code
guard, Bash syntax checks, ShellCheck, the full unit suite and the
full integration suite, builds the artifact with
`SOURCE_DATE_EPOCH` from the tagged commit, and creates the GitHub
Release with all assets and the changelog notes. It never deploys
to a server.

Workflow files cannot be written by the snapshot push tooling; the
maintainer uploads `ci.yml`, `ci-guard.yml` and `release.yml`
manually through the GitHub web UI after the code push. While the
GitHub account billing lock blocks Actions jobs, the workflow is
prepared but cannot prove a release; use the manual fallback below
and treat the first green workflow run as a separate verification.

## Manual fallback (no Actions)

Build and verify everything locally from the exact tagged commit:

```bash
git checkout vX.Y.Z
python3 scripts/guard.py .
bash tests/unit/test_release_build.sh
# full unit + integration suites and ShellCheck, as in ci.yml
SOURCE_DATE_EPOCH="$(git log -1 --format=%ct)" \
  bash scripts/build-release.sh --tag vX.Y.Z --output-dir dist
cd dist && sha256sum --check SHA256SUMS && ls -l
```

Then create the GitHub Release in the web UI:

1. Choose the existing tag `vX.Y.Z` (create it from the verified
   commit if it does not exist yet).
2. Title: `nginx-vhost-generator vX.Y.Z`.
3. Paste the contents of `dist/RELEASE-NOTES.md` as the notes.
4. Attach the tarball, `bootstrap.sh`, `install.sh`, `update.sh`,
   `uninstall.sh`, `migrate.sh`
   and `SHA256SUMS`. A release without the tarball/SHA256SUMS makes the stable
   installer fail closed, so never publish first and attach later
   without immediately completing the upload.
5. Mark it as the latest release; do not mark it as a prerelease.

## Checklist

1. Cut the version: set `VERSION` from `X.Y.Z-dev` to the bare
   `X.Y.Z` (only for the tagged release commit), and make
   `CHANGELOG.md` (`## [X.Y.Z]` section with date), README and
   `docs/ARCHITECTURE.md` agree on the version.
2. Full local verification is green: guard, `bash -n`, ShellCheck,
   unit tests, integration tests, workflow YAML.
3. Clean installed-tree acceptance passed: install from the built
   tarball into an empty tree, run the installed CLI through its
   symlink, update from the previous stable fixture, and confirm
   `.env`/edited stubs survive.
4. Node1 live acceptance with the release candidate passed in one
   batched SSH session (see `docs/LIVE-TEST.md`) before tagging.
5. Maintainer explicitly approves the tag and release.
6. Tag `vX.Y.Z` is created on the verified commit; the release is
   published with all assets and changelog notes.
7. After publication, verify from a clean environment:
   - the release is marked Latest and is not a draft/prerelease,
   - all assets download and `sha256sum --check SHA256SUMS`
     passes,
   - the stable one-liner installs the new version,
   - `--version vX.Y.Z` installs exactly that version,
   - `--channel dev` still warns and follows `main`.
8. Only then, with separate maintainer approval, update production
   hosts through the stable channel, with backup and healthcheck.
9. Immediately after the release, move `main` to the next release
   version with a `-dev` suffix (e.g. `0.4.1-dev` or `0.5.0-dev`)
   and open the next changelog section, so `main` never carries the
   bare released version.

## Rollback

Pin the previous stable release and allow the downgrade:

```bash
curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/bootstrap.sh | sudo bash -s -- update --version vX.Y.Z --allow-downgrade
```

The updater backs up the current installation before replacing it
and rolls back automatically when verification fails.
