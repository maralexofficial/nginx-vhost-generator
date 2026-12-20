# Nginx VHost Manager

A modular, English-only Bash CLI for managing Nginx virtual hosts on
Debian 13. VHosts are generated from user-editable stub templates: the
generator only replaces placeholders such as the domain, so every user
can adapt the generated VHosts to their own needs before generating.

[![CI](https://github.com/maralexofficial/nginx-vhost-generator/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/maralexofficial/nginx-vhost-generator/actions/workflows/ci.yml)

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Canonical paths](#canonical-paths)
- [Configuration](#configuration)
- [Documentation](#documentation)
- [Development and releases](#development-and-releases)
- [License](#license)

## Features

- Stub-based generation: one editable stub per VHost type
  (`static`, `php`, `laravel`, `proxy`, `node`, `redirect`) and
  protocol block, plus operator-defined custom stub types from
  `/etc/nginx-vhost-generator/stubs/` (`--list-stubs`).
- Per-VHost directories `/var/www/<domain_underscored>/` with
  `htmldocs/`, `logs/`, `files/` (proxy-only: `logs/` only; nested
  subdomains via `--parent`).
- HTTPS from the stub (TLS 1.2/1.3, HTTP/2, ACME HTTP-01 location),
  atomic config writes, `nginx -t` before every reload, rollback on
  failure, a global operation lock.
- Certificates via Certbot HTTP-01 or Cloudflare DNS-01 (wildcard
  included). Certbot only fetches certificates (`certonly`); it never
  edits Nginx configuration — only this tool does.
- Toggleable, marker-persisted options (logs, forwarded-for,
  websockets, allow/local paths, www mode, headers, error pages,
  proxy cache, logrotate compression, and more), preserved by
  `--regenerate`/`--enable-ssl` and detected by `--adopt`.
- `--adopt` takes over hand-written VHosts with backup, diff and
  explicit confirmation; unrepresentable directives are refused
  unless `--force` is given.
- Installer/updater/migrator/uninstaller with stable-by-default
  release channel, SHA256 verification and fail-closed behaviour;
  following `main` requires the explicit `--channel dev`.

Details: [docs/USER-GUIDE.md](docs/USER-GUIDE.md) and
[docs/OPTIONS.md](docs/OPTIONS.md).

## Requirements

- Debian 13 with Bash; root for install and VHost operations.
- nginx and logrotate are hard requirements, checked before the
  first write; missing ones are installed from APT only after an
  explicit yes (`NVM_AUTO_INSTALL_DEPS=true` for automation).
- certbot is optional and likewise never installed silently.

## Installation

Latest stable GitHub Release (SHA256-verified, fail-closed; no
fallback to `main`):

```bash
curl -fsSL https://raw.githubusercontent.com/maralexofficial/nginx-vhost-generator/main/bootstrap.sh | sudo bash -s -- install
```

Pin a release with `--version vX.Y.Z`. The dev channel runs inside a
local git clone and pulls through its origin (deploy key / SSH
alias); without a clone it fails closed:

```bash
git clone git@github.com:maralexofficial/nginx-vhost-generator.git
cd nginx-vhost-generator
sudo bash bootstrap.sh install --channel dev
sudo bash bootstrap.sh update --channel dev
```

`bootstrap.sh` is the single online entry point
(`install|update|migrate|uninstall`); `install.sh`, `update.sh`,
`migrate.sh` and `uninstall.sh` are local-tree-only and refuse to run piped alone.
Full walkthrough: [docs/USER-GUIDE.md](docs/USER-GUIDE.md).

## Canonical paths

| Path | Purpose |
|---|---|
| `/opt/nginx-vhost-generator` | Program files |
| `/usr/local/bin/nginx-vhost-generator` | CLI symlink |
| `/etc/nginx-vhost-generator/` | Configuration (`.env`, custom stubs) |
| `/var/www/<domain_underscored>/` | Per-VHost `htmldocs/`, `logs/`, `files/` |
| `/etc/nginx/sites-available/<domain>.conf` | Generated VHost configuration |
| `/etc/nginx/sites-enabled/<domain>.conf` | Enable symlink |
| `/etc/letsencrypt/live/<domain>/` | Certbot certificate files |

## Configuration

Configuration lives in `/etc/nginx-vhost-generator/.env`, parsed as
data and never sourced; secrets stay `0600` and out of logs. Every
option and environment variable is documented in
[docs/OPTIONS.md](docs/OPTIONS.md). Edit the stubs under
`/opt/nginx-vhost-generator/src/templates/` to match your own VHost
standard before generating; updates preserve edited stubs as
`<name>.stub.new`.

## Documentation

- [docs/USER-GUIDE.md](docs/USER-GUIDE.md) — installation, channels,
  adopt/migrate, custom stubs, troubleshooting.
- [docs/OPTIONS.md](docs/OPTIONS.md) — every flag, default and
  environment variable.
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — architecture,
  security model, decisions, testing.
- [docs/RELEASING.md](docs/RELEASING.md) — release contract.
- [docs/certbot-integration.md](docs/certbot-integration.md),
  [docs/tls-activation.md](docs/tls-activation.md) — TLS details.
- [CHANGELOG.md](CHANGELOG.md) — notable changes.

## Development and releases

```bash
python3 scripts/guard.py .
bash tests/unit/test_stubs.sh
```

Guard thresholds are warn 250 / fail 400 lines; installer entry
points are allowlisted with reason and expiry. Production runs only
tagged, version-checked releases; see
[docs/RELEASING.md](docs/RELEASING.md).

## License

MIT — see [LICENSE](LICENSE).
