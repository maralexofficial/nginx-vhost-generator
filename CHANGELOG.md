# Changelog

All notable changes to this project are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.4.0] - release candidate

### Fixed

- `error_page` rendering: the `=/path` marker form now renders as
  `error_page CODE = /path;` (`=` as its own token) instead of the
  invalid one-token `=/path`. Plain `/path` (original status kept,
  e.g. a 502 maintenance page) and `=/path` (status taken from the
  page) are now kept distinct through create, adopt and regenerate
  instead of plain directives being silently converted to the `=`
  form.

- Installer entry-point audit: `bash bootstrap.sh uninstall` added
  (local-only), uninstall removes only its own CLI links and reads
  its confirmation from the terminal, install/migrate verify with
  `nginx -t`, a failed update restores its backup on any failure
  after the backup (not only on failed verification), release
  assets now also include `uninstall.sh` and `migrate.sh`, and the
  guard allowlist carries the permanent installer entries without
  expiry.


First stable release. Version 0.3.0 was a main-only milestone and
was never published as a stable release; existing main installations
therefore receive a real update. Installers and updaters now default
to the latest stable GitHub Release and fail closed without one.

### Added

- `--regenerate DOMAIN [options]` changes marker-persisted options
  on a managed VHost with the same flags as create/adopt
  (unspecified options keep their marker value, repeatable lists
  replace, `--all` takes no option flags), plus `--no-index` to
  restore the stub index.
- Explicit `--layout subdomain|domain` choice on create/adopt and in the wizard; the subdomain parent is always derived by stripping the first label (no separate `--parent` option).

- Code-structure guard (`scripts/guard.py` + `guard.json`): warn above
  250 lines, fail above 400, god-file signals and duplicate-block
  detection. The duplicate baseline is capped at the exact current
  count, with expiring allowlist entries for the remaining installer
  loader duplication.
- Shared integration-test sandbox setup in
  `tests/integration/helper.sh`.
- Shared release-channel core in `bootstrap/release-channel.sh`:
  latest-stable resolution, `--version vX.Y.Z` pinning, explicit
  `--channel dev`, SHA256 and archive-safety verification, and
  fail-closed behavior without a main fallback.
- Shared installer mechanics in `bootstrap/installer-common.sh` and
  mocked-GitHub release installer integration tests.
- Tag-driven release workflow (`.github/workflows/release.yml`),
  reproducible runtime-allowlist artifact build
  (`scripts/build-release.sh` with `SHA256SUMS` and changelog
  release notes), `docs/RELEASING.md` with the manual fallback, and
  release-build tests.

### Changed

- Module layout: the 28 files under `src/modules/` moved into domain
  folders (`vhost/`, `adopt/`, `certbot/`, `wizard/`, `system/`);
  installer/release allowlists and ShellCheck globs follow the new
  paths. Shared test fixtures (`tests/shared/fixtures.sh`) replace
  the last duplicated test blocks — guard duplicates are now 0 and
  the duplicate cap is 0.
- Dev version identity: `main` carries `0.4.0-dev` in `VERSION` and
  every dev build/install reports `0.4.0-dev+<short-commit>`
  (`--version`, help, installer messages, install marker), so two
  different commits never show the same bare version. The bare
  `0.4.0` exists only on the tagged release: the release build and
  the stable channel refuse `-dev`, the dev channel refuses a bare
  version, and `--version v0.4.0-dev` is rejected. Immediately after
  a release, `main` moves to the next `X.Y.Z-dev`.
- Comment cleanup: guard warns on header blocks above 10 lines
  (`header_warn_lines`), history comments moved to
  `docs/ARCHITECTURE.md` section 13, essay headers shortened to
  purpose/invariant/docs reference with unique content kept in docs.


- `install.sh` and `update.sh` now default to the latest stable
  GitHub Release (SHA256-verified, fail-closed without a release);
  `main` requires explicit `--channel dev`, `--version vX.Y.Z` pins a
  release/rollback, a local clone without a selection stays local, the
  positional update ref is removed, and the ownership marker records
  channel/version/tag/ref. `migrate.sh` remains local-checkout only.
- Split the 918-line `src/modules/vhost-adopt.sh` by responsibility
  into `vhost-adopt-inspect.sh`, `vhost-adopt-render.sh`,
  `vhost-adopt.sh`, `vhost-regenerate.sh` and `vhost-delete.sh`.
  Behavior is unchanged; the existing adopt/regenerate/delete tests
  cover the split.

### Added

- Generic logrotate compression toggle `--logrotate-compress on|off`
  (default on): the managed rule now always renders `missingok`,
  `notifempty` and `sharedscripts`; on adds `compress` +
  `delaycompress`, off renders explicit `nocompress`. The setting is
  persisted as data in `/etc/nginx-vhost-generator/logrotate.conf`
  and respected by `--ensure-logrotate`, install/update/migrate and
  `--create`; the wizard prompts for it, the `--create` one-liner
  accepts it and `--show` lists it.

