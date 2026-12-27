# ARCHITECTURE.md — Project Architecture

> Repository-specific reference. Keep this document aligned with the actual
> implementation. Planned items are marked as such; do not present them as
> implemented.

## 1. Project overview

- **Project name:** Nginx VHost Manager (`nginx-vhost-generator`)
- **Purpose:** Generate and manage Nginx virtual hosts on Debian 13 from
  user-editable stub templates. The generator only replaces placeholders;
  everything else in a stub stays exactly as the user wrote it, so every
  user can adapt the generated VHosts to their own needs before generating.
- **Current version:** 0.4.0-dev on `main` (next release 0.4.0, not yet tagged); dev builds report `0.4.0-dev+<short-commit>` (`VERSION` file; `APP_VERSION` is read from it, `APP_DISPLAY_VERSION` adds the commit)
- **Status:** Rework Phases 0–5 complete (foundations, stubs as the
  single source of truth, node1 standard, `--list`/`--show`/logrotate,
  `--adopt`/`--regenerate`/`--delete` + docker-watchdog-style packaging,
  Certbot alignment, interactive dependency prompts, nginx
  hard-requirement gate). Release conversion Phases 0–4 (code guard,
  adopt-module split, integration-test helper, shared
  release-channel core, installer/updater wiring, release workflow,
  reproducible artifact build and 0.4.0-dev release candidate) are complete
  locally; the first stable release is 0.4.0 and does not
  exist yet, so the stable one-liner currently fails closed. The first real
  `nginx -t` on node1 is still open — see `docs/LIVE-TEST.md`.
- **Primary users / use cases:** Server administrators managing Nginx
  VHosts on a Debian host: create/enable/disable VHosts, request Let's
  Encrypt certificates, enable HTTPS from stubs, adopt existing VHosts,
  regenerate managed VHosts from stubs, delete VHosts with backup.

## 2. Technology stack

| Area | Technology | Version / notes |
|---|---|---|
| Language(s) | Bash | Bash 5+, `set -Eeuo pipefail` |
| Runtime | Debian 13, root privileges for system changes | `nginx -t` validation, `systemctl`/`service` reload |
| TLS / certificates | Certbot | HTTP-01 webroot or Cloudflare DNS-01; TLS 1.2/1.3 |
| Testing | Bash test scripts with mocked `nginx`/`systemctl` | Unit + isolated integration tests, no network |
| Lint / static analysis | ShellCheck (`--severity=warning`), `bash -n`, code guard (`scripts/guard.py`) | Enforced in CI |
| CI | GitHub Actions (`ubuntu-24.04` / `ubuntu-latest`) | Syntax, unit tests, integration tests (sudo), ShellCheck, code guard |
| Deployment / hosting | Latest stable GitHub Release by default (`install.sh`/`update.sh`), explicit dev channel, pinned release, or local clone | Installed under `/opt/nginx-vhost-generator`; CLI symlink `/usr/local/bin/nginx-vhost-generator` |

## 3. Repository structure

Modules live in domain folders under `src/modules/` (`vhost/`,
`adopt/`, `certbot/`, `wizard/`, `system/`) — no flat module dump;
the path names the responsibility.

| Path | Responsibility |
|---|---|
| `bin/nginx-vhost-generator` | CLI entry point, argument parsing, exit codes |
| `bootstrap/release-channel.sh` | Release-channel selection for `bootstrap.sh`: stable/dev/version selection and validation, repository slug resolution; sources the two fetch modules below (all three SHA256-verified by `bootstrap.sh` when downloaded), fail-closed without a main fallback |
| `bootstrap/release-fetch.sh` | Stable fetching: GitHub Release resolution/download, SHA256 + archive-safety + payload-VERSION verification |
| `bootstrap/release-dev-clone.sh` | Dev fetching: local clone detection, fast-forward pull through clone origin, fetch dispatch, local-source detection |
| `scripts/build-release.sh` | Reproducible stable artifact build from an explicit runtime allowlist; tag/VERSION/CHANGELOG verification, normalized modes, `SHA256SUMS`, changelog release notes |
| `bootstrap/installer-common.sh` | Shared installer mechanics for `install.sh`/`update.sh`/`migrate.sh`: copy, marker with channel/version/tag/ref, stub manifest, links, optional dependencies; sources `installer-checks.sh` |
| `bootstrap/installer-checks.sh` | Installer checks: traps, root/path validation, source resolution/validation |
| `src/core/bootstrap.sh` | Sourcing order |
| `src/core/help.sh` | CLI help text |
| `src/core/prompts.sh` | Interactive prompts and dashboard |
| `src/core/config.sh` | Constants (`APP_NAME`, `APP_VERSION`, `APP_DISPLAY_VERSION` with `-dev+<short-commit>`, default paths) |
| `src/core/helpers.sh` | Generic helpers: command checks, root check, domain validation, `nginx -t`/reload, config-directive reading |
| `src/core/stubs.sh` | Stub engine: placeholder substitution (`stub_render`), stub path resolution |
| `src/core/stubs-options.sh` | Generic option fragments/validators: forwarded-for, local paths, allow rules, body size, proxy timeout, option markers |
| `src/core/stubs-parse.sh` | Generic option state: defaults, shared flag parsing, applying proxy options, marker read-back, VHost type marker reading |
| `src/core/custom-stubs.sh` | Custom stub types: builtin registry, metadata header parsing/checks |
| `src/core/custom-stubs-validate.sh` | Custom stub validation at load: placeholder allowlist, file/symlink checks, loading a validated definition |
| `src/core/custom-stubs-discover.sh` | Custom stub discovery in `/etc/nginx-vhost-generator/stubs/`, type resolution (`vhost_stub_resolve`: builtin or custom, based-on + extra), `--list-stubs` |
| `src/core/ui.sh` | Terminal output (colours, status, info/warning/error), `ui_confirm` |
| `src/modules/vhost/vhost-create.sh` | `--create`: option validation, rendering, atomic write |
| `src/modules/vhost/vhost-create-site.sh` | `--create`: document-root derivation, site-directory preparation, cleanup |
| `src/modules/vhost/vhost-server-options.sh` | Generic server-level options (`--www-mode`, `--index`, `--root-return`, `--autoindex`, `--header`, `--charset`, `--exact-location`, `--deny-sensitive`, `--deny-hidden`, `--server-tokens`): validation, shared flag parser |
| `src/modules/vhost/vhost-server-render.sh` | Server options: `# NVM ...:` marker printing, applying the options to a rendered serving block, www redirect block |
| `src/modules/vhost/vhost-enable.sh` | `--enable`: symlink + `nginx -t` + reload, rollback |
| `src/modules/vhost/vhost-disable.sh` | `--disable`: remove symlink + `nginx -t` + reload, rollback |
| `src/modules/vhost/vhost-ssl.sh` | `--enable-ssl`: render HTTPS block from stub, atomic replace, rollback |
| `src/modules/certbot/certbot.sh` | Certbot availability check, optional APT install (Debian 13 only) |
| `src/modules/certbot/certbot-issue.sh` | `--request-certificate`: HTTP-01 webroot / Cloudflare DNS-01 |
| `src/modules/certbot/certbot-renewal.sh` | `--check-renewal`: read-only `certbot renew --dry-run` diagnosis |
| `src/modules/wizard/vhost-wizard.sh` | Interactive wizard orchestration |
| `src/modules/wizard/vhost-wizard-prompts.sh` | Wizard prompts for the shared option set |
| `src/modules/wizard/vhost-wizard-create.sh` | Wizard create/adopt dispatch |
| `src/modules/vhost/vhost-list.sh` | `--list`/`--show`: managed VHosts, details, enabled/SSL state |
| `src/modules/system/dependencies.sh` | Interactive dependency handling for `install.sh`/`update.sh`/`migrate.sh`: `dependencies_require_nginx()` and `dependencies_require_logrotate()` are the hard-requirement gates (run before the first write in all three scripts, abort with guidance when nginx/logrotate is missing and not installed on request); `dependencies_prompt_install()` asks for the optional missing dependency (certbot) and installs from APT only on an explicit yes; `NVM_AUTO_INSTALL_DEPS=true` installs without asking |
| `src/modules/system/logrotate.sh` | `--ensure-logrotate`: managed rule; the binary is a hard requirement enforced by `install.sh`/`update.sh`/`migrate.sh` (see `dependencies.sh`) — the CLI itself never installs packages |
| `src/modules/system/backup.sh` | `vhost_backup_dir`, `vhost_backup_config`, `vhost_backup_site` (config copy + verified site tarball under `$BACKUP_ROOT/<domain>-<timestamp>/`) |
| `src/modules/adopt/vhost-inspect-detect.sh` | Existing-config detection: comment stripping, type detection, loopback/allow location detection |
| `src/modules/adopt/vhost-inspect-placeholders.sh` | Placeholder and option-marker reading from existing configs |
| `src/modules/adopt/vhost-inspect-validate.sh` | Re-validation of marker/directive values read back from configs |
| `src/modules/adopt/vhost-inspect-compare.sh` | Adopt comparison: normalization, intended-change rewrites, unrepresentable-directive detection |
| `src/modules/adopt/vhost-adopt-render.sh` | Full-config rendering from stubs, `nginx -t` validation |
| `src/modules/adopt/vhost-adopt-site.sh` | Atomic config replace with rollback, site-directory alignment/structure |
| `src/modules/adopt/vhost-adopt.sh` | `--adopt` orchestration: argument parsing, preflight (managed/foreign-VHost refusal), placeholder reading, phase dispatch |
| `src/modules/adopt/vhost-adopt-plan.sh` | Adopt planning: type resolution (incl. custom stubs), toggleable-option merge, TLS check, site/target directory and ACME webroot resolution |
| `src/modules/adopt/vhost-adopt-apply.sh` | Adopt apply: candidate rendering, unrepresentable-directive refusal, plan/diff, confirmation, backup, config replacement, directory move, validation, reload, rollback |
| `src/modules/vhost/vhost-regenerate.sh` | `--regenerate`: re-render managed VHosts from stubs, diff first, backup before replacement |
| `src/modules/vhost/vhost-delete.sh` | `--delete`: managed VHosts only, backup first, disable, remove config and site directory |
| `src/templates/*.stub` | User-editable VHost stubs, one per type and protocol block (`.http.stub` + `.https.stub`) |
| `src/templates/locations/*.stub` | `location /` fragments per type + shared HTTPS-redirect fragment |
| `/etc/nginx-vhost-generator/stubs/` (runtime, not in repo) | Operator-defined custom stub types: `<name>.http.stub` + `<name>.https.stub` (required), optional `locations/<name>.stub`; created by the installer, preserved by updates |
| `tests/unit/` | Unit tests (helpers, validation, Certbot, stubs, adopt) |
| `tests/shared/` | Fixtures shared by unit and integration tests (Certbot proxy config, renewal mocks/outputs) |
| `tests/integration/` | Isolated integration tests with mocked `nginx`/`systemctl` (create, TLS, list, adopt, install); shared sandbox setup in `helper.sh` |
| `scripts/guard.py`, `scripts/guard_checks.py`, `guard.json` | Code-structure guard: warn above 250 lines, fail above 400, god-file signals and duplicate blocks |
| `docs/` | `certbot-integration.md`, `tls-activation.md`, `LIVE-TEST.md`, this file |
| `VERSION`, `CHANGELOG.md`, `LICENSE` | Version (`0.4.0-dev` on `main`; bare `0.4.0` only on the tagged release), changelog (Keep a Changelog), MIT license |
| `install.sh`, `update.sh`, `migrate.sh`, `uninstall.sh` | Docker-watchdog-style packaging: canonical install under `/opt/nginx-vhost-generator`, CLI symlink, config in `/etc/nginx-vhost-generator`; `update.sh` keeps user-edited stubs via `.stub-manifest` |

