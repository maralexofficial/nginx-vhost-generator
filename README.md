# Nginx VHost Manager

A modular, English-only Bash CLI for managing Nginx virtual hosts on Debian 13.
VHosts are generated from user-editable stub templates: the generator only
replaces placeholders such as the domain, so every user can adapt the
generated VHosts to their own needs before generating.

[![CI](https://github.com/maralexofficial/nginx-vhost-generator/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/maralexofficial/nginx-vhost-generator/actions/workflows/ci.yml)

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Canonical paths](#canonical-paths)
- [Configuration](#configuration)
- [VHost types and stubs](#vhost-types-and-stubs)
- [CLI reference](#cli-reference)
- [TLS behaviour](#tls-behaviour)
- [Safety](#safety)
- [Tests and CI](#tests-and-ci)
- [Development and releases](#development-and-releases)
- [Documentation](#documentation)
- [Options reference](docs/OPTIONS.md)
- [User guide](docs/USER-GUIDE.md)
- [License](#license)

## Features

- Stub-based VHost generation: one user-editable stub per VHost type and
  protocol block (HTTP stub + HTTPS stub); only placeholders are replaced.
- VHost types `static`, `php`, `laravel`, `proxy`, `node` and `redirect`
  (Laravel document root is `htmldocs/public`; proxy/node take a required
  upstream `host:port`; redirect takes a required target URL), plus
  operator-defined custom stub types from
  `/etc/nginx-vhost-generator/stubs/` (`--list-stubs`; based-on a builtin
  type, so every generic option, the wizard, adopt, regenerate and
  enable-SSL work unchanged; updates never overwrite them).
- Per-VHost directories use underscored names (`/var/www/<domain_underscored>/`);
  proxy-only VHosts have `logs/` only.
- Log directives in every stub: `access_log` and `error_log` point into
  the VHost's own `logs/` directory.
- HTTPS blocks use `http2` and include the central error pages
  (`/etc/nginx/snippets/global-error-location.conf`).
- HTTPS activation renders the HTTPS block from the stub — no regular
  expression rewriting of generated configs; TLS 1.2/1.3, session cache,
  no HSTS, HTTP-01 challenge location preserved.
- Certificate requests via Certbot HTTP-01 (webroot) or Cloudflare DNS-01,
  including wildcard certificates. Certbot only fetches certificates
  (`certonly`); it never edits Nginx configuration — only this tool does.
- Atomic config writes, `nginx -t` validation before every reload, rollback
  on failure, a global operation lock.
- Toggleable server-level options, each recorded in its own
  `# NVM ...:` marker and preserved by `--regenerate`/`--enable-ssl`:
  `--www-mode`, `--index`, `--root-return`, `--autoindex`, repeatable
  `--header`, `--charset`, repeatable `--exact-location`,
  `--deny-sensitive`, `--deny-hidden`, `--server-tokens` and custom
  error pages (`--error-page`, `--error-root`, `--error-snippet`),
  `--proxy-cache` and `--logrotate-compress` (see
  [Server options](#server-options)). `--adopt` detects them in an
  existing config, the wizard prompts for them, and `--show` lists them.
- `--adopt` takes over an existing hand-written VHost: aligns the site
  directory to the underscored standard, re-renders the config from the
  stub, backs up first, shows the diff and replaces only after explicit
  confirmation. Certbot-edited configs are normalized to the stub
  standard; directives the stubs cannot represent are refused unless
  `--force` is given. Adopt preserves the ownership of existing site
  content (no recursive `chown -R`) and clears generated Laravel
  `bootstrap/cache` files after a move. `--regenerate` re-renders
  managed VHosts from the stubs (diff first, confirm, backup);
  `--delete` removes a managed VHost with confirmation and a backup of
  config and site directory.
- Installer, updater, migrator and uninstaller in the docker-watchdog
  pattern: canonical install under `/opt/nginx-vhost-generator` with CLI
  symlink `/usr/local/bin/nginx-vhost-generator` and configuration in
  `/etc/nginx-vhost-generator`.
- Domain and PHP-FPM socket validation; `.env` parsed as data, never sourced.

## Requirements

- Debian 13, Bash 5+, root privileges for system changes
- Nginx 1.25.1 or newer (HTTPS stubs use the `http2 on;` directive;
  older nginx rejects it and `nginx -t` fails closed before reload)
- Nginx and logrotate are hard requirements: without nginx this
  tool cannot do anything, and without logrotate the per-VHost
  logs are never rotated. So `install.sh`, `update.sh` and
  `migrate.sh` abort before writing anything when either is
  missing and not installed on request — install it first and
  re-run the script, or answer yes, or set
  `NVM_AUTO_INSTALL_DEPS=true` to install it without asking.
- Certbot (certificate issuance) is optional: the installer asks
  interactively before installing it from APT when missing
  (default answer: No; declining only warns). Set
  `NVM_AUTO_INSTALL_DEPS=true` to install it without asking, for
  example for automation.
- PHP-FPM and its Unix socket for PHP-FPM and Laravel virtual hosts
- Certbot for certificate issuance; the Cloudflare DNS authenticator
  is installed from APT when required

## Creating VHosts: wizard or one-liner

Guided wizard (prompts on the terminal, summary + confirmation
before anything is written):

```bash
sudo nginx-vhost-generator --wizard
```

The wizard is optional: every field has a CLI equivalent, and the
full-parameter one-liner is fully non-interactive with `--yes`:

```bash
sudo nginx-vhost-generator --create app.example.com proxy 127.0.0.1:9000 --websockets --enable --ssl --email admin@example.com --method http --yes
sudo nginx-vhost-generator --create cms.dev.example.com laravel --parent dev.example.com --no-ssl --yes
sudo nginx-vhost-generator --create go.example.com redirect https://example.org/ --yes
sudo nginx-vhost-generator --create auth.example.com proxy 127.0.0.1:8787 --no-access-log --forwarded-for overwrite --local-path /healthz --allow 'GET =/oauth/callback' --allow 'POST =/oauth/token' --allow 'GET /updates/' --enable --ssl --email admin@example.com --method http --yes
sudo nginx-vhost-generator --create example.com static --www-mode to-apex --index 'index.html index.htm' --charset utf-8 --header 'X-Frame-Options: SAMEORIGIN' --exact-location '/robots.txt text/plain' --deny-sensitive --no-server-tokens --yes
```

Options: `--parent`, `--websockets`/`--no-websockets`,
`--no-access-log`/`--access-log`, `--forwarded-for append|overwrite`,
`--local-path /path` (repeatable), `--allow 'METHOD =/path'`
(repeatable), `--no-intercept-errors`/`--intercept-errors`,
`--max-body-size SIZE`, `--proxy-timeout SECONDS`,
`--no-error-log`/`--error-log`, the server options below,
`--enable`/`--no-enable`, `--ssl`/`--no-ssl` with `--email` and
`--method http|cloudflare`, `--yes`.

### Server options

Generic server-level options for `--create` and `--adopt`. Every one
is independently toggleable, recorded in its own `# NVM ...:` marker
when it differs from the default, preserved by `--regenerate` and
`--enable-ssl`, detected and kept by `--adopt` (the same flags on
`--adopt` set, replace or clear a detected value), prompted for in
the wizard, and listed by `--show`:

| Option | Effect |
|---|---|
| `--www-mode none\|alias\|to-www\|to-apex` | www handling (default `none`): `alias` serves both the domain and its `www.` name from one block; `to-www` makes `www.<domain>` canonical and 301-redirects the apex name to it; `to-apex` makes the apex canonical and 301-redirects `www.<domain>` to it. The redirect keeps the request URI. |
| `--index 'a b'` | Space-separated index file names, replacing the stub's `index` directive (added when the stub has none). File names only, no paths. |
| `--root-return CODE` / `--no-root-return` | `location /` returns the HTTP status `CODE` (100–599) instead of serving files, e.g. `--root-return 404` for a placeholder VHost. `--no-root-return` restores normal serving. |
| `--autoindex` / `--no-autoindex` | Directory listing (`autoindex on;`); default off. |
| `--header 'Name: value'` (repeatable) / `--no-headers` | One `add_header Name "value" always;` per flag, e.g. security headers. Values must not contain quotes, backslashes, braces or `$` variables (injection-safe rendering); semicolons are allowed, so a Content-Security-Policy fits. `--no-headers` clears the list. |
| `--charset NAME` | Renders `charset NAME;`, e.g. `--charset utf-8`. `--charset off` renders no charset directive and records that choice. |
| `--exact-location '/path mime/type'` (repeatable) / `--no-exact-locations` | Exact-match location serving one file with a fixed type: `location = /path { default_type mime/type; try_files $uri =404; }`, e.g. `--exact-location '/robots.txt text/plain'`. `--no-exact-locations` clears the list. |
| `--deny-sensitive` / `--no-deny-sensitive` | Denies requests for sensitive file extensions (`.env`, `.ini`, `.log`, `.sql`, `.sqlite`, `.sqlite3`, `.bak`, `.conf`, `.dist`); default off. |
| `--deny-hidden` / `--no-deny-hidden` | Denies hidden files (`location ~ /\.(?!well-known).*`), keeping `/.well-known/` reachable for ACME. The static/php/laravel stubs already deny hidden files by default, so `--no-deny-hidden` removes that stub block; for proxy/node/redirect `--deny-hidden` adds it. |
| `--server-tokens` / `--no-server-tokens` | nginx version disclosure (default on, the nginx default). `--no-server-tokens` renders `server_tokens off;`, hiding the version in error pages and the `Server` header. |

Two independently toggleable options protect sensitive upstreams
(e.g. an OAuth broker whose callback URL carries a code in the query
string): `--no-access-log` renders `access_log off;` instead of the
site log (toggle back with `--access-log`), and
`--forwarded-for overwrite` (proxy/node only) sets
`X-Forwarded-For` to the immediate client address instead of
appending to a client-supplied chain (default `append`). Each is
recorded in its own marker (`# NVM access-log: off`,
`# NVM forwarded-for: overwrite`) and preserved by `--regenerate`
and `--enable-ssl`; `--adopt` detects an existing `access_log off;`
or X-Forwarded-For overwrite and keeps it, and accepts the same
flags to set or toggle back each option. The wizard asks for both
separately.

`--local-path /path` (proxy/node only, repeatable) renders an
exact-match location that only answers loopback clients
(`allow 127.0.0.1; allow ::1; deny all;`) and proxies to the same
upstream — for endpoints that must stay local, e.g. a health check
(`--local-path /healthz`). Paths must be absolute exact paths without
query string or wildcards. Each path is recorded in its own
`# NVM local-path:` marker and preserved by `--regenerate` and
`--enable-ssl`; `--adopt` detects existing loopback-only locations
and keeps them, accepts `--local-path` to set the list explicitly,
and `--no-local-paths` to clear it. The wizard asks for local paths
optionally (space-separated).

Further independently toggleable options, each marker-persisted and
preserved by `--regenerate`/`--enable-ssl`, detected by `--adopt`,
asked in the wizard, one-liner parity: `--allow 'METHOD =/exact'`
or `--allow 'METHOD /prefix/'` (proxy/node, repeatable) makes the
main location return 404 and only the allowed method+path locations
proxy (`limit_except METHOD { deny all; }`); `--no-allow` on
`--adopt` clears detected rules. `--no-intercept-errors` renders
`proxy_intercept_errors off;`. `--max-body-size SIZE` (validated,
e.g. `10m`; default `0` unlimited) and `--proxy-timeout SECONDS`
(1–86400; default 3600, applied to read/send/connect) tune the
proxy. `--no-websockets` is now marker-persisted too, so regenerate
no longer restores the Upgrade headers. `--no-error-log` renders
`error_log off;` (all types). The proxy stubs also set
`X-Forwarded-Host $host` (overwrite, never client-supplied).

## Installation

Install the latest stable GitHub Release directly:

```bash
curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/bootstrap.sh | sudo bash -s -- install
```

`bootstrap.sh` is the single online entry point
(`install|update|migrate`); channel logic lives exactly there.
`install.sh`, `update.sh` and `migrate.sh` are local-tree-only and
refuse to run piped alone. The one-liner downloads the bootstrap
from `main`, verifies the shared channel core against a hash
embedded in the bootstrap,
and then installs the latest stable release asset after SHA256
verification. If no stable release, asset or checksum can be verified,
it fails closed and never falls back to `main`. The first stable
release is 0.4.0; until it is published, the stable
one-liner therefore aborts instead of installing a development state.

Pin an exact stable release, or explicitly follow the development
branch:

```bash
curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/bootstrap.sh | sudo bash -s -- install --version v0.4.0
```

The dev channel never downloads a branch archive (that would need
unauthenticated access and fails for private repositories): run it
inside a local git clone, which is pulled fast-forward through its
origin (deploy key / SSH alias) and installed from the local tree.
Without a clone it fails closed with clone instructions:

```bash
git clone git@github.com:maralexofficial/nginx-vhost-generator.git
cd nginx-vhost-generator
sudo bash bootstrap.sh install --channel dev
sudo bash bootstrap.sh update --channel dev
```

From a checked-out clone, `sudo bash install.sh` without a
channel/version selection installs from that clone and downloads
nothing:

```bash
git clone https://github.com/maralexofficial/nginx-vhost-generator.git
cd nginx-vhost-generator
sudo bash install.sh
```

The installer copies the tool to `/opt/nginx-vhost-generator`, creates
the CLI symlink `/usr/local/bin/nginx-vhost-generator`, creates
`/etc/nginx-vhost-generator/.env` from the template when missing, and
ensures the logrotate rule. nginx and logrotate are hard
requirements and are checked first, before anything is written:
if one is missing, the installer asks once whether to install it
from APT (explicit yes only, default No). Declining, or no
terminal, aborts the installation with a clear error and nothing
is written, so install.sh can simply be re-run after it is
installed manually. The remaining optional dependency (certbot)
is never installed silently: the installer asks first (default
No) and installs it from APT only on an explicit yes. Declining
only warns about what will not work; the tool is installed either
way. The nginx
prompt additionally warns that installing nginx from APT
starts the nginx service immediately and binds ports 80/443 — on a
host where nginx is deliberately absent or another web server runs,
that changes the running system, it is not just a package install.
Without
a terminal (non-interactive run, CI) the installer warns instead of
asking about the optional dependency and aborts when nginx or
logrotate is missing; `NVM_AUTO_INSTALL_DEPS=true` installs missing dependencies
without asking. See [logrotate](#listing-inspecting-and-log-rotation)
for what the logrotate rule covers.

`install.sh` refuses an existing installation; use `bash bootstrap.sh update` instead.
By default it updates to the latest stable release (downloaded and
SHA256-verified even when already current, before reporting a no-op);
`--version vX.Y.Z` pins a release or rollback target (a downgrade also
needs `--allow-downgrade`), and `--channel dev` explicitly follows
`main`. It shows old → new version, backs up the previous installation
under `/opt/nginx-vhost-generator/backup/<timestamp>/`, preserves
`.env` and keeps user-edited stubs, installing the new version as
`<name>.stub.new`. The ownership marker records channel, version and
tag/ref/commit; a dev update with the same version but a new
commit is a real update, not a no-op. `migrate.sh` moves an existing clone checkout into the
canonical layout without touching VHosts; it is local-only, downloads
nothing, and `update.sh` moves the migrated installation to Stable
afterwards; `uninstall.sh` removes the tool (VHost
configurations, site directories, certificates and the logrotate rule are
never removed; `--purge` also removes `/etc/nginx-vhost-generator`).
Edit the stubs under `/opt/nginx-vhost-generator/src/templates/` to match
your own VHost standard before generating.

## Canonical paths

Target layout (the Phase 4 installer creates it; the paths the tool uses
today are the same defaults):

| Path | Purpose |
|---|---|
| `/opt/nginx-vhost-generator` | Program files |
| `/usr/local/bin/nginx-vhost-generator` | CLI symlink |
| `/etc/nginx-vhost-generator/` | Configuration (`.env` with the Cloudflare token) |
| `/etc/nginx-vhost-generator/stubs/` | Custom stub types (`<name>.http.stub`, `<name>.https.stub`, optional `locations/<name>.stub`); created by the installer, never overwritten by updates |
| `/etc/nginx-vhost-generator/cloudflare.ini` | Generated Cloudflare credentials (`0600`) |
| `/var/www/<domain_underscored>/` | Per-VHost `htmldocs/`, `logs/`, `files/` (proxy-only VHosts: `logs/` only) |
| `/etc/nginx/sites-available/<domain>.conf` | Generated VHost configuration |
| `/etc/nginx/sites-enabled/<domain>.conf` | Enable symlink |
| `/etc/letsencrypt/live/<domain>/` | Certbot certificate files |

## Configuration

Environment variables (all optional, shown with defaults):

| Variable | Default | Purpose |
|---|---|---|
| `WEB_ROOT_BASE` | `/var/www` | Base directory for VHost directories |
| `NGINX_SITES_AVAILABLE` | `/etc/nginx/sites-available` | Generated configs |
| `NGINX_SITES_ENABLED` | `/etc/nginx/sites-enabled` | Enable symlinks |
| `WEB_OWNER` / `WEB_GROUP` | `www-data` / `www-data` | Ownership of VHost directories |
| `PHP_FPM_SOCKET` | `/run/php/php8.4-fpm.sock` | Default PHP-FPM socket for PHP/Laravel |
| `CERTBOT_WEBROOT` | (shared `/var/www/letsencrypt/`) | HTTP-01 webroot override (wins over the shared default) |
| `CERTBOT_LIVE_DIR` | `/etc/letsencrypt/live` | Certbot live directory |
| `CERTBOT_CONFIG_DIR` | `/etc/nginx-vhost-generator` | Manager config directory |
| `NVM_CONFIG_DIR` | `/etc/nginx-vhost-generator` | Configuration tree (`.env`, custom stubs under `stubs/`) |
| `NVM_STUBS_DIR` | `$NVM_CONFIG_DIR/stubs` | Custom stub types directory override |
| `NVM_AUTO_INSTALL_DEPS` | (unset) | `true` installs missing dependencies (nginx, certbot, logrotate) from APT without asking; used by `install.sh`/`update.sh`/`migrate.sh` for automation |
| `NVM_CHANNEL` | (unset = stable online, local from a clone) | `stable` or `dev` for `bootstrap.sh`; CLI `--channel` wins |
| `NVM_VERSION` | (unset) | Stable release pin `vX.Y.Z` for `bootstrap.sh`; CLI `--version` wins |
| `NVM_REPO` | derived from the local clone's `origin`, else `maralexofficial/nginx-vhost-generator` | GitHub `owner/repo` used for release/bootstrap downloads; an explicit value always wins. Without it, installers run inside/near a clone derive the slug from `git remote get-url origin` (https/ssh/scp-style incl. SSH aliases); without a clone/origin the documented default is used |
| `NVM_BOOTSTRAP_REF` | `main` | Ref for the hash-verified bootstrap helpers in the piped one-liner; set to a release tag to pin the bootstrap too |
| `NVM_REF` | (unset) | Legacy dev/test hook: selects the dev channel with this ref; refused with Stable/`--version` |

Cloudflare DNS-01 needs an API token with `Zone:DNS:Edit` permissions,
scoped to the zones you manage (never the Global API Key). Copy
`.env.example` to `/etc/nginx-vhost-generator/.env` and set
`CLOUDFLARE_API_TOKEN`. The file must be root-owned with mode `0600`; its
directory is root-owned with mode `0700`. See
[Certbot integration](docs/certbot-integration.md).

## VHost types and stubs

Stubs live in `src/templates/`. Each type has an HTTP stub and an HTTPS
stub; the `location /` block of each type lives in
`src/templates/locations/`. Edit a stub to change what the generator
produces — the generator only replaces the placeholders:

| Placeholder | Replaced with |
|---|---|
| `@@DOMAIN@@` | The domain (`example.com`) |
| `@@WEB_ROOT@@` | The document root (`/var/www/example_com/htmldocs`, Laravel: `.../public`; proxy/node/redirect: the site directory itself) |
| `@@ACCESS_LOG@@` | `/var/www/<domain_underscored>/logs/access.log` |
| `@@ERROR_LOG@@` | `/var/www/<domain_underscored>/logs/error.log` |
| `@@ACME_WEBROOT@@` | Webroot of the `/.well-known/acme-challenge/` location (shared `/var/www/letsencrypt/` by default, `CERTBOT_WEBROOT` if set; `--adopt`/`--regenerate` keep the value stored in the config) |
| `@@PHP_FPM_SOCKET@@` | The PHP-FPM socket (PHP/Laravel only) |
| `@@MAIN_LOCATION@@` | The type's `location /` block (or the HTTPS redirect during `--enable-ssl`) |
| `@@SSL_CERTIFICATE@@` | `/etc/letsencrypt/live/<domain>/fullchain.pem` (HTTPS stub) |
| `@@SSL_CERTIFICATE_KEY@@` | `/etc/letsencrypt/live/<domain>/privkey.pem` (HTTPS stub) |
| `@@UPSTREAM@@` | Upstream `host:port` (proxy/node stubs) |
| `@@REDIRECT_TARGET@@` | Redirect target URL (redirect stub) |

After rendering, the generator verifies that no `@@...@@` placeholder
remains; a leftover placeholder fails loudly instead of producing a broken
config. `$` variables (`$host`, `$uri`, `$query_string`, ...) pass through
byte-identical — a regression test guards the 2026-12-08 incident where a
config rewrite lost `$` variables.

Generated configurations start with a `# NVM type: <type>` marker so later
commands know which stub rendered them. Configs without the marker (created
before the stub rework) cannot be TLS-enabled; recreate them instead.

### Custom stub types

Define your own type in the configuration directory (the installer
creates it; updates never overwrite its content):

```text
/etc/nginx-vhost-generator/stubs/<name>.http.stub      (required)
/etc/nginx-vhost-generator/stubs/<name>.https.stub     (required)
/etc/nginx-vhost-generator/stubs/locations/<name>.stub (optional)
```

Without a location fragment the based-on builtin fragment is used.
The HTTP stub carries a metadata header — `based-on` selects every
generic behaviour of that builtin type (layout, document root, which
options apply, wizard prompts, adopt detection), `extra` is the
`--create`/`--adopt` positional argument and must match based-on
(`static`→`none`, `php`/`laravel`→`socket`, `proxy`/`node`→`upstream`,
`redirect`→`redirect`):

```nginx
# NVM stub: myapp
# NVM description: My application proxy
# NVM extra: upstream
# NVM based-on: proxy
```

Names must match `^[a-z][a-z0-9-]*$` and must not collide with a
builtin type; symlinks and traversal are refused, and placeholders
are allowlisted at load (the table above; `@@MAIN_LOCATION@@` only
in HTTP/HTTPS stubs, SSL placeholders only in the HTTPS stub).
`--list-stubs` lists builtin and custom types and reports invalid
custom stubs with their error. Custom types work with `--create`,
the wizard (dynamic list), `--adopt`, `--regenerate`,
`--enable-ssl`, `--show` and `--delete`; the marker keeps the custom
name. Full rules: [docs/OPTIONS.md](docs/OPTIONS.md#custom-stub-types).

## CLI reference

```bash
sudo bash bin/nginx-vhost-generator
sudo bash bin/nginx-vhost-generator --create example.com static
sudo bash bin/nginx-vhost-generator --create example.com php /run/php/php8.4-fpm.sock
sudo bash bin/nginx-vhost-generator --create example.com laravel /run/php/php8.4-fpm.sock
sudo bash bin/nginx-vhost-generator --create example.com proxy 127.0.0.1:9000
sudo bash bin/nginx-vhost-generator --create example.com node 127.0.0.1:3000
sudo bash bin/nginx-vhost-generator --create example.com redirect https://example.org/
sudo bash bin/nginx-vhost-generator --create app.example.com myapp 127.0.0.1:9000
sudo bash bin/nginx-vhost-generator --list-stubs
sudo bash bin/nginx-vhost-generator --enable example.com
sudo bash bin/nginx-vhost-generator --disable example.com
sudo bash bin/nginx-vhost-generator --list
sudo bash bin/nginx-vhost-generator --show example.com
sudo bash bin/nginx-vhost-generator --ensure-logrotate
sudo bash bin/nginx-vhost-generator --ensure-logrotate --logrotate-compress off
sudo bash bin/nginx-vhost-generator --request-certificate example.com http admin@example.com
sudo bash bin/nginx-vhost-generator --request-certificate example.com cloudflare admin@example.com
sudo bash bin/nginx-vhost-generator --request-certificate example.com cloudflare admin@example.com --wildcard
sudo bash bin/nginx-vhost-generator --enable-ssl example.com
sudo bash bin/nginx-vhost-generator --check-renewal
sudo bash bin/nginx-vhost-generator --adopt example.com
sudo bash bin/nginx-vhost-generator --adopt example.com --www-mode to-apex --deny-sensitive --no-server-tokens
sudo bash bin/nginx-vhost-generator --adopt example.com proxy 127.0.0.1:9000
sudo bash bin/nginx-vhost-generator --create cms.dev.example.com laravel --parent dev.example.com
sudo bash bin/nginx-vhost-generator --adopt cms.dev.example.com laravel --parent dev.example.com
sudo bash bin/nginx-vhost-generator --regenerate example.com
sudo bash bin/nginx-vhost-generator --regenerate --all
sudo bash bin/nginx-vhost-generator --delete example.com
```

Run without arguments to open the interactive dashboard (create, enable,
disable, list, show, request certificate, enable HTTPS, check certificate
renewal, adopt, regenerate, delete, ensure log rotation). New VHosts are created enabled by default; use `--no-enable` to create them disabled and `--enable` to enable them later
after checking the generated config.

### Generated layout

```text
/var/www/example_com/
├── htmldocs/            # document root (laravel: htmldocs/public)
├── logs/
│   ├── access.log
│   └── error.log
└── files/               # private, never referenced by the config
```

Proxy-only VHosts have `logs/` only (no `htmldocs/`, no `files/`).

## Listing, inspecting and log rotation

`--list` prints every VHost the tool manages (domain, type, enabled
state, SSL state). Configurations in `sites-available` without the
`# NVM type:` marker were not created by this tool and are only counted,
not listed. `--show DOMAIN` prints one VHost's details: config path,
type, document root (or upstream / redirect target / PHP-FPM socket),
log paths, the server options (www mode, index, root return,
autoindex, charset, custom headers, exact locations, deny-sensitive,
deny-hidden, server tokens), SSL certificate state and enabled state.
Both commands are read-only and do not require root.

```text
$ bin/nginx-vhost-generator --list
DOMAIN                           TYPE       ENABLED   SSL
example.com                      static     yes       yes
portainer.example.com            proxy      yes       yes
```

Per-VHost logs live in `/var/www/<domain_underscored>/logs/` and are
rotated by the managed logrotate rule `/etc/logrotate.d/nginx-vhosts`
(daily, 14 rotations, `missingok`, `notifempty`, `sharedscripts`,
`create 0640 www-data adm`, `invoke-rc.d nginx rotate` after
rotation). Compression is on by default (`compress` +
`delaycompress`); `--logrotate-compress on|off` changes it globally,
persisted in `/etc/nginx-vhost-generator/logrotate.conf` and
respected by every later ensure/update (`off` renders explicit
`nocompress`). The wizard prompts for it and `--show` lists it.
`--ensure-logrotate` creates or checks the rule; `--create` does the
same best-effort for every new VHost. The
rule file is written even when the `logrotate` binary is not
installed on the host — but then nothing is actually rotated: the
tool warns loudly and `--ensure-logrotate` reports failure until
logrotate is installed. logrotate is a hard requirement for the
installer, updater and migrator (like nginx): they abort before
writing anything when it is missing and not installed on request.

## Adopting, regenerating and deleting VHosts

With `--parent PARENT_DOMAIN` on `--create`/`--adopt`, a subdomain is
nested under the parent site directory but outside its `htmldocs`:
`/var/www/<parent_underscored>/subdomains/<label>/{files,htmldocs,logs}`
(Laravel root `.../htmldocs/public`). The layout is recorded with a
`# NVM parent:` marker; `--delete` then removes only the nested site
directory, never the parent or siblings, and a VHost with a
non-standard document root is deleted config-only.

`--adopt DOMAIN [TYPE [EXTRA]]` takes over an existing VHost that was
not created by this tool. It detects the type (proxy by `proxy_pass`,
PHP/Laravel by `fastcgi_pass`, redirect by a non-HTTPS `return 301`,
otherwise static), reads the document root, log paths, upstream and
certificate paths from the current config, and then:

1. Backs up the config and the site directory under
   `/var/backups/nginx-vhost-generator/<domain>-<timestamp>/` (backups
   are never deleted by the tool).
2. Moves the site directory to the underscored standard name when it
   differs (`/var/www/example.com/` → `/var/www/example_com/`), creating
   the `files/`/`htmldocs/`/`logs/` structure (proxy-only VHosts get
   `logs/` only); content and existing log files are preserved.
   Ownership of existing content is preserved too: adopt never runs a
   recursive `chown -R` over the site (only the log directory and log
   files it creates get the web owner), so application permissions
   such as a Laravel `storage/` tree survive the move unchanged.
   After moving a Laravel app, the generated files in
   `bootstrap/cache` (`config.php`, `routes*.php`, `events.php`,
   `services.php`, `packages.php`) are cleared, because cached
   config/routes/views can embed absolute paths of the old location;
   they are rebuilt on the next request. Only those known generated
   files inside a real Laravel tree (`artisan` + `bootstrap/cache`)
   are removed.
3. Re-renders the config from the stub and shows the full diff.
4. Replaces the config only after explicit confirmation (`yes` — `--yes`
   skips the prompt).

Adopt also detects the [server options](#server-options) already
present in the existing config (www alias/redirect blocks, `index`,
a `location /` return code, `autoindex on;`, `add_header` lines,
`charset`, exact-match file locations with `default_type`, the
sensitive/hidden deny blocks and `server_tokens off;`) and keeps
them, recording each in its marker. Passing the option flags to
`--adopt` overrides the detected values; the clearing forms
(`--www-mode none`, `--no-root-return`, `--no-autoindex`,
`--no-headers`, `--charset off`, `--no-exact-locations`,
`--no-deny-sensitive`, `--no-deny-hidden`, `--server-tokens`) turn a
detected option back off.

Configs with `# managed by Certbot` markers are normalized: the Certbot
redirect block and Certbot comments are dropped, certificate lines move
to the standard position after the log lines, and the HTTPS redirect becomes a plain
`return 301`. If the existing config contains directives the stubs
cannot represent (for example an extra `location /api/` block), adopt
refuses and lists the lost directives — pass `--force` to adopt anyway
(the directives are dropped and the warning is printed). `--enable-ssl`
still refuses Certbot-managed configs; `--adopt` is the only path that
normalizes them.

`--regenerate DOMAIN` re-renders one managed VHost from the stubs; a
VHost that is already up to date is reported as such without a backup or
a prompt. `--regenerate --all` re-renders every managed VHost, confirming
each changed one unless `--yes` is given. `--delete DOMAIN` removes a
managed VHost only: it prints a plan, backs up the config and the site
directory, disables the VHost, then removes the config and the site
directory. Unmanaged configurations are refused. Deleting never touches
unrelated data; the site directory must be under the web root and not a
symlink.

## TLS behaviour

The `--enable-ssl` command requires an enabled managed VHost and existing
Certbot files under `/etc/letsencrypt/live/<domain>/` — or under the
highest-numbered `<domain>-NNNN/` directory when only a suffixed one
exists (for example `mail.maralexno.de-0001`); the rendered certificate
lines point at the directory actually found. It renders the
HTTPS server block from the type's HTTPS stub and re-renders the HTTP block
from the type's HTTP stub with the `location /` block replaced by a 301
redirect to HTTPS. The dedicated `/.well-known/acme-challenge/` location is
kept before the redirect so HTTP-01 renewals remain possible. TLS 1.2 and
1.3 are enabled; HSTS is intentionally not enabled automatically. HTTPS
blocks listen with `http2` and include the central error pages
(`include /etc/nginx/snippets/global-error-location.conf;`).

The command uses an atomic replacement, validates with `nginx -t`, reloads
Nginx, and restores the original file if validation or reload fails. It
refuses to modify a configuration that already contains the manager's TLS
marker. It also refuses configurations containing `managed by Certbot`
markers: Certbot must never edit VHost configurations — only this tool
does; remove the Certbot-managed lines (or recreate the VHost) and retry.
See [TLS activation](docs/tls-activation.md).

## Safety

- Domain and PHP-FPM socket validation; no overwrite of existing site
  directories or configurations
- Private files stay outside the document root
- Nginx configuration is tested before reload; failed TLS changes are
  rolled back
- Cloudflare credentials are not committed, sourced as shell code, logged,
  or passed as command-line arguments
- Certbot only fetches certificates (`certbot certonly`); it never edits
  Nginx configuration — `certbot --nginx` is forbidden and guarded by a
  test (`tests/unit/test_certbot_rule.sh`). The only other Certbot
  invocation is the read-only renewal diagnosis `--check-renewal`
  (exactly `certbot renew --dry-run --no-random-sleep-on-renew`,
  never a real renewal; the flag skips Certbot's random delay of
  up to ~8 minutes per certificate).
- The logrotate rule `/etc/logrotate.d/nginx-vhosts` is managed by the
  tool; a foreign rule file is refused unchanged, a changed managed rule
  is backed up before replacement; a missing `logrotate` binary is
  warned about loudly instead of silently pretending rotation works —
  logrotate is a hard requirement for install/update/migrate (like
  nginx), and no package is ever installed silently
- `--adopt` backs up before changing anything and replaces a config only
  after confirmation; directives the stubs cannot represent are refused
  unless `--force` is given; `--delete` only removes managed VHosts and
  backs up first; uninstalling the tool never removes VHosts,
  certificates or the logrotate rule
- All CLI output and documentation are English-only

## Tests and CI

GitHub Actions checks Bash syntax, unit tests, isolated integration tests,
ShellCheck and the code-structure guard. Run locally:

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
sudo bash tests/integration/test_certbot_renewal.sh
sudo bash tests/integration/test_install.sh
sudo bash tests/integration/test_release_install.sh
python3 scripts/guard.py .
shellcheck --severity=warning bin/nginx-vhost-generator bootstrap/*.sh scripts/*.sh src/core/*.sh src/modules/*.sh tests/unit/*.sh tests/integration/*.sh install.sh update.sh migrate.sh uninstall.sh
```

## Development and releases

- Work directly on `main` (no branches, no pull requests unless requested).
- Versioning is Semantic Versioning; the version lives in `VERSION`
  (`0.4.0`, first stable release candidate) and `APP_VERSION` is read from it.
- Changes are documented in `CHANGELOG.md` (Keep a Changelog format).
- Never commit, push, tag or publish without explicit approval.
- Stable releases are tag-driven (`vX.Y.Z` matching `VERSION` and
  `CHANGELOG.md`); `scripts/build-release.sh` builds the reproducible
  runtime-allowlist tarball plus `SHA256SUMS`, and
  `.github/workflows/release.yml` publishes it after the full test
  suite. A push to `main` never releases or deploys. See
  [docs/RELEASING.md](docs/RELEASING.md), including the manual
  fallback while GitHub Actions jobs are blocked.
- Architecture notes live in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Documentation

- [Options reference](docs/OPTIONS.md) — every flag, defaults, examples
- [User guide](docs/USER-GUIDE.md) — install, channels, adopt/migrate, troubleshooting

- [Architecture](docs/ARCHITECTURE.md)
- [Certbot integration](docs/certbot-integration.md)
- [TLS activation](docs/tls-activation.md)
- [Releasing](docs/RELEASING.md) — stable release contract, checklist and manual fallback
- [Live test checklist](docs/LIVE-TEST.md) — first real `nginx -t` on node1 (needs the maintainer's separate go-ahead in daylight, one SSH session)
- [Changelog](CHANGELOG.md)

## License

MIT — see [LICENSE](LICENSE). Confirmed 2026-12-10; it matches
his other tools (docker-watchdog, ntfy-send). It was not present in
the repository before this rework.