### Changed

- Split phase 3 (guard warn 250 / fail 400), behavior preserved:
  `vhost-create.sh` into create flow and site-directory preparation
  (`vhost-create-site.sh`); `scripts/guard.py` into config/scan/
  report/CLI and checks (`scripts/guard_checks.py`); the test files
  above the warn threshold into entry tests (setup) plus sourced
  scenario fragments, with a shared unit-test helper
  (`tests/unit/helper.sh`). No file is above the warn threshold any
  more; duplicated blocks dropped from 6 to 3 (test fixtures), and
  the duplicate baseline was lowered to the exact new count.

- Split phase 2 (guard warn 250 / fail 400), behavior preserved:
  `bootstrap/installer-common.sh` into copy/marker mechanics and
  checks/traps/source resolution (`installer-checks.sh`);
  `src/core/bootstrap.sh` into sourcing order, help text (`help.sh`)
  and prompts/dashboard (`prompts.sh`); `vhost-server-options.sh`
  into validation/parsing and marker/rendering
  (`vhost-server-render.sh`); `vhost-adopt-render.sh` into
  render/validate and replace/site structure (`vhost-adopt-site.sh`).
  All files are below the warn threshold.

- Split phase 1 (guard warn 250 / fail 400), behavior preserved:
  `vhost-wizard.sh` into prompt primitives
  (`vhost-wizard-prompts.sh`), shared create orchestration/one-liner
  and the interactive flow (`vhost-wizard-create.sh`);
  `custom-stubs.sh` into metadata, validation
  (`custom-stubs-validate.sh`) and discovery/resolution
  (`custom-stubs-discover.sh`); `stubs.sh` into render/paths, option
  fragments/validators (`stubs-options.sh`) and option parsing/state
  (`stubs-parse.sh`). All nine files are below the warn threshold.

- Guard thresholds lowered to warn 250 / fail 400 lines. The three
  files above the new fail threshold were split by responsibility
  with behavior preserved: `vhost-adopt.sh` into orchestration plus
  `vhost-adopt-plan.sh`/`vhost-adopt-apply.sh`,
  `bootstrap/release-channel.sh` into selection plus
  `release-fetch.sh`/`release-dev-clone.sh` (`bootstrap.sh`
  downloads and SHA256-verifies all three when piped), and the adopt
  integration test into sourced scenario fragments behind the same
  `test_vhost_adopt.sh` entry point. The single-file installer entry
  points (`bootstrap.sh`, `install.sh`, `update.sh`, `migrate.sh`)
  are guard-allowlisted with documented reason; shared logic stays
  in the bootstrap libraries.
- Split `vhost-adopt-inspect.sh` (507 lines) by responsibility into
  `vhost-inspect-detect.sh`, `vhost-inspect-placeholders.sh` and
  `vhost-inspect-compare.sh`; behavior unchanged.

### Fixed

- Dev-channel clone origin check accepts SSH host aliases (deploy
  keys): the origin must resolve to exactly the selected owner/repo
  slug, so `git@<alias>:owner/nginx-vhost-generator.git` works while
  foreign owners, repositories and lookalike hosts stay refused.
- Deep-audit phase 4: update backups use unique private directories
  (0700, tarball 0600), are pruned to the newest five, and rollback
  also restores the config .env, logrotate rule and config-dir mode;
  environment path/owner overrides and CERTBOT_WEBROOT are validated
  before use, and a bootstrap source equal to the install dir is
  refused; all downloads are HTTPS-only with connect/total timeouts
  and size limits.
- Deep-audit phase 3: installer copy and release build use an
  explicit runtime allowlist including file kinds (stray checkout
  files never ship or install); install/migrate refuse non-empty
  foreign installation directories and foreign CLI files; migrate is
  pipe-protected like install/update and carries a checkout .env
  over instead of losing it; the dev channel verifies clone origin,
  clean tree and branch before pulling. `dist/` and Python caches
  are gitignored.
- Deep-audit phase 2: mutating commands serialize on a global flock
  before any reads; the logrotate rule covers nested subdomain logs,
  uses the configured web owner/group, and rule backups live in the
  backup root instead of logrotate.d (where logrotate parsed them);
  stable archives are rejected for non-file entries (links, FIFOs,
  devices), setuid/setgid/sticky bits, entry count and unpacked size,
  and extraction ignores archive owner/permissions.
- Deep-audit phase 1: symlink components below the web root are
  refused by adopt/delete/backup/site-structure (no root chmod/chown
  or rm through symlinks); the Certbot guard is now an exact argument
  allowlist and the renewal check refuses stored renewal configs with
  nginx/apache authenticators, installers or hooks; values read back
  from markers/directives are re-validated with the CLI validators,
  and `--regenerate --all` validates domains from file names.