## 4. Architecture and components

### Component map

- **CLI entry (`bin/nginx-vhost-generator`):**
  - Responsibility: Parse arguments, dispatch to module functions, exit codes.
  - Inputs / outputs: CLI arguments; exit 0 on success, 1 on failure, 2 on usage errors.
  - Dependencies: `src/core/bootstrap.sh`.
- **Bootstrap (`src/core/bootstrap.sh`):**
  - Responsibility: Source all core and module files in dependency order; help text; interactive dashboard (create, enable, disable, list, show, request certificate, enable HTTPS, adopt, regenerate, delete, ensure log rotation, check certificate renewal).
  - Dependencies: core modules, then feature modules.
- **Stub engine (`src/core/stubs.sh`, `src/core/stubs-options.sh`, `src/core/stubs-parse.sh`, `src/core/custom-stubs.sh`, `src/core/custom-stubs-validate.sh`, `src/core/custom-stubs-discover.sh`):**
  - Responsibility: Render a stub file by substituting `@@PLACEHOLDER@@` values; fail loudly if any placeholder remains after rendering; resolve stub paths per type; read the `# NVM type:` marker from a generated config. Custom stub types are discovered in the configuration directory (`/etc/nginx-vhost-generator/stubs/`, `NVM_STUBS_DIR`/`NVM_CONFIG_DIR` override), validated at load (name `^[a-z][a-z0-9-]*$`, no builtin collision, no symlinks/traversal, metadata header `# NVM stub/description/extra/based-on`, placeholder allowlist per stub kind) and resolved to their based-on builtin for every generic behaviour; `--list-stubs` reports builtin + custom types and invalid custom stubs with their error.
  - Inputs / outputs: stub file + `NAME=value` pairs; rendered config on stdout.
  - Dependencies: `src/core/helpers.sh` (error output).
- **VHost creation (`src/modules/vhost/vhost-create.sh`):**
  - Responsibility: Validate domain/socket, create `/var/www/<domain_underscored>/` (proxy-only: `logs/` only), render the HTTP stub, write the config atomically (hard link), validate with a temporarily enabled config, roll back on failure.
  - Dependencies: stub engine, helpers, `nginx -t`.
- **TLS activation (`src/modules/vhost/vhost-ssl.sh`):**
  - Responsibility: Render the HTTPS block from the type's HTTPS stub and re-render the HTTP block with the HTTPS-redirect location; atomic replace with backup, `nginx -t`, reload, rollback on failure; per-VHost `flock`.
  - Dependencies: stub engine, helpers, `flock`, `nginx -t`, `systemctl`/`service`.
- **Certbot (`src/modules/certbot/certbot.sh`, `src/modules/certbot/certbot-issue.sh`):**
  - Responsibility: Availability check and optional install; certificate requests via webroot HTTP-01 (document root read from the managed VHost config) or Cloudflare DNS-01 (token from `.env`, parsed as data, never sourced).
  - Dependencies: `certbot` binary, APT (Debian 13), root-owned `0600` credential file.
- **Server options (`src/modules/vhost/vhost-server-options.sh`):**
  - Responsibility: The generic, independently toggleable server-level options shared by `--create`, `--adopt`, `--regenerate`, `--enable-ssl` and the wizard: www mode (`none|alias|to-www|to-apex`), index files, root return code, autoindex, custom `add_header` lines, charset, exact-match file locations, deny-sensitive, deny-hidden and server tokens. Validates values injection-safely, prints the `# NVM ...:` markers for non-default settings, applies the options to a rendered serving block, and renders the 301 redirect block for the non-canonical www/apex name.
  - Dependencies: helpers (validation, error output); state lives in caller variables (dynamic scope).
- **VHost listing (`src/modules/vhost/vhost-list.sh`):**
  - Responsibility: List managed VHosts (domain, type, enabled state, SSL state) from the `# NVM type:` marker and the enable symlink; show one VHost's details (config path, type, document root / upstream / redirect target / PHP-FPM socket, log paths, server options from their markers, certificate state, enabled state). Read-only, no root required.
  - Dependencies: stub engine (type marker), helpers (directive reading).
- **Log rotation (`src/modules/system/logrotate.sh`):**
  - Responsibility: Create and check the managed rule `/etc/logrotate.d/nginx-vhosts` (daily, rotate 14, `missingok`, `notifempty`, `sharedscripts`, `create 0640 <web owner> <web group>`, postrotate `invoke-rc.d nginx rotate`); compression is a persisted global setting (`--logrotate-compress on|off`, default on renders `compress`+`delaycompress`, off renders explicit `nocompress`) stored as data in `<config dir>/logrotate.conf` (0600, never sourced, invalid content fails closed) and respected by ensure/install/update/create; refuse rule files without the managed header; back up changed managed rules; verify the `logrotate` binary exists and warn loudly when it is missing. The binary is a hard requirement: `install.sh`/`update.sh`/`migrate.sh` install it from APT after confirmation or abort before the first write (`src/modules/system/dependencies.sh`) — the CLI itself never installs packages.
  - Dependencies: helpers.
- **VHost backups (`src/modules/system/backup.sh`):**
  - Responsibility: Create per-VHost backup directories under `$BACKUP_ROOT/<domain>-<timestamp>/` (default `/var/backups/nginx-vhost-generator`, mode `0700`); copy the config (`cp -p`) and archive the site directory as a verified `site.tar.gz` (mode `0600`; symlinked site directories are refused). Backups are never deleted by the tool.
  - Dependencies: helpers, `tar`.
- **VHost adoption (`src/modules/adopt/vhost-adopt*.sh`, `vhost-regenerate.sh`, `vhost-delete.sh`):**
  - Responsibility: inspection (`vhost-inspect-detect.sh`, `vhost-inspect-placeholders.sh`, `vhost-inspect-compare.sh`) detects the type, reads placeholders from the existing config with Certbot comments stripped, normalizes Certbot markers and detects directives the stubs cannot represent; rendering/replacement (`vhost-adopt-render.sh`) renders the full config from the stubs, validates with `nginx -t`, replaces atomically with rollback and aligns the site directory; `--adopt` (`vhost-adopt.sh`) shows the plan and diff and replaces only after confirmation; `--regenerate` re-renders managed VHosts from the stubs (diff first, no-op when unchanged); `--delete` removes managed VHosts only, with backup first.
  - Dependencies: stub engine, backup module, helpers, `nginx -t`, `systemctl`/`service`.

## 5. Data flow

### Create a VHost (`--create DOMAIN TYPE [EXTRA] [--no-access-log|--access-log] [--forwarded-for append|overwrite] [--local-path /path ...] [--www-mode none|alias|to-www|to-apex] [--index 'a b'] [--root-return CODE|--no-root-return] [--autoindex|--no-autoindex] [--header 'Name: value' ...|--no-headers] [--charset NAME] [--exact-location '/path mime/type' ...|--no-exact-locations] [--deny-sensitive|--no-deny-sensitive] [--deny-hidden|--no-deny-hidden] [--server-tokens|--no-server-tokens]`)

1. Resolve the type (builtin, or custom stub validated at load; the
   based-on builtin decides layout/options, `extra` decides the
   positional argument) and validate domain and the type-specific
   argument: PHP-FPM socket path (PHP/Laravel), upstream `host:port`
   (proxy/node, required), redirect target URL (redirect, required).