- `--adopt` accepts the plain `error_page 502 503 504 /maintenance.html;`
  form: detection and comparison normalize it to the generated
  `=/maintenance.html` form instead of reporting it unrepresentable.
- `proxy_cache off;` is representable via the new generic
  `--proxy-cache on|off` toggle (proxy/node, marker-persisted,
  detected by `--adopt`, prompted for in the wizard).

- Dev channel aligned with the wireguard-installer pattern: it no
  longer downloads an unauthenticated `main.tar.gz` archive (404 for
  private repositories). It runs inside a local git clone, pulls it
  fast-forward through its origin (deploy key / SSH alias) and
  installs from the local tree; without a clone it fails closed.
  The ownership marker records the commit, so a same-version dev
  update with a new commit is a real update instead of a no-op.

- CLI argument limits for `--create`/`--adopt` raised to 64: the
  full-parameter one-liner with every toggle exceeds the previous
  limits (19/11) and was refused with usage output.
- `--adopt` preserves the ownership of existing site content: it no
  longer runs a recursive `chown -R` over the moved site (only the
  log directory and log files it creates get the web owner), so
  application permissions such as a Laravel `storage/` tree survive
  the move. After moving a Laravel app, the generated files in
  `bootstrap/cache` (`config.php`, `routes*.php`, `events.php`,
  `services.php`, `packages.php`) are cleared, because cached
  config/routes/views can embed absolute paths of the old location
  and cause HTTP 500; they are rebuilt on the next request.

### Added

- Custom stub types (variant 3): operator-defined VHost types in
  `/etc/nginx-vhost-generator/stubs/` (`<name>.http.stub` +
  `<name>.https.stub`, optional `locations/<name>.stub`; otherwise
  the based-on builtin location fragment is used). A metadata header
  (`# NVM stub/description/extra/based-on`) declares the type:
  `based-on` selects every generic behaviour of a builtin type
  (layout, document root, option applicability, wizard prompts,
  adopt detection) and `extra` (`none|upstream|socket|redirect`,
  matching based-on) is the `--create`/`--adopt` positional argument.
  Names must match `^[a-z][a-z0-9-]*$`, builtin collisions, symlinks
  and traversal are refused, and placeholders are allowlisted at
  load. `--list-stubs` lists builtin + custom types and reports
  invalid custom stubs with their error (non-zero exit); the wizard
  and dashboard list custom types dynamically. The config marker
  keeps the custom name, so `--regenerate`/`--enable-ssl`/`--adopt`/
  `--show`/`--delete` work unchanged. The installer creates the
  stubs directory in the configuration tree; updates never overwrite
  custom stubs.
- Generic error-page system: repeatable
  `--error-page 'CODE [CODE...] =/path'` (e.g. a maintenance page
  for `502 503 504`), `--error-root PATH` for the directory holding
  the files, and `--error-snippet on|off` for the global
  error-location snippet include. All toggleable, marker-persisted,
  preserved by `--regenerate`/`--enable-ssl`, detected by `--adopt`
  (including the internal location and its root), prompted for in
  the wizard, listed by `--show`, one-liner parity. Big
  documentation: `docs/OPTIONS.md` (full options reference) and
  `docs/USER-GUIDE.md`, linked from the README.

- Generic server-level VHost options, each independently
  toggleable and marker-persisted (`# NVM ...:` markers, preserved
  by `--regenerate`/`--enable-ssl`, detected and kept by `--adopt`
  with the same flags to override or clear, prompted for in the
  wizard, listed by `--show`, one-liner parity):
  `--www-mode none|alias|to-www|to-apex` (alias serves both names;
  to-www/to-apex 301-redirect the non-canonical name to the
  canonical one), `--index 'a b'` (space-separated index files),
  `--root-return CODE`/`--no-root-return` (`location /` returns
  CODE instead of serving), `--autoindex`/`--no-autoindex`,
  repeatable `--header 'Name: value'` (`add_header ... always;`,
  injection-safe validation) with `--no-headers` to clear,
  `--charset NAME` (`off` renders none), repeatable
  `--exact-location '/path mime/type'` (exact-match file location
  with `default_type`) with `--no-exact-locations` to clear,
  `--deny-sensitive`/`--no-deny-sensitive` (deny `.env`, `.ini`,
  `.log`, `.sql`, `.sqlite`, `.bak`, `.conf`, `.dist` and similar),
  `--deny-hidden`/`--no-deny-hidden` (deny hidden files except
  `/.well-known/`; stub default on for static/php/laravel), and
  `--server-tokens`/`--no-server-tokens` (`server_tokens off;`).

- More independently toggleable, marker-persisted VHost options
  (regenerate/enable-ssl preserve, adopt detects, wizard asks,
  one-liner parity): repeatable `--allow 'METHOD =/exact/path'` /
  `--allow 'METHOD /prefix/'` (proxy/node; main location returns
  404, only allowed routes proxy via `limit_except`;
  `--no-allow` clears on adopt), `--no-intercept-errors`/
  `--intercept-errors`, validated `--max-body-size SIZE`,
  `--proxy-timeout SECONDS`, `--no-error-log`/`--error-log`, and
  marker persistence for `--no-websockets` (regenerate no longer
  restores Upgrade headers). Proxy stubs now set
  `X-Forwarded-Host $host`.

- Repeatable `--local-path /path` (proxy/node): renders an
  exact-match location that only answers loopback clients
  (`allow 127.0.0.1; allow ::1; deny all;`) and proxies to the same
  upstream, e.g. `--local-path /healthz` keeps a health endpoint
  local. Absolute exact paths only (no query/wildcards). Persisted
  per path in `# NVM local-path:` markers, preserved by
  `--regenerate` and `--enable-ssl`, detected and kept by `--adopt`
  (`--local-path` sets the list, `--no-local-paths` clears it),
  asked optionally in the wizard, one-liner parity.

- Two independently toggleable VHost options for sensitive
  upstreams: `--no-access-log`/`--access-log` renders
  `access_log off;` instead of the site log, and
  `--forwarded-for append|overwrite` (proxy/node, default append)
  sets `X-Forwarded-For` to the immediate client address instead
  of appending to a client-supplied chain. Each is persisted in
  its own marker (`# NVM access-log: off`,
  `# NVM forwarded-for: overwrite`), preserved by `--regenerate`
  and `--enable-ssl`, detected and kept by `--adopt` (which accepts
  the same flags to set or toggle back), asked separately in the
  wizard, and available in the full-parameter one-liner.

- Interactive create wizard (`--wizard`, also dashboard menu):
  guided prompts for domain, type, upstream/target/socket,
  websockets (default yes), parent domain, enable and Certbot SSL,
  with per-input validation, summary and confirmation before
  writing; prompts read from `/dev/tty`. Every wizard field has a
  `--create` CLI equivalent (`--websockets`/`--no-websockets`,
  `--enable`/`--no-enable`, `--ssl --email --method`, `--layout`,
  `--yes`) for fully non-interactive one-liners.

- `bootstrap.sh` as the single online entry point
  (`install|update|migrate`): channel logic lives exactly there
  (stable default, SHA256-verified, fail-closed; `--version` pin;
  `--channel dev` explicit with warning; selection consumed, never
  forwarded). `install.sh`/`update.sh`/`migrate.sh` are
  local-tree-only and refuse to run piped alone, pointing at the
  bootstrap. Release assets now always include `bootstrap.sh`,
  `install.sh` and `update.sh` next to the tarball, all covered by
  `SHA256SUMS`.

- Nested subdomain layout: `--create`/`--adopt --layout subdomain`
  places a subdomain under `<webroot>/<parent>/subdomains/<label>/`
  with its own `files/`, `htmldocs/` and `logs/` (outside the parent
  `htmldocs`), recorded via a `# NVM parent:` marker. `--delete` of a
  nested or non-standard-root VHost never removes parent or sibling
  directories.
- Multi-VHost adopt protection: `--adopt` refuses a config file that
  also contains VHosts for other `server_name` entries instead of
  silently dropping them. `--force` does not bypass this; split the
  file into one config per VHost first, then adopt each.

### Changed

- logrotate is now a hard requirement like nginx: `install.sh`,
  `update.sh` and `migrate.sh` check it before their first write
  and abort with guidance when it is missing and not installed on
  request (interactive yes, or `NVM_AUTO_INSTALL_DEPS=true`
  without asking; no terminal aborts instead of hanging). Certbot
  remains the only optional dependency (prompt + warn-and-continue).

### Fixed

- `--check-renewal` now passes `--no-random-sleep-on-renew` to
  `certbot renew --dry-run`, skipping Certbot's random delay of up
  to ~8 minutes per certificate in non-interactive renewal that
  made the diagnosis look like it hangs. The Certbot guard allows
  exactly this argument list and refuses every other `renew` form.

- Audit fixes: `--delete` derives the site directory from the domain
  (and parent marker) instead of trusting the config `root`, so a
  foreign or non-standard root only removes the configuration;
  `os-release` is parsed as data, never sourced; the create/adopt
  type prompt is one shared helper; HTTPS stubs use `listen 443 ssl;`
  plus `http2 on;` instead of the deprecated `listen ... http2`
  parameter (requires nginx >= 1.25.1).

- Adopt fixes from the real-config VM test: `--adopt DOMAIN TYPE
  EXTRA --yes --force` (6 arguments) is accepted; a proxy/redirect
  config whose only `root` is the shared ACME webroot no longer
  derives the site directory from it; the site structure (incl.
  `logs/`) is created/moved before `nginx -t` so redirect adopts
  validate; php/laravel stubs no longer duplicate the `try_files`
  that `snippets/fastcgi-php.conf` provides.