2. Resolve the HTTP stub and the type's `location /` fragment.
3. Render the fragment, then the HTTP stub, with placeholders
   (`@@DOMAIN@@`, `@@WEB_ROOT@@`, `@@ACCESS_LOG@@`, `@@ERROR_LOG@@`,
   `@@ACME_WEBROOT@@`, `@@PHP_FPM_SOCKET@@`, `@@UPSTREAM@@`,
   `@@REDIRECT_TARGET@@`, `@@MAIN_LOCATION@@`); fail if any placeholder remains.
4. Create `/var/www/<domain_underscored>/` (dots become underscores):
   `htmldocs/`, `logs/`, `files/` for static/PHP/Laravel (Laravel:
   document root is `htmldocs/public`); proxy/node/redirect VHosts have
   `logs/` only. Empty `access.log`/`error.log` (`0640`), `files/`
   (`0750`), ownership `www-data:www-data`.
5. Write the config atomically to `/etc/nginx/sites-available/<domain>.conf`
   (hard link from a temp file), prefixed with the `# NVM type: <type>` marker.
6. Temporarily enable it, run `nginx -t`, remove the symlink again. Any
   failure removes the config and the directories (rollback). The VHost is
   created disabled.
7. Ensure the logrotate rule (best effort): the rule file is written or
   checked, and a missing `logrotate` binary only warns — creation never
   fails because rotation is not (yet) configured.

Server-level options (`src/modules/vhost/vhost-server-options.sh`, same
toggleable/marker-persisted contract as the other options; the wizard
prompts for them and every field has a `--create` one-liner form):
`--www-mode none|alias|to-www|to-apex` (default `none`; `alias` adds
`www.<domain>` to `server_name`, `to-www`/`to-apex` make one name
canonical and add a separate 301 redirect block for the other name,
preserving `$request_uri`); `--index 'a b'` replaces (or inserts) the
`index` directive with space-separated file names; `--root-return
CODE` (100–599) replaces the `try_files` main location with
`location / { return CODE; }`, `--no-root-return` clears it;
`--autoindex`/`--no-autoindex` (default off); repeatable `--header
'Name: value'` renders `add_header Name "value" always;` per flag
(quotes, backslashes, braces and `$` variables are refused so
rendering stays injection-safe; semicolons are allowed for a CSP),
`--no-headers` clears the list; `--charset NAME` renders
`charset NAME;` (`--charset off` renders none and records the
choice); repeatable `--exact-location '/path mime/type'` renders
`location = /path { default_type mime/type; try_files $uri =404; }`,
`--no-exact-locations` clears the list; `--deny-sensitive`/
`--no-deny-sensitive` denies `.env|.ini|.log|.sql|.sqlite|.sqlite3|
.bak|.conf|.dist` requests (default off); `--deny-hidden`/
`--no-deny-hidden` denies hidden files except `/.well-known/` — the
static/php/laravel stubs deny them by default, so `--no-deny-hidden`
removes the stub block (recorded as `# NVM deny-hidden: off`), while
for proxy/node/redirect `--deny-hidden` adds the block;
`--server-tokens`/`--no-server-tokens` (default on; off renders
`server_tokens off;`). Each non-default setting is persisted in its
own marker (`# NVM www-mode:`, `# NVM index:`, `# NVM root-return:`,
`# NVM autoindex: on`, `# NVM header:` per header, `# NVM charset:`,
`# NVM exact-location:` per location, `# NVM deny-sensitive: on`,
`# NVM deny-hidden:`, `# NVM server-tokens: off`) and preserved by
`--regenerate` and `--enable-ssl`; `--show` lists them.

### List VHosts (`--list`)

1. Read `*.conf` in `sites-available` (alphabetical, glob order).
2. A config counts as managed when it is a regular file carrying the
   `# NVM type:` marker; the type comes from the marker.
3. Enabled state comes from the enable symlink pointing at the config;
   SSL state comes from the `BEGIN NVM MANAGED TLS` marker.
4. Configs without the marker are counted and noted, not listed as rows.
   An empty inventory prints `No managed VHosts found.`

### Show a VHost (`--show DOMAIN`)

1. Validate the domain; the config must be a regular file with the
   `# NVM type:` marker (unmanaged configs are refused with a clear error).
2. Read the type from the marker and the document root, log paths and
   type-specific value (upstream / redirect target / PHP-FPM socket) from
   the config directives. For redirect VHosts the HTTPS-redirect line is
   skipped so the real target is reported. The server options (www
   mode, index, root return, autoindex, charset, custom headers, exact
   locations, deny-sensitive, deny-hidden, server tokens) are read
   from their `# NVM ...:` markers, falling back to the rendered
   directives / stub defaults (deny-hidden on for static/php/laravel).
3. SSL state comes from the TLS marker; when present, the certificate and
   key paths are read from the config and each file is reported as
   present or missing. Nothing is changed.

### Ensure log rotation (`--ensure-logrotate [--logrotate-compress on|off]`)

1. Require root. With `--logrotate-compress`, persist the setting
   atomically in `<config dir>/logrotate.conf` first. Write or check
   the managed rule
   `/etc/logrotate.d/nginx-vhosts` (see `src/modules/system/logrotate.sh`).
2. A rule file without the managed header is refused unchanged; a
   changed managed rule is backed up (`<file>.bak-<timestamp>`) before
   replacement; an up-to-date rule is a no-op.
3. Verify the `logrotate` binary exists. When it is missing, the rule
   file is still written (it becomes effective once logrotate is
   installed), but the command warns loudly and exits non-zero: silently
   pretending rotation works would be worse.

### Enable HTTPS (`--enable-ssl DOMAIN`)

1. Require root, a valid domain, an enabled VHost, existing Certbot files
   (`/etc/letsencrypt/live/<domain>/fullchain.pem` + `privkey.pem`), no
   existing TLS marker (`BEGIN NVM MANAGED TLS`), and no `managed by
   Certbot` markers in the config (Certbot-managed configs are refused
   unchanged).
2. Read the VHost type from the `# NVM type:` marker and the document root,
   log paths and PHP-FPM socket from the existing config (the config is the
   source of values; it is never edited with regular expressions).
3. Acquire the per-VHost `flock`, back up the config.
4. Render the HTTP block from the type's HTTP stub with the HTTPS-redirect
   location fragment, and the HTTPS block from the type's HTTPS stub.
5. Assemble (HTTP block, `# BEGIN/END NVM MANAGED HTTPS SERVER` markers,
   HTTPS block), preserve mode/ownership, replace atomically.
6. Run `nginx -t`, then reload. On failure restore the backup and reload
   the restored config.

### Request a certificate (`--request-certificate DOMAIN METHOD EMAIL [--wildcard]`)

1. Validate domain, email, method (`http`/`cloudflare`), wildcard rules.
2. HTTP-01: the webroot is `CERTBOT_WEBROOT` when set, otherwise the
   shared webroot (`DEFAULT_CERTBOT_WEBROOT`, `/var/www/letsencrypt/`
   on node1); the VHost must exist and be enabled; Certbot
   runs with the webroot authenticator, always as `certonly` (see §9).
3. Cloudflare DNS-01: install the `python3-certbot-dns-cloudflare` APT
   package if needed, load the token from the root-owned `0600` `.env`
   file, write a `0600` credentials file, run Certbot non-interactively.

### Adopt a VHost (`--adopt DOMAIN [TYPE [EXTRA]] [--force] [--yes] [--layout subdomain|domain] [--no-access-log|--access-log] [--forwarded-for append|overwrite] [--local-path /path ...] [--no-local-paths] [--www-mode none|alias|to-www|to-apex] [--index 'a b'] [--root-return CODE|--no-root-return] [--autoindex|--no-autoindex] [--header 'Name: value' ...|--no-headers] [--charset NAME] [--exact-location '/path mime/type' ...|--no-exact-locations] [--deny-sensitive|--no-deny-sensitive] [--deny-hidden|--no-deny-hidden] [--server-tokens|--no-server-tokens]`)

1. Require root and a valid domain; the config must be a regular file
   and must not already carry the `# NVM type:` marker (already-managed
   configs are refused).
2. Detect the type from the config (`proxy_pass` → proxy; `fastcgi_pass
   unix:` → PHP or Laravel by the document root suffix; a non-HTTPS
   `return 301` → redirect; otherwise static). An explicit TYPE
   argument overrides the detection (extra: upstream for proxy/node,
   socket for PHP/Laravel, target URL for redirect). `node` is never
   detected — pass it explicitly.
3. Read the placeholders from the existing config with all comments
   stripped, so trailing `# managed by Certbot` markers never leak into
   extracted values (document root, log paths, upstream, redirect target,
   certificate paths, PHP-FPM socket, TLS state, ACME webroot).
4. Render the full config from the stubs exactly as `--create` +
   `--enable-ssl` would produce it (HTTP block, optional HTTPS block
   between `BEGIN/END NVM MANAGED HTTPS SERVER` markers).
5. Normalize the existing config for comparison: drop the whole Certbot
   `if ($host...) {...}` redirect block, strip comments, collapse
   whitespace, drop empty lines and plain `listen 443 ssl;` lines (known
   safe http2 upgrades); rewrite old paths to new ones in the comparison
   copy. Directives that remain in the old config but not in the
   re-rendered one are unrepresentable: adopt refuses and lists them
   unless `--force` is given (then they are dropped with a warning).
6. Show the plan (type, TLS state, enabled state, site-directory
   move/create, log-path changes) and the full `diff -u` between the
   current and the re-rendered config.
7. Back up the config and the site directory, then replace the config
   only after explicit confirmation (`yes` on stdin; `--yes` skips it).
8. Validate with `nginx -t` (temporarily enabled when the VHost is
   disabled), move or create the site directory, reload when enabled.
   On failure the config is restored and the directory moved back.

Multi-VHost protection: a config file that also contains VHosts for
other `server_name` entries (beyond the domain and its `www` alias) is
refused, naming the foreign hosts. `--force` never bypasses this —
split the file into one config per VHost first, then adopt each.

Adopt detects the server options from the existing config (markers
first, otherwise the directives themselves: both `server_name` entries
plus a www/apex 301 block decide the www mode, `index`, a
`location / { return CODE; }`, `autoindex on;`, `add_header` lines,
`charset`, exact-match locations carrying `default_type`, the
sensitive/hidden deny blocks, `server_tokens off;`) and keeps them,
recording each in its marker. The same flags on `--adopt` override
the detected values; the clearing forms (`--www-mode none`,
`--no-root-return`, `--no-autoindex`, `--no-headers`,
`--charset off`, `--no-exact-locations`, `--no-deny-sensitive`,
`--no-deny-hidden`, `--server-tokens`) turn a detected option back
off, and explicit `--header`/`--exact-location` flags replace the
detected lists. Intended option changes are normalization in the
unrepresentable-directive comparison, not lost directives.

Site-directory alignment preserves ownership: adopt never runs a
recursive `chown -R` over existing site content (recursively
resetting ownership/permissions of a moved live app, e.g. a Laravel
`storage/` tree, caused HTTP 500 after a nested move); only the log
directory and log files the tool creates get the web owner. After
moving a Laravel app, the known generated files in
`bootstrap/cache` (`config.php`, `routes-v7.php`, `routes.php`,
`events.php`, `services.php`, `packages.php`) are cleared — cached
config/routes/views can embed absolute paths of the old location and
cause HTTP 500, and they are rebuilt on the next request. Only those
files, and only inside a real Laravel tree (`artisan` +
`bootstrap/cache`, neither a symlink), are removed.

Toggleable sensitive-upstream options (each independent):
`--no-access-log` renders `access_log off;` instead of the site log
(toggle back `--access-log`); `--forwarded-for overwrite`
(proxy/node only, default `append`) sets `X-Forwarded-For` to
`$remote_addr` instead of `$proxy_add_x_forwarded_for`, so a
client-supplied chain cannot spoof an upstream that trusts the
first entry. Each non-default setting is persisted in its own
marker (`# NVM access-log: off`, `# NVM forwarded-for: overwrite`)
and preserved by `--regenerate` and `--enable-ssl`. `--adopt`
detects an existing `access_log off;` / X-Forwarded-For overwrite
and keeps it; the same flags on `--adopt` set or toggle back each
option explicitly (intended changes are normalization in the
unrepresentable-directive comparison, not lost directives). The
wizard asks for both separately; every field has a `--create`
one-liner equivalent.

Local-only paths (`--local-path /path`, proxy/node only, repeatable):
each renders `location = /path { allow 127.0.0.1; allow ::1;
deny all; proxy_pass http://<upstream>; }` after the main location,
so e.g. a health endpoint stays loopback-only while the rest of the
VHost is public. Only absolute exact paths are accepted (no query,
wildcards, regex, variables, dot segments; `/` itself is refused).
Each path is persisted in its own `# NVM local-path:` marker and
preserved by `--regenerate` and `--enable-ssl`. `--adopt` detects
existing exact-match loopback-only locations and keeps them;
explicit `--local-path` flags replace the detected list and
`--no-local-paths` clears it (intended changes are normalization in
the comparison, extra directives inside such a block are still
reported as unrepresentable). The wizard asks optionally
(space-separated); `--show` lists the paths.

Further toggleable options (same marker/preserve/detect/wizard/
one-liner contract, shared parser `vhost_parse_common_option`,
shared renderer `vhost_apply_proxy_options`): `--allow
'METHOD =/exact'` / `--allow 'METHOD /prefix/'` (proxy/node,
repeatable; main `location /` returns 404, each allowed route is a
location with `limit_except METHOD { deny all; }` proxying with the
full proxy settings; `--no-allow` clears on adopt);
`--no-intercept-errors` (`proxy_intercept_errors off;`);
`--max-body-size SIZE` (validated `0` or `512k`/`10m`/`1g`);
`--proxy-timeout SECONDS` (1–86400, read/send/connect);
`--no-websockets` marker-persisted (`# NVM websockets: off`, adopt
detects a missing Upgrade header); `--no-error-log`
(`error_log off;`, all types). Proxy/node stubs set
`X-Forwarded-Host $host` so the upstream never sees a
client-supplied forwarded host.

Explicit layout (`--layout subdomain|domain` on `--create`/`--adopt`, asked in the wizard): `domain` (default) is the own site directory, so a subdomain can be laid out like its own domain; `subdomain` nests under the parent derived by stripping the first label. There is no separate parent option; existing `# NVM parent:` markers are preserved as recorded. Nested subdomain layout:
a subdomain lives under the parent site directory but outside its
`htmldocs`, at `<webroot>/<parent_underscored>/subdomains/<label>/`
with its own `files/`, `htmldocs/` and `logs/`. The config records a
`# NVM parent:` marker; regenerate and enable-SSL preserve it. Adopt
moves an existing app directory (with `public/` root) as a whole to
the nested `htmldocs/`, preserving the app layout.

### Regenerate a VHost (`--regenerate [DOMAIN|--all] [--yes]`)

1. Require root; the VHost must be managed (marker present).
2. Re-render from the stubs and diff against the current config. When
   nothing changed, report "already up to date" — no backup, no prompt.
3. Otherwise show the diff, back up, ask for confirmation (`--yes`
   skips it), replace atomically, validate with `nginx -t`, reload when
   enabled. `--all` iterates over every managed VHost, confirming each
   changed one unless `--yes` is given.

### Delete a VHost (`--delete DOMAIN [--yes]`)

1. Require root; the VHost must be managed (marker present).
2. Print a plan (config path, site directory, enabled state) and back
   up the config and the site directory.
3. Disable the VHost (remove the enable symlink), then remove the config
   and the site directory after explicit confirmation. The site directory
   must be under the web root and not a symlink; on `nginx -t`/reload
   failure the config and the directory are restored from the backup.
   The site directory is derived from the domain (and `# NVM parent:`
   marker), never trusted from the config's `root`: only a root matching
   this VHost's own standard layout (`<site>`, `<site>/htmldocs` or
   `<site>/htmldocs/public`) allows removing the directory. A foreign or
   non-standard root means config-only removal, so a tampered or stale
   config can never delete another site. Nested deletes remove only the
   exact `subdomains/<label>` directory, never the parent or siblings.

### Install / update / migrate / uninstall

1. `install.sh`: refuse when the ownership marker `.nvm-install`
   exists (points at `update.sh`); resolve the source (latest stable
   release by default, pinned release, explicit dev branch, or local
   checkout without a selection), copy the tree to
   `/opt/nginx-vhost-generator`, create the CLI symlinks, create the
   configuration tree including `stubs/` + `stubs/locations/` for
   custom stub types, create `.env` from the template
   when missing, enforce the hard requirements (nginx, logrotate), ask about the
   optional certbot dependency, then ensure
   the logrotate rule, then verify with `--version` + `--list`.
2. `update.sh`: refuse without the marker; resolve and verify the
   selected source first (Stable downloads/verifies even for a no-op);
   compare versions (semver); no-op exit 0 when equal; downgrade guard unless
   `--allow-downgrade`; back up the previous installation to
   `$INSTALL_DIR/backup/<timestamp>/`; replace the tree, preserving
   `.env`; custom stubs in `/etc/nginx-vhost-generator/stubs/` are
   never touched (only the directory is ensured); a builtin stub whose installed checksum differs from the old
   `.stub-manifest` entry is user-edited: it is kept and the new
   version is installed as `<name>.stub.new` with a warning; regenerate
   the manifest; enforce the hard requirements (nginx, logrotate), ask about
   optional certbot, then ensure the logrotate rule;
   verify with `nginx -t` + `--list` and roll back from the backup
   tarball on failure.
3. `migrate.sh`: copy a clone checkout into the canonical layout
   (local-only, marker `source=migrate`/`channel=local`, stub manifest, symlinks, config dir;
   an existing `.env` is left untouched). VHosts and certificates are
   never touched — `--adopt` later, one at a time.
4. `uninstall.sh`: remove the install directory and the symlinks
   (`--purge` also removes `/etc/nginx-vhost-generator`). VHost
   configs, site directories, certificates and the logrotate rule are
   never removed.

## 6. Interfaces and integrations