- ACME HTTP-01 webroot mode: the shared webroot (and any parent
  created for it) is now forced to `0755` regardless of umask, and
  an existing webroot with a restrictive mode is corrected, so the
  web server user can always read challenge files. The same
  guarantee now covers the web root in `--create` and the
  `htmldocs` structure in `--adopt`.

### Changed

- Repository slug derivation: without an explicit `NVM_REPO`,
  `install.sh`/`update.sh` now derive the GitHub `owner/repo` slug
  from the local clone's `origin` (`git remote get-url origin`,
  https/ssh/scp-style including SSH host aliases) when run
  inside/near a clone, for both the hash-verified bootstrap helper
  download and the release download. An explicit `NVM_REPO` always
  wins; without a clone/origin, or an origin that does not parse as
  this project's GitHub repository, the documented default
  `maralexofficial/nginx-vhost-generator` is used.

- Deep-audit phase 5: the release workflow uploads bootstrap.sh,
  install.sh and update.sh as their own assets next to the tarball
  and SHA256SUMS; CI and release workflows syntax-check and
  ShellCheck the root bootstrap.sh and CI runs every unit and
  integration suite; the changelog is cut into the 0.4.0 section and
  the release build refuses a non-empty [Unreleased]; help, README
  and user guide match the implemented defaults and flags, and the
  environment variables are documented.

## [0.3.0] - 2026-12-10

Version 0.3.0 (project decision 2026-12-10): the Phases 0–5 rework,
interactive dependency prompts and the nginx hard-requirement gate
release as 0.3.0; MIT license confirmed.

### Added

- Stub adjustment (project decision 2026-12-10): the `# BEGIN NVM MANAGED
  TLS ... # END NVM MANAGED TLS` block in all six HTTPS stubs moved
  from directly after `server_name` to directly after the
  `access_log`/`error_log` lines and before the central error-page
  include, so the `ssl_certificate` lines land in the node1 standard
  position (as in the manual wg.maralexno.de fix). `--create`,
  `--enable-ssl`, `--adopt` and `--regenerate` all render byte-identically
  from the moved block; the golden TLS test pins the new order.
- HTTP-01 webroot default is now the shared `/var/www/letsencrypt/`
  (node1 standard, `DEFAULT_CERTBOT_WEBROOT` derived from
  `WEB_ROOT_BASE`); `CERTBOT_WEBROOT` still overrides it per invocation,
  and there is no config-file value for it (the manager reads no general
  config file). `--create` and `--request-certificate` create the shared
  directory best-effort when it is the effective webroot. Existing
  VHosts never silently change webroot: `--adopt` and `--regenerate`
  keep the value stored in the config.
- `-NNNN` certificate tolerance: `--enable-ssl` and `--show` recognise
  suffixed certificate directories (for example
  `mail.maralexno.de-0001`). The exact `<domain>/` directory is
  preferred when it holds usable files; otherwise the highest-numbered
  `<domain>-NNNN/` directory with usable files is used
  (`certbot_certificate_dir`), and the rendered certificate lines point
  at the directory actually found. `--show` also reports an available
  but not yet enabled certificate for HTTP-only VHosts.
- `--check-renewal`: read-only renewal diagnosis. Runs exactly
  `certbot renew --dry-run` (never a real renewal, never touches Nginx
  configuration) and reports `OK: <name>` / `FAIL: <name>` per
  certificate plus a summary; on failure Certbot's output is shown.
  The Certbot guard (`certbot_assert_allowed_args`) now allows exactly
  that invocation and refuses `renew` with any extra argument as well as
  any `--nginx`/`--apache` installer mode, even with `certonly`.
- Dashboard extended to 12 entries (check certificate renewal added).
- `tests/unit/test_certbot_renewal.sh` (resolver + renewal parsing) and
  `tests/integration/test_certbot_renewal.sh` (CLI-level `--check-renewal`).

- `--adopt DOMAIN [TYPE [EXTRA]]`: takes over an existing VHost that
  was not created by this tool. Detects the type (proxy, PHP/Laravel,
  redirect, static), reads document root, log paths, upstream and
  certificate paths from the current config, backs up config and site
  directory under `/var/backups/nginx-vhost-generator/<domain>-<timestamp>/`,
  aligns the site directory to the underscored standard, re-renders the
  config from the stub, shows the full diff and replaces only after
  explicit confirmation. Configs with `# managed by Certbot` markers are
  normalized to the stub standard (plain `return 301`, cert lines after
  the log lines, Certbot comments and the duplicate redirect
  dropped). Directives the stubs cannot represent are refused by
  default; `--force` adopts anyway with a warning listing them.
  `--enable-ssl` still refuses Certbot-managed configs; `--adopt` is
  the only path that normalizes them.