| Interface / integration | Purpose | Authentication / security notes |
|---|---|---|
| CLI (`bin/nginx-vhost-generator`) | All operations | Root required for system changes; exit codes 0/1/2 |
| Nginx (`nginx -t`, `systemctl reload nginx`) | Validate and reload configuration | Mocked in integration tests |
| Certbot | Certificate issuance only (`certonly`) | Never edits Nginx configuration (`--nginx` forbidden, guarded by test); token never logged, never a CLI argument, never sourced as shell code |
| Filesystem `/etc/nginx/sites-available|enabled` | Generated configs, enable symlinks | Configs are regular files (`0644`); symlinks are verified before removal |
| Filesystem `/var/www/<domain_underscored>/` | Per-VHost `htmldocs/`, `logs/`, `files/` (proxy-only: `logs/` only) | `files/` is never referenced by any generated config |
| `/etc/logrotate.d/nginx-vhosts` | Managed logrotate rule for `<web root>/*/logs/*.log` (daily, rotate 14, `create 0640 <web owner> <web group>`, postrotate `invoke-rc.d nginx rotate`) | Managed header marks ownership; foreign files are refused unchanged; missing `logrotate` binary is warned about loudly |
| `/etc/nginx-vhost-generator/.env` | Cloudflare API token | Root-owned, mode `0600`; parsed as data |
| `/etc/letsencrypt/live/<domain>/` | Certbot certificate files | Read-only use; the manager never deletes certificates |
| `/var/backups/nginx-vhost-generator/<domain>-<timestamp>/` | Per-VHost backups (config copy + `site.tar.gz`) | Created by `--adopt`/`--regenerate`/`--delete`; mode `0700`/`0600`; never deleted by the tool |
| `/opt/nginx-vhost-generator/backup/<timestamp>/` | Previous installation backup (`install.tar.gz` + VERSION/marker/`.env` copies) | Created by `update.sh`; never deleted by the tool |
| `/opt/nginx-vhost-generator/.nvm-install` | Ownership marker (`nginx-vhost-generator:system:v1`) | Mode `0600`; guards reinstall (`install.sh`) and validates the target (`update.sh`/`uninstall.sh`) |
| `/opt/nginx-vhost-generator/.stub-manifest` | SHA-256 checksums of installed stubs | Written by `install.sh`/`update.sh`/`migrate.sh`; used to keep user-edited stubs on update |
| Stubs `src/templates/*.stub` | User-editable VHost templates | Only placeholders are replaced; `$` variables pass through byte-identical |
| Custom stubs `/etc/nginx-vhost-generator/stubs/` | Operator-defined VHost types (metadata header, based-on builtin) | Configuration tree, not program tree: updates never overwrite them; validated at load (name, collision, symlink, placeholder allowlist); content is data, never executed |

## 7. Data model and persistence

- **Database / storage:** None. State lives in the filesystem.
- **Important entities:**
  - Generated VHost config: `/etc/nginx/sites-available/<domain>.conf`
    (first line `# NVM type: <type>`, then the rendered HTTP block; after
    `--enable-ssl` also the HTTPS block between `BEGIN/END NVM MANAGED
    HTTPS SERVER` markers). Non-default option settings are persisted
    in `# NVM ...:` marker comments (parent, access/error log,
    forwarded-for, local paths, allow rules, intercept errors, body
    size, proxy timeout, websockets, and the server options www-mode,
    index, root-return, autoindex, header, charset, exact-location,
    deny-sensitive, deny-hidden, server-tokens), so `--regenerate`
    and `--enable-ssl` re-render byte-identically and `--show` can
    report them without guessing from directives.
  - Enable state: symlink `/etc/nginx/sites-enabled/<domain>.conf`.
  - Per-VHost directories: `/var/www/<domain_underscored>/htmldocs/`
    (Laravel: `htmldocs/public`),
    `/var/www/<domain_underscored>/logs/access.log|error.log`,
    `/var/www/<domain_underscored>/files/` (private, never exposed).
    Proxy/node/redirect VHosts have `logs/` only.
  - Certificates: `/etc/letsencrypt/live/<domain>/` (owned by Certbot).
  - Cloudflare credentials: `/etc/nginx-vhost-generator/.env` (token) and
    the generated `/etc/nginx-vhost-generator/cloudflare.ini` (`0600`).
  - Logrotate rule: `/etc/logrotate.d/nginx-vhosts` (managed header,
    `<web root>/*/logs/*.log`, daily, rotate 14, `create 0640 www-data
    adm`, postrotate `invoke-rc.d nginx rotate`); backups of replaced
    rules as `<file>.bak-<timestamp>`.
  - VHost backups: `/var/backups/nginx-vhost-generator/<domain>-<timestamp>/`
    (`<domain>.conf` + `site.tar.gz`); install backups:
    `/opt/nginx-vhost-generator/backup/<timestamp>/` (`install.tar.gz` +
    `VERSION`, `.nvm-install`, `.env` copies). Neither is ever deleted
    by the tool.
- **Migrations / schema management:** `migrate.sh` moves a clone
  checkout into the canonical layout (`/opt/nginx-vhost-generator`,
  marker `source=migrate`, stub manifest, symlinks, config dir) without
  touching VHosts; `--adopt` takes over existing VHosts one at a time.
- **Backup and retention considerations:** `--adopt`/`--regenerate`/
  `--delete` back up the config and the site directory before changing
  anything; `--enable-ssl` keeps a temp backup of the config until the
  reload succeeds; `--create` rolls back completely on failure;
  `update.sh` backs up the previous installation before replacing it.
  Backups are never deleted by the tool.

## 8. Configuration and environment

| Variable / setting | Required? | Purpose | Example / default |
|---|---|---|---|
| `WEB_ROOT_BASE` | No | Base directory for VHost directories | `/var/www` |
| `NGINX_SITES_AVAILABLE` | No | Generated configs | `/etc/nginx/sites-available` |
| `NGINX_SITES_ENABLED` | No | Enable symlinks | `/etc/nginx/sites-enabled` |
| `WEB_OWNER` / `WEB_GROUP` | No | Ownership of VHost directories | `www-data` / `www-data` |
| `PHP_FPM_SOCKET` | No | Default PHP-FPM socket for PHP/Laravel | `/run/php/php8.4-fpm.sock` |
| `CERTBOT_WEBROOT` | No | HTTP-01 webroot override (wins over the shared default) | shared `/var/www/letsencrypt/` |
| `CERTBOT_LIVE_DIR` | No | Certbot live directory | `/etc/letsencrypt/live` |
| `LOGROTATE_CONFIG` | No | Managed logrotate rule file | `/etc/logrotate.d/nginx-vhosts` |
| `NVM_LOGROTATE_SETTINGS` | No | Persisted logrotate settings file override | `$NVM_CONFIG_DIR/logrotate.conf` |
| `CERTBOT_CONFIG_DIR` | No | Manager config directory | `/etc/nginx-vhost-generator` |
| `NVM_CONFIG_DIR` | No | Configuration tree (custom stubs under `stubs/`) | `/etc/nginx-vhost-generator` |
| `NVM_STUBS_DIR` | No | Custom stub types directory override | `$NVM_CONFIG_DIR/stubs` |
| `CERTBOT_ENV_FILE` | No | Cloudflare token file | `<config dir>/.env` |
| `CERTBOT_CREDENTIALS_FILE` | No | Generated Cloudflare credentials | `<config dir>/cloudflare.ini` |
| `CERTBOT_OS_RELEASE_FILE` | No | OS detection for Certbot install | `/etc/os-release` |
| `CLOUDFLARE_API_TOKEN` (in `.env`) | Yes, for DNS-01 | Cloudflare token, `Zone:DNS:Edit` scope | — (never commit, never log) |

## 9. Security model

- Root is required for every system-changing operation (`require_root`).
- Domain names are validated (labels, length, no `..`, no shell
  metacharacters); the PHP-FPM socket must be an absolute path with safe
  characters only.
- Proxy upstreams must be `host:port` (port 1-65535); redirect targets
  must be http(s) URLs without whitespace, `;`, `$` or braces.
- Server-option values are validated before rendering: www mode is an
  allowlist, index entries are plain file names, the root return code
  is a three-digit HTTP status, a custom header is `Name: value`
  without quotes, backslashes, braces or `$` variables, the charset
  is a plain name (or `off`), and an exact location is an absolute
  exact path plus a `mime/type` — no value can break out of its
  rendered directive.
- Certbot only fetches certificates (`certonly`); it never edits Nginx
  configuration. `certbot --nginx` is forbidden (runtime guard plus
  `tests/unit/test_certbot_rule.sh`); `--enable-ssl` refuses configs
  containing `managed by Certbot` markers. `--adopt` is the only path
  that normalizes Certbot-edited configs, with backup + diff +
  confirmation.
- `--adopt` never silently drops directives: directives the stubs cannot
  represent are refused by default (listed in the output); `--force`
  drops them with a warning. Site directories must pass a safety check
  (never `/`, `/var`, `/var/www`, `/etc`, `/usr`, `/srv`, `/home`,
  `/root`, `/tmp`, `/var/log`, `/var/lib` or the web root itself);
  symlinked site directories are refused for backup and delete.
- `--delete` only removes managed VHosts (marker required) and only
  after confirmation and a backup; it never deletes unrelated data.
- The `.env` file is parsed as data, never sourced as shell code; only
  `CLOUDFLARE_API_TOKEN` is recognised; the file must be root-owned with
  mode `0600`.
- No overwrite of existing site directories or configurations; config
  creation is atomic via hard link; symlink targets are verified before
  removal; config files must be regular files, never symlinks.
- Nginx configuration is tested (`nginx -t`) before every reload; failed
  changes are rolled back to the exact previous file.
- A per-VHost `flock` prevents concurrent modifications of one VHost.
- Generated configs never reference the private `files/` directory.
- Secrets are never logged, never passed as command-line arguments to
  Certbot, and never committed (`.gitignore` covers `.env`).
- The stub engine only substitutes placeholders; it never executes stub
  content. `$` variables in stubs pass through byte-identical.
- Custom stubs are operator data in the configuration tree, validated
  before any write: name allowlist (`^[a-z][a-z0-9-]*$`, no builtin
  collision, no traversal), regular files only (symlinked stub files,
  locations directory or stubs directory are refused), metadata header
  with `extra` matching `based-on`, and a placeholder allowlist per
  stub kind (internal option placeholders are not available; SSL
  placeholders only in the HTTPS stub, `@@MAIN_LOCATION@@` never in a
  location fragment). Invalid custom stubs are reported by
  `--list-stubs` (non-zero exit) and refused by create/adopt/wizard;
  a managed VHost whose stub was removed fails regenerate/enable-SSL
  with the stub error, while show/delete still work from the config.

## 10. Development workflow

- **Install dependencies:** none beyond Bash, Nginx and Certbot on Debian 13.
- **Run locally:**
  ```bash
  sudo bash bin/nginx-vhost-generator --help
  sudo bash bin/nginx-vhost-generator --create example.com static
  ```
- **Run tests:**
  ```bash
  bash tests/unit/test_helpers.sh
  bash tests/unit/test_vhost_validation.sh
  bash tests/unit/test_certbot.sh
  bash tests/unit/test_certbot_issue.sh
  bash tests/unit/test_certbot_rule.sh
  bash tests/unit/test_certbot_renewal.sh
  bash tests/unit/test_dependencies.sh
  bash tests/unit/test_stubs.sh
  bash tests/unit/test_vhost_list.sh
  bash tests/unit/test_vhost_adopt.sh
bash tests/unit/test_release_channel.sh
  bash tests/unit/test_release_build.sh
  sudo bash tests/integration/test_vhost_create.sh
  sudo bash tests/integration/test_vhost_ssl.sh
  sudo bash tests/integration/test_vhost_list.sh
  sudo bash tests/integration/test_vhost_adopt.sh
  sudo bash tests/integration/test_custom_stubs.sh
  sudo bash tests/integration/test_certbot_renewal.sh
  sudo bash tests/integration/test_install.sh
  sudo bash tests/integration/test_release_install.sh
  python3 scripts/guard.py .
  ```
  Integration tests run against a temp directory with mocked `nginx` and
  `systemctl`; they need root because `vhost_create` requires it.
- **Lint / static analysis:**
  ```bash
  bash -n bin/nginx-vhost-generator bootstrap/*.sh src/core/*.sh src/modules/*/*.sh tests/unit/*.sh tests/integration/*.sh tests/shared/*.sh install.sh update.sh migrate.sh uninstall.sh
  shellcheck --severity=warning bin/nginx-vhost-generator bootstrap/*.sh src/core/*.sh src/modules/*/*.sh tests/unit/*.sh tests/integration/*.sh tests/shared/*.sh install.sh update.sh migrate.sh uninstall.sh
  ```
- **Comment policy:** `docs/` is authoritative. File headers stay at
  most 5 lines (purpose, key invariant, docs reference); inline
  comments explain why (security invariant, non-obvious ordering,
  workaround), never what the code does. No dates, versions or audit
  IDs in code; history lives in section 13 and `CHANGELOG.md`. The
  guard warns on header blocks above 10 lines
  (`header_warn_lines` in `guard.json`).
- **Build:** none (plain Bash, no build step).
- **Database setup / migrations:** none.

## 11. Deployment and operations

- **Deployment method:** `install.sh`/`update.sh` default to the
  latest stable GitHub Release (SHA256-verified, fail-closed), with
  `--version` pinning and explicit `--channel dev`; a local clone
  without a selection installs/updates locally. Canonical install
  under `/opt/nginx-vhost-generator`, CLI symlink
  `/usr/local/bin/nginx-vhost-generator`, config in
  `/etc/nginx-vhost-generator`; silent reinstall is refused and
  missing dependencies are installed from APT only after confirmation.
- **Runtime services:** none (the tool is a CLI, no daemon, no scheduler).
- **Required ports / network access:** TCP 80 for HTTP-01; no open port
  needed for DNS-01.
- **Health checks:** `nginx -t` before every reload; `--enable-ssl`
  validates the generated config before replacing the live file.
- **Logs and locations:** per-VHost `access.log`/`error.log` under
  `/var/www/<domain_underscored>/logs/` (see `docs/tls-activation.md`); the tool
  itself writes only to stdout/stderr. The logs are rotated by the managed
  rule `/etc/logrotate.d/nginx-vhosts` (`--ensure-logrotate`); the
  installer, updater and migrator treat the `logrotate` binary as a
  hard requirement like nginx: install from APT after confirmation
  (or `NVM_AUTO_INSTALL_DEPS=true`), otherwise abort before writing.
- **Monitoring / alerting:** none.
- **Backup / restore:** per-VHost backups under
  `/var/backups/nginx-vhost-generator/<domain>-<timestamp>/` (config +
  site archive) created by `--adopt`/`--regenerate`/`--delete`; install
  backups under `/opt/nginx-vhost-generator/backup/<timestamp>/`
  created by `update.sh`. Restore: copy the config back from the backup
  directory and re-extract the site archive (see `docs/LIVE-TEST.md`).
- **Upgrade / rollback procedure:** `update.sh` shows old → new, backs
  up the previous installation, verifies with `nginx -t` + `--list`,
  and rolls back from the backup tarball on failure; pinning an older
  stable release with `--version` is the rollback path and also needs
  `--allow-downgrade`.

## 12. Testing strategy

- **Unit tests** (`tests/unit/`): helper functions, domain validation,
  Certbot availability/OS detection/installation (mocked `apt-get`),
  credential-file parsing (mocked `stat`), stub rendering (all six types,
  placeholder leftover check, `$` passthrough, document-root and
  type-marker helpers).
- **Integration tests** (`tests/integration/`): full create/enable/disable
  flow and TLS activation + rollback against a temp directory with mocked
  `nginx` (`-t` only) and `systemctl`; no network, no real Nginx.
  `tests/integration/test_vhost_list.sh` covers `--list`/`--show`/
  `--ensure-logrotate` end-to-end (including the create-time logrotate
  hook and the missing-`logrotate`-binary path) plus a CLI smoke test
  through the real entry point.
- **Adopt/regenerate/delete integration tests**
  (`tests/integration/test_vhost_adopt.sh`): adopt of a hand-written
  static config (directory move with content preserved, backup with
  config + site archive) and of a Certbot-touched proxy config
  (markers normalized), unrepresentable-directive refusal and `--force`,
  already-managed refusal, regenerate no-op and re-render,
  regenerate `--all`, delete with backup and refusal paths, CLI smoke
  test including the symlink invocation.
- **Installer integration tests** (`tests/integration/test_install.sh`):
  install from the checkout with mocked `apt-get`/`nginx` (logrotate
  installed via APT, rule ensured, marker + stub manifest + symlinks),
  reinstall refusal, update no-op, upgrade to the next minor fixture with backup
  and stub preservation (`.stub.new`), downgrade guard, migrate
  (existing `.env` untouched), uninstall and `--purge` (VHosts untouched).
- **Adopt unit tests** (`tests/unit/test_vhost_adopt.sh`): type
  detection, placeholder reading with Certbot comments stripped,
  normalization and unrepresentable-directive detection, full-config
  rendering (marker, no leftover placeholders), site-directory
  derivation and safety, `ui_confirm` (only exact `yes`).
- **List/show/logrotate unit tests** (`tests/unit/test_vhost_list.sh`):
  `--list` rows and ordering, unmanaged handling, `--show` fields for
  every type (including the redirect target behind the HTTPS redirect),
  certificate presence/missing reporting, logrotate rule content and
  write logic (create, no-op, backup on change, refuse foreign files
  and symlinks), `logrotate` binary detection via `PATH`.
- **Golden test:** after `--enable-ssl`, the generated config is compared
  byte-for-byte with the expected configuration rendered from the stubs.
- **Certbot rule test:** `tests/unit/test_certbot_rule.sh` scans the
  shipped code for config-editing Certbot invocations and asserts the
  issued command starts with `certonly` (mocked Certbot, DNS-01 and
  HTTP-01 including the `CERTBOT_WEBROOT` override and the shared
  default); it also asserts the guard allows exactly
  `renew --dry-run --no-random-sleep-on-renew` and refuses `renew`,
  the same without the no-random-sleep flag, extra arguments and any `--nginx`/`--apache`
  installer mode.
- **Reference check:** a proxy VHost for `portainer.maralexno.de`
  (upstream `127.0.0.1:9000`) rendered through the real CLI must contain
  every element of the live node1 portainer standard (80 block with 301,
  443 block with http2, logs under `/var/www/portainer_maralexno_de/logs/`,
  error-page include, `proxy_intercept_errors on`, Upgrade headers,
  3600s timeouts, `proxy_buffering off`, `client_max_body_size 0`).
- **Regression test:** `$` variables (`$host`, `$uri`, `$query_string`,
  `$http_upgrade`, ...) must survive stub rendering byte-identical
  (2026-12-08 incident: a config rewrite lost `$` variables).
- **CI:** GitHub Actions runs `bash -n`, all unit tests, all six integration
  tests (sudo), and ShellCheck on every push to `main`.

## 13. Architectural decisions