- `--regenerate [DOMAIN|--all]`: re-renders managed VHosts from the
  stubs. Shows the diff and replaces only after confirmation; a VHost
  that is already up to date is reported as such without a backup or a
  prompt. `--all` confirms each changed VHost unless `--yes` is given.
- `--delete DOMAIN`: removes a managed VHost only. Prints a plan, backs
  up config and site directory, disables the VHost, then removes the
  config and the site directory. Unmanaged configurations are refused.
- Installer, updater, migrator and uninstaller in the docker-watchdog
  pattern: `install.sh` (first install only, refuses silent reinstall),
  `update.sh` (refuses without an install, shows old → new, no-op when
  current, downgrade guard, backup under
  `/opt/nginx-vhost-generator/backup/<timestamp>/`, preserves `.env`,
  keeps user-edited stubs as `<name>.stub.new`, verifies with
  `nginx -t` + `--list` smoke check and rolls back on failure),
  `migrate.sh` (moves a clone checkout into the canonical layout without
  touching VHosts), `uninstall.sh` (removes the tool; VHost configs,
  site directories, certificates and the logrotate rule are never
  removed; `--purge` also removes `/etc/nginx-vhost-generator`).
  Canonical paths: `/opt/nginx-vhost-generator`, CLI symlink
  `/usr/local/bin/nginx-vhost-generator`, config
  `/etc/nginx-vhost-generator`. Ownership marker
  `.nvm-install` and stub manifest `.stub-manifest` (sha256) guard
  reinstall and stub preservation.
- `src/modules/dependencies.sh`: nginx hard-requirement gate
  (`dependencies_require_nginx()`): `install.sh`, `update.sh` and
  `migrate.sh` check nginx before their first write and abort with
  guidance when it is missing and not installed on request
  (declined, or no terminal) — nothing is written, so the script
  can simply be re-run after nginx is installed manually.
  `NVM_AUTO_INSTALL_DEPS=true` installs nginx without asking. The
  remaining missing dependencies (certbot, logrotate) are installed
  from APT only after an explicit interactive yes (one prompt per
  dependency, default No, answer read from `/dev/tty`); without a
  terminal the installer warns and continues for those two. The
  managed logrotate rule is still ensured even when the binary is
  declined. `logrotate_install()` was removed; the shared APT
  installer is `dependencies_apt_install()`.
  `dependencies_ensure_all()` was renamed to
  `dependencies_ensure_optional()` (certbot + logrotate only).
- `src/modules/backup.sh` (`vhost_backup_dir`, `vhost_backup_config`,
  `vhost_backup_site`) and `src/modules/vhost-adopt.sh`
  (`vhost_adopt`, `vhost_regenerate`, `vhost_delete`, type detection,
  placeholder reading, Certbot normalization, unrepresentable-directive
  detection, site-directory safety checks).
- Dashboard extended: list, show, request certificate, enable HTTPS,
  adopt, regenerate, delete and ensure log rotation (11 entries).