| Date | Decision | Rationale | Consequences |
|---|---|---|---|
| 2026-12-19 | Comment policy: docs authoritative, headers max 5 lines, inline only why, no history in code; guard warns on headers above 10 lines | Long headers duplicated docs and drifted | Essay headers shortened phase by phase; unique content moved to docs first; security invariants stay in code |
| 2026-12-17 | Deep-audit hardening in five phases (symlink/certbot/marker, lock/logrotate/archive, allowlists/foreign installs/dev clone, backups/env/downloads, release assets/CI/docs) | Hostile local state and operator input must not steer root writes | Regression suites `tests/unit/test_audit_phase1.sh` to `test_audit_phase5.sh` keep the invariants; details in `CHANGELOG.md` |
| 2026-12-09 | Stubs are the single source of truth; `--enable-ssl` renders from stubs instead of Perl-regex rewriting | The regex rewrite was the fragile operation that lost `$` variables on 2026-12-08 | `vhost-ssl.sh` no longer needs `perl`; TLS output is fully determined by the stubs |
| 2026-12-09 | One stub per VHost type and protocol block (`.http.stub` + `.https.stub`), `location /` as a separate fragment | Users adapt stubs to their needs before generating; the generator only replaces placeholders | 6 types × 2 blocks + 7 fragments; proxy/node/redirect wired into `--create` in Phase 2 |
| 2026-12-09 | Generated configs carry a `# NVM type:` marker | `--enable-ssl` must know which stub rendered a config; the marker is the single source for that | Configs without the marker (pre-Phase-1) are rejected by `--enable-ssl` with a clear error |
| 2026-12-09 | Laravel document root is `htmldocs/public` | Laravel requires the `public` directory as web root | HTTP-01 webroot is read from the managed config, so it stays correct for Laravel |
| 2026-12-09 | Version stays `0.2.0`; `VERSION` file is the single source of truth | No version bump during intermediate work (maralex standard) | `APP_VERSION` is read from `VERSION` with a `0.2.0` fallback |
| 2026-12-09 | MIT license (proposal) | Matches docker-watchdog and ntfy-send; no license hint existed in the repo | Confirmed 2026-12-10 |
| 2026-12-10 | Version bumped to `0.3.0` (project decision); `VERSION` file is the single source of truth | Release the Phases 0–5 rework as 0.3.0 | `APP_VERSION` fallback is now `0.3.0`; the update fixture in `tests/integration/test_install.sh` is 0.4.0 |
| 2026-12-09 | Target packaging follows docker-watchdog (`install.sh`/`update.sh`/`migrate.sh`/`uninstall.sh`, `/opt/nginx-vhost-generator`) | One packaging pattern across the maintainer's tools; docs already describe the target layout so Phase 4 does not rewrite them | Installer/updater/migration land in Phase 4, not before |
| 2026-12-10 | Certbot only fetches certificates (`certonly`); it never edits Nginx configuration | Project rule (2026-12-10): `certbot --nginx` rewrote VHost configs on node1; only this tool edits configs | Runtime guard in `certbot_request_certificate`, static + runtime test `tests/unit/test_certbot_rule.sh`, docs in README/`docs/certbot-integration.md`; `--enable-ssl` refuses `managed by Certbot` configs |
| 2026-12-10 | Per-VHost directories use underscored names (`example.com` → `example_com`); proxy-only VHosts have `logs/` only | node1 standard, inspected live 2026-12-09 | Config file names stay `<domain>.conf`; `vhost_site_dir_name` maps domains, tested in `tests/unit/test_stubs.sh` |
| 2026-12-10 | `node` stays a separate VHost type although its stubs currently mirror `proxy` | Node apps may diverge later (e.g. websocket tuning) without re-creating VHosts; the type marker keeps them distinguishable | Two stub pairs with identical content for now; a later phase may fold `node` into a `proxy` alias if it never diverges |
| 2026-12-10 | HTTPS stubs listen with `http2` and include the central error pages | node1 standard (live portainer template) | `proxy_intercept_errors on` stays in the proxy/node `location /` fragments |
| 2026-12-10 | HTTP-01 webroot defaults to the shared `/var/www/letsencrypt/` (`DEFAULT_CERTBOT_WEBROOT`, derived from `WEB_ROOT_BASE`); `CERTBOT_WEBROOT` overrides it per invocation; no config-file value exists (the manager reads no general config file) | node1 standard; one directory answers the challenge for every domain | `@@ACME_WEBROOT@@` placeholder in every stub; `config_acme_webroot` reads it back from the config in `--enable-ssl`; `--adopt`/`--regenerate` keep the stored value, so existing VHosts never silently change webroot |
| 2026-12-10 | Proxy/node upstream is a required `--create` parameter (`@@UPSTREAM@@`); no fixed port defaults | Fixed ports are not generic; every deployment has its own upstreams | `--create proxy|node` without an upstream fails with a clear error |
| 2026-12-10 | `--list`/`--show` are read-only and do not require root; only configs with the `# NVM type:` marker count as managed | Listing must work without root; the marker is the single source of managed state | Unmanaged configs are counted and noted in `--list`, refused by `--show` |
| 2026-12-10 | Missing `logrotate` binary: rule file is still written, but `--ensure-logrotate` warns loudly and exits non-zero; `--create` only warns (best effort) | A silent exit 0 would pretend rotation works; failing VHost creation over a missing binary would be worse | The open node1 question (does the binary exist there) is checked live in Phase 4, daylight |
| 2026-12-10 | `--create` ensures the logrotate rule best-effort after every creation | Rotation coverage must not depend on remembering a separate command | The rule file is idempotent (no-op when up to date); failures only warn |
| 2026-12-10 | `--adopt` refuses configs with directives the stubs cannot represent; `--force` adopts anyway with a warning listing them | Never silently drop directives — a lost `location /api/` block would break a live site | The diff shows every change before confirmation; the backup keeps the original |
| 2026-12-10 | Adopt normalizes Certbot markers by re-rendering from the stubs (cert lines land after the log lines, the node1 standard position decided 2026-12-10) | The stub is the single source of truth; re-rendering keeps adopt and create byte-identical | Resolves the §14 constraint: the stub position is now the standard, matching the manual wg.maralexno.de fix |
| 2026-12-10 | `update.sh` preserves user-edited stubs via `.stub-manifest` (sha256); the new version is installed as `<name>.stub.new` | Users edit stubs to match their own standard; an update must not silently overwrite that | A missing manifest warns and replaces (old stubs are in the backup) |
| 2026-12-10 | The installer and updater install `logrotate` from APT when the binary is missing; Nginx/Certbot missing only warn | Logrotate is a hard requirement for rotated logs; Nginx/Certbot are host preconditions, not installed by this tool | Resolves the open node1 question (binary not found there) on the install path |
| 2026-12-10 | Missing dependencies (nginx, certbot, logrotate) are installed from APT only after an explicit interactive yes (default No, one prompt per dependency, answer read from `/dev/tty`); without a terminal the installer warns and continues; `NVM_AUTO_INSTALL_DEPS=true` installs without asking | Installing packages without asking is a silent system change; under `curl\|bash` stdin is the download pipe, so the prompt must use `/dev/tty`; automation needs an explicit opt-in | Supersedes the 2026-12-10 auto-install decision above (kept as history); `logrotate_install()` removed in favour of `dependencies_prompt_install()`/`dependencies_apt_install()`; `update.sh` skips the `nginx -t` verification with a warning when nginx is not installed; the nginx prompt warns that installing nginx starts the service and binds ports 80/443 (certbot/logrotate carry no such note: no service, no ports); covered by `tests/unit/test_dependencies.sh` + `tests/integration/test_install.sh` |
| 2026-12-10 | nginx is a hard requirement in `install.sh`/`update.sh`/`migrate.sh`: `dependencies_require_nginx()` runs before the first write in all three scripts; missing nginx + declined install (or no terminal) aborts with guidance and nothing written, so the script can simply be re-run after nginx is installed manually; `NVM_AUTO_INSTALL_DEPS=true` installs without asking; certbot/logrotate stay optional (prompt + warn-and-continue) | Without nginx no command works, so installing, updating or migrating a tool that cannot run hides the real error (missing nginx); the gate forces the fix at the right moment, and aborting before the first write keeps a failed run re-runnable | Supersedes the warn-and-continue nginx part of the 2026-12-10 interactive-prompts row above (kept as history); the `update.sh` `nginx -t` skip from that build is reverted — verification stays mandatory with rollback on failure; `dependencies_ensure_all()` renamed to `dependencies_ensure_optional()` (certbot + logrotate only); the modules are sourced once from the source tree at the gate (config.sh declares readonly variables, so a second source would fail); covered by `tests/unit/test_dependencies.sh` (new gate cases) + `tests/integration/test_install.sh` (abort + clean re-run for all three scripts) |
| 2026-12-10 | `--enable-ssl`/`--show` tolerate `-NNNN` certificate directories: exact `<domain>/` preferred, otherwise the highest-numbered `<domain>-NNNN/` with usable files (`certbot_certificate_dir`) | Certbot creates suffixed directories when the requested name is taken; refusing them left working certificates unusable | The rendered `ssl_certificate` lines point at the directory actually found |
| 2026-12-10 | `--check-renewal` runs exactly `certbot renew --dry-run` (read-only diagnosis, per-certificate OK/FAIL); the Certbot guard is extended narrowly to allow exactly that invocation, and refuses `renew` with any extra argument and any `--nginx`/`--apache` installer mode even with `certonly` | `certbot renew` reuses the stored authenticator and never touches Nginx config, so a dry run is safe; a narrow allowlist keeps the hard rule enforceable | Only `certbot_check_renewal` constructs a `renew` command; `certbot_request_certificate` still builds `certonly` only; `tests/unit/test_certbot_rule.sh` + `tests/unit/test_certbot_renewal.sh` assert both |
| 2026-12-16 | `--check-renewal` passes `--no-random-sleep-on-renew` | Certbot's non-interactive renewal delay (up to ~8 minutes per certificate) made the diagnosis look like it hangs on a host with many certificates | Guard allowlist updated to exactly `renew --dry-run --no-random-sleep-on-renew`; every other `renew` form still refused |
| 2026-12-16 | logrotate is a hard requirement like nginx in `install.sh`/`update.sh`/`migrate.sh` (`dependencies_require_logrotate()`, shared `dependencies_require_hard`); certbot stays optional | Per-site logs grow unbounded without rotation; the rule file alone does nothing when the binary is missing (found live on node1) | Supersedes the optional-logrotate part of the 2026-12-10 rows above (kept as history); covered by `tests/unit/test_dependencies.sh` + `tests/integration/test_install.sh` |
| 2026-12-16 | Generic server-level options live in one shared module (`vhost-server-options.sh`) with the same toggleable/marker-persisted contract as the proxy options: `--www-mode`, `--index`, `--root-return`, `--autoindex`, `--header`, `--charset`, `--exact-location`, `--deny-sensitive`, `--deny-hidden`, `--server-tokens`; adopt detects them, the wizard prompts for them, `--show` lists them. Adopt preserves existing site ownership (no `chown -R`) and clears generated Laravel `bootstrap/cache` files after a move | Hand-written configs carry these directives everywhere; without first-class options adopt would refuse or drop them, and recursively resetting ownership / stale Laravel path caches caused HTTP 500 after a nested move | One parser/renderer for create/adopt/regenerate/enable-ssl; values validated injection-safely; only the log directory/files the tool creates get the web owner |

## 14. Known constraints and technical debt

- **Constraint:** `--enable-ssl` requires the `# NVM type:` marker.
  **Impact:** Configs created before Phase 1 cannot be TLS-enabled without recreating them.
  **Possible future action:** `--adopt` takes them over instead (Phase 4).
- **Constraint:** The first real `nginx -t` on node1 has not run yet.
  **Impact:** Everything is verified only in this VM with mocked nginx/systemctl.
  **Possible future action:** Live test per `docs/LIVE-TEST.md` (daylight, one SSH session, maintainer go-ahead).

## 15. Change history

| Date | Change | Notes |
|---|---|---|
| 2026-12-05 | 0.2.0 shipped state | create/enable/disable, Certbot issuance, Perl-based TLS activation ("Phase 3.4") |
| 2026-12-09 | Phase 0: VERSION, CHANGELOG.md, LICENSE (MIT, proposal), docs/ARCHITECTURE.md, README rewritten to the docker-watchdog template | Version/phase statements made consistent (0.2.0) |
| 2026-12-09 | Phase 1: stubs as the single source of truth | `.conf` templates → `.stub` templates; `--enable-ssl` renders from stubs (no Perl); Laravel document root `public`; `# NVM type:` marker; `tests/unit/test_stubs.sh`; golden TLS test |
| 2026-12-10 | Phase 2: node1 standard in the stubs | Underscored directories, http2 + central error pages in all HTTPS stubs, `--create` for proxy/node/redirect, PHP-FPM default `/run/php/php8.4-fpm.sock`, configurable Certbot webroot (`CERTBOT_WEBROOT`), Certbot rule (`certonly` only, `managed by Certbot` refusal, rule test) |
| 2026-12-10 | Phase 3: `--list`/`--show`, logrotate rule | Managed-VHost listing and inspection (read-only, no root), managed rule `/etc/logrotate.d/nginx-vhosts` (daily, rotate 14, `create 0640 <web owner> <web group>`, postrotate `invoke-rc.d nginx rotate`), `--ensure-logrotate` with loud warning + non-zero exit when the `logrotate` binary is missing, best-effort rule ensure on `--create` |
| 2026-12-10 | Phase 4: `--adopt`/`--regenerate`/`--delete`, packaging | Adopt existing VHosts (type detection, Certbot normalization, unrepresentable-directive refusal/`--force`, site-directory alignment, backup + diff + confirmation), regenerate from stubs, delete with backup; `install.sh`/`update.sh`/`migrate.sh`/`uninstall.sh` (canonical `/opt/nginx-vhost-generator`, stub manifest, logrotate installed from APT when missing); dashboard extended to 11 entries; `docs/LIVE-TEST.md` |
| 2026-12-10 | Phase 5: Certbot alignment | TLS block in all six HTTPS stubs moved after the log lines (node1 standard, project decision 2026-12-10); HTTP-01 webroot default is now the shared `/var/www/letsencrypt/` (`CERTBOT_WEBROOT` override kept, existing VHosts keep their stored webroot); `-NNNN` certificate tolerance in `--enable-ssl`/`--show` (exact preferred, highest suffix otherwise); `--check-renewal` (`certbot renew --dry-run`, read-only, per-certificate report) with the guard extended narrowly; dashboard extended to 12 entries; `tests/unit/test_certbot_renewal.sh` + `tests/integration/test_certbot_renewal.sh` |
| 2026-12-10 | Interactive dependency prompts (project decision 2026-12-10) | `src/modules/system/dependencies.sh`: `install.sh`/`update.sh`/`migrate.sh` ask per missing dependency (nginx, certbot, logrotate) and install from APT only on an explicit yes (default No, prompt read from `/dev/tty`); no terminal → warn and continue; `NVM_AUTO_INSTALL_DEPS=true` installs without asking; the logrotate rule is still ensured even when the binary is declined; `update.sh` skips the `nginx -t` verification with a warning when nginx is not installed; `logrotate_install()` removed; `tests/unit/test_dependencies.sh` (PTY yes/no/mixed, no-TTY, auto-install) + `tests/integration/test_install.sh` extended |
| 2026-12-10 | nginx hard-requirement gate (project decision 2026-12-10) | `dependencies_require_nginx()` in `src/modules/system/dependencies.sh`: `install.sh`/`update.sh`/`migrate.sh` abort before their first write when nginx is missing and not installed on request (declined, or no terminal), with guidance to install nginx and re-run; `NVM_AUTO_INSTALL_DEPS=true` installs without asking; certbot/logrotate stay optional (prompt + warn-and-continue); `update.sh` `nginx -t` verification is mandatory again (the skip from the dependency-prompts build is reverted, with rollback on failure); `dependencies_ensure_all()` renamed to `dependencies_ensure_optional()`; modules sourced once from the source tree at the gate (config.sh readonly variables); tests in `tests/unit/test_dependencies.sh` (gate: present/yes/no/no-TTY/auto-install/APT failure) + `tests/integration/test_install.sh` (abort + clean re-run for all three scripts) |
| 2026-12-10 | 0.3.0 main milestone | Phases 0–5 rework, interactive dependency prompts and nginx hard-requirement gate pushed to main as 0.3.0 (never tagged or published as stable); MIT license confirmed |
| 2026-12-15 | Release conversion Phase 4 (local) | Version bumped to 0.4.0 release candidate (first stable; 0.3.0 was a main-only milestone, never a stable release), changelog section prepared, tests read the current version dynamically, artifact built and clean installed-tree acceptance run locally; push, node1 live acceptance and tag/release still require separate approval |
| 2026-12-14 | Release conversion Phase 3 (local) | Tag-only `.github/workflows/release.yml` (tag/VERSION/CHANGELOG check, guard, syntax, ShellCheck, full unit+integration suites, reproducible artifact, GitHub Release with changelog notes, no deployment), `scripts/build-release.sh` runtime-allowlist build with duplicate/forbidden-path/mode verification, `docs/RELEASING.md` release contract/checklist/manual fallback for the Actions billing lock, release-build tests for reproducibility, allowlist, modes, notes and fail-closed changelog/tag cases |
| 2026-12-14 | Release conversion Phase 2 (local) | `install.sh`/`update.sh` wired to the release channel through a minimal hash-verified bootstrap loader (both helpers, embedded SHA256 enforced by tests): default latest stable, `--version` pin/rollback, explicit `--channel dev`, local clone without selection, installed tree never its own update source, positional update ref removed, stable no-op downloads/verifies before reporting, marker records channel/version/tag/ref, shared `bootstrap/installer-common.sh` extraction (guard duplicates 13 -> 11), `migrate.sh` documented and marked as local-only; mocked-GitHub integration tests in `tests/integration/test_release_install.sh` cover piped stable install, installed-tree stable update/no-op, pinned rollback, dev update and fail-closed no-release/checksum cases |
| 2026-12-14 | Release conversion Phase 1 (local) | Shared `bootstrap/release-channel.sh` core added: default latest stable, `--version vX.Y.Z` pin, explicit `--channel dev`, legacy `NVM_REF` as dev/test hook only, env/CLI precedence and conflict refusal, draft/prerelease rejection, required release asset + `SHA256SUMS`, unique checksum entry, archive path/entry-type safety, extracted `VERSION` must match the tag, local-checkout detection that never treats the installed tree as its own update source; mocked-network unit tests in `tests/unit/test_release_channel.sh`. Not yet wired into `install.sh`/`update.sh` (Phase 2) |
| 2026-12-14 | Release conversion Phase 0 (local) | Code guard added (`scripts/guard.py` + `guard.json`, warn 400 / fail 700, duplicate baseline capped at the exact current count with expiring installer allowlist entries until the shared bootstrap extraction); 918-line `vhost-adopt.sh` split into inspect/render/adopt/regenerate/delete modules without behavior change; integration tests share `tests/integration/helper.sh`; complete `ci.yml` and new `ci-guard.yml` prepared for manual workflow upload |