- `docs/LIVE-TEST.md`: checklist for the first real `nginx -t` on node1
  (daylight, one SSH session; needs the maintainer's separate go-ahead).
- `tests/unit/test_vhost_adopt.sh` and
  `tests/integration/test_vhost_adopt.sh` (adopt of hand-written and
  Certbot-touched configs, unrepresentable-directive refusal and
  `--force`, already-managed refusal, regenerate no-op and re-render,
  regenerate `--all`, delete with backup and refusal paths, CLI smoke
  test including the symlink invocation), and
  `tests/integration/test_install.sh` (install from checkout with mocked
  apt-get/nginx, reinstall refusal, update no-op, upgrade 0.3.0 → 0.4.0
  with backup and stub preservation, downgrade guard, migrate, uninstall
  and `--purge`).
- `--list`: lists managed VHosts (domain, type, enabled state, SSL
  state); configs without the `# NVM type:` marker are counted and
  noted, not listed. `--show DOMAIN`: prints one VHost's details
  (config path, type, document root / upstream / redirect target /
  PHP-FPM socket, log paths, SSL certificate state, enabled state).
  Both commands are read-only and do not require root.
- `--ensure-logrotate`: creates or checks the managed logrotate rule
  `/etc/logrotate.d/nginx-vhosts` (daily, rotate 14,
  `create 0640 www-data adm`, postrotate `invoke-rc.d nginx rotate`).
  A rule file without the managed header is refused unchanged; a
  changed managed rule is backed up (`<file>.bak-<timestamp>`) before
  replacement. When the `logrotate` binary is missing, the rule file is
  still written, but the command warns loudly and exits non-zero —
  silently pretending rotation works would be worse.
- `src/modules/vhost-list.sh` (`vhost_list`, `vhost_show`,
  `vhost_is_enabled`, `vhost_has_ssl`, `vhost_redirect_target`) and
  `src/modules/logrotate.sh` (`logrotate_rule_content`,
  `logrotate_write_rule`, `logrotate_ensure_rule`,
  `logrotate_binary_available`).
- `LOGROTATE_CONFIG` environment variable (default
  `/etc/logrotate.d/nginx-vhosts`).
- `tests/unit/test_vhost_list.sh` and
  `tests/integration/test_vhost_list.sh` (list/show fields for every
  type, unmanaged handling, redirect target behind the HTTPS redirect,
  certificate presence/missing reporting, logrotate rule content and
  write logic, missing-`logrotate`-binary path, CLI smoke test through
  the real entry point).

### Changed

- nginx is a hard requirement for `install.sh`, `update.sh` and
  `migrate.sh`: all three run `dependencies_require_nginx()` before
  their first write and abort with guidance when nginx is missing
  and not installed on request (declined, or no terminal) — nothing
  is written or changed, so the script can simply be re-run after
  nginx is installed manually. This supersedes the warn-and-continue
  nginx behavior from the interactive-prompts change above, and
  reverts the `update.sh` `nginx -t` skip from that change:
  verification is mandatory again and rolls back on failure.
  certbot and logrotate stay optional: the scripts ask
  interactively about each missing one and install it from APT only
  on an explicit yes (default No, one prompt per dependency, answer
  read from `/dev/tty`). Without a terminal the installer warns
  and continues for those two; `NVM_AUTO_INSTALL_DEPS=true`
  installs missing dependencies without asking. This supersedes the
  Phase 4 behavior where `logrotate` was installed from APT
  automatically and nginx/certbot missing only warned.
  The nginx prompt additionally warns that installing nginx from APT
  starts the nginx service immediately and binds ports 80/443 (on a
  host where nginx is deliberately absent or another web server runs,
  that changes the running system); certbot and logrotate carry no
  such note (no service, no ports).
- `tests/unit/test_dependencies.sh` (prompt yes/no/mixed answers via a
  real PTY, no-terminal path, `NVM_AUTO_INSTALL_DEPS`, gate cases:
  present/yes/no/no-terminal/auto-install/APT failure) and
  `tests/integration/test_install.sh` extended (no-TTY install installs
  nothing, auto-install installs logrotate + certbot + nginx,
  install/update/migrate without nginx abort cleanly with nothing
  written and succeed on re-run after nginx is installed).

### Changed

- `--create` now ensures the logrotate rule best-effort after every
  creation: the rule file is written or checked, and a missing
  `logrotate` binary only warns — creation never fails because rotation
  is not (yet) configured.
- The existing integration tests set `LOGROTATE_CONFIG` to a temp path
  so the create-time logrotate hook never writes the real
  `/etc/logrotate.d/nginx-vhosts` during tests.
- `VERSION` file (`0.2.0`); `APP_VERSION` is now read from it, with a
  `0.2.0` fallback when the file is unavailable.
- `docs/ARCHITECTURE.md` (15-section template): components, stub
  engine, data flow, configuration, security model, testing strategy,
  decisions and constraints. The documented target layout already
  includes the Phase 4 packaging (`install.sh`, `update.sh`,
  `migrate.sh`, `uninstall.sh`, canonical paths under
  `/opt/nginx-vhost-generator`).
- Stub system (Phase 1): user-editable templates under
  `src/templates/*.stub` (one stub per VHost type and per protocol
  block: HTTP stub + HTTPS stub) plus `src/templates/locations/*.stub`
  for the `location /` block of each type. The generator only replaces
  placeholders; everything else in a stub stays exactly as the user
  wrote it. New types `proxy`, `node` and `redirect` ship as stub
  templates; `--create` wiring for them follows in Phase 2.
- `src/core/stubs.sh`: the placeholder engine (`stub_render`). After
  rendering, any remaining `@@...@@` placeholder fails loudly.
- Regression test for `$` variables surviving rendering byte-identical
  (`$host`, `$uri`, `$query_string`, `$http_upgrade`, ...); the
  2026-12-08 incident where a config rewrite lost `$` variables must
  never recur.
- Golden test "TLS from stub == expected config": `--enable-ssl` output
  is compared byte-for-byte against the expected configuration.
- Generated configurations now carry a `# NVM type: <type>` marker as
  their first line so later commands know which stub rendered them.
- `tests/unit/test_stubs.sh` (stub rendering, placeholder checks,
  `$` passthrough, document-root and type-marker helpers).
- `--create` for `proxy`, `node` and `redirect` VHosts (Phase 2):
  proxy/node take a required upstream `host:port` (`@@UPSTREAM@@`,
  validated); redirect takes a required target URL
  (`@@REDIRECT_TARGET@@`, validated); proxy-only VHosts have `logs/`
  only, no `htmldocs/` or `files/`.
- `tests/unit/test_certbot_rule.sh`: guards the certificate rule with a
  static scan of the shipped code for config-editing Certbot
  invocations plus a runtime assertion that the issued command starts
  with `certonly` (mocked Certbot, DNS-01 and HTTP-01 including the
  `CERTBOT_WEBROOT` override).
- `CERTBOT_WEBROOT` environment variable: overrides the HTTP-01 webroot
  (node1 standard: shared `/var/www/letsencrypt/`); the
  `/.well-known/acme-challenge/` location in every stub serves from it
  via the new `@@ACME_WEBROOT@@` placeholder.
- HTTP/2 (`http2` on `listen 443 ssl`) and the central error pages
  (`include /etc/nginx/snippets/global-error-location.conf;`) in every
  HTTPS stub.
- `LICENSE` (MIT).

### Changed

- The CLI resolves its own install directory via `readlink -f` on
  `${BASH_SOURCE[0]}`: invoking it through the `/usr/local/bin`
  symlink created by the installer works (previously it failed with
  `<install-dir>/src/core/bootstrap.sh: No such file or directory`).
- `vhost_ensure_site_structure` (now shared with adopt) only creates
  missing log files; existing log files moved with the site directory
  keep their content.
- `--enable-ssl` no longer rewrites the generated configuration with
  Perl regular expressions. It renders the HTTPS server block from the
  type's HTTPS stub and re-renders the HTTP block from the type's HTTP
  stub with the `location /` block replaced by the HTTPS redirect. TLS
  1.2/1.3, session cache, no HSTS, HTTP-01 location, rollback, locking
  and validation behaviour are unchanged.
- Laravel document root is now `htmldocs/public` instead of `htmldocs`.
- HTTP-01 certificate requests use the document root read from the
  managed VHost configuration instead of assuming
  `<domain>/htmldocs` (or `CERTBOT_WEBROOT` when set); this keeps
  webroot validation correct for Laravel VHosts.
- Per-VHost directories now use underscored names
  (`/var/www/<domain_underscored>/`, e.g. `example.com` →
  `example_com`); config file names stay `<domain>.conf`.
- The PHP-FPM default socket is now `/run/php/php8.4-fpm.sock`; `--create`
  for PHP/Laravel no longer requires the socket argument.
- `--enable-ssl` refuses configurations containing `managed by Certbot`
  markers instead of silently re-rendering over Certbot's changes.
- `certbot_request_certificate` refuses to run Certbot without
  `certonly`; certificate requests are always `certbot certonly`.
- `vhost_render_config` (sed-based) is replaced by `stub_render`
  (placeholder substitution with leftover-placeholder verification).
- Templates moved from `src/templates/*.conf` to
  `src/templates/*.stub` (HTTP stub + HTTPS stub per type).
- README rewritten to the docker-watchdog template; version and phase
  statements are now consistent (`0.2.0`, no "Phase 3.4").
- `docs/tls-activation.md` describes stub-based TLS activation;
  `docs/certbot-integration.md` no longer refers to "Phase 3.4".

### Removed

- The Perl dependency of `--enable-ssl` (`vhost-ssl.sh` no longer
  requires `perl`).
- The `vhost-ssl.sh` Perl rewrite is deleted; there is no longer any
  code that edits a generated configuration with regular expressions.

### Fixed

- Laravel VHosts previously used `htmldocs` as the document root;
  Laravel requires the `public` directory.

## [0.2.0] - 2026-12-05

The shipped state at the start of the rework, reconstructed from the
README (the git history contains a single commit).

### Added

- `--create DOMAIN TYPE [PHP_FPM_SOCKET]` for `static`, `php` and
  `laravel` VHosts; `--enable` and `--disable`; interactive dashboard.
- `--request-certificate DOMAIN METHOD EMAIL [--wildcard]` (HTTP-01
  webroot or Cloudflare DNS-01, including wildcard certificates).
- `--enable-ssl DOMAIN`: TLS 1.2/1.3 for an existing Certbot
  certificate, HTTP-to-HTTPS redirect, HTTP-01 challenge location
  preserved, atomic replacement with rollback on validation or reload
  failure, per-VHost lock.
- Templates `static.conf`, `php.conf`, `laravel.conf` rendered with
  `@@DOMAIN@@`, `@@WEB_ROOT@@`, `@@ACCESS_LOG@@`, `@@ERROR_LOG@@` and
  `@@PHP_FPM_SOCKET@@` placeholders.
- Domain and PHP-FPM socket validation; `.env` parsed as data, never
  sourced; Cloudflare token file must be root-owned with mode `0600`.
- Unit tests, isolated integration tests with mocked `nginx` and
  `systemctl`, `bash -n` and ShellCheck in CI.
- `docs/certbot-integration.md` and `docs/tls-activation.md`.
