# User guide

Nginx VHost Manager generates every VHost from user-editable stub
templates. Only placeholders are replaced; nginx `$variables` pass
through byte-identical. Edit the stubs under `src/templates/` (or the
installed copies) to change the house style for all future VHosts.

## Requirements

- Debian/Ubuntu with nginx >= 1.25.1 (`http2 on;` syntax).
- nginx and logrotate are hard requirements: the installer installs
  them via apt after confirmation (or `NVM_AUTO_INSTALL_DEPS=true`),
  otherwise it aborts before the first write.
- Certbot is optional and only ever fetches certificates
  (`certbot certonly`); it never edits nginx configuration. Only this
  tool edits VHost configs. There is no `certbot --nginx` anywhere.

## Installation and bootstrap channels

`bootstrap.sh` is the single online entry point
(`bash bootstrap.sh install|update|migrate|uninstall`):

- **Stable (default):** downloads the latest tagged GitHub release,
  verifies the downloaded tarball against `SHA256SUMS` before
  extracting it, fail-closed. (A bootstrap piped from the network
  cannot verify itself; download and inspect it first if that
  matters.) No release
  means no install — never a silent fallback to `main`.
- **`--version vX.Y.Z`:** pin or roll back to an exact release.
- **`--channel dev`:** explicit opt-in with a warning. Dev runs inside
  a local git clone and pulls it fast-forward through its `origin`
  (SSH alias / deploy key), so private repositories work without an
  unauthenticated archive download. Without a clone it fails closed
  with clone instructions. The install marker records the commit, so
  a same-version dev update with a new commit is a real update.
- `install.sh`/`update.sh`/`migrate.sh` are local-tree-only and refuse
  when piped alone, pointing to the bootstrap. `uninstall` is
  local-only too: it runs the installed `bash uninstall.sh`, removes
  only the program tree and its own CLI links (foreign files at a
  CLI path stay untouched), and never removes VHosts, certificates
  or the logrotate rule; `--purge` also removes the configuration
  directory. Install, migrate and update verify with `nginx -t`
  plus the installed CLI; a failed update restores its backup.

Canonical paths: program `/opt/nginx-vhost-generator`, CLI
`/usr/local/bin/nginx-vhost-generator`, config
`/etc/nginx-vhost-generator` (custom stubs in
`/etc/nginx-vhost-generator/stubs/`), VHosts
`/etc/nginx/sites-available/<domain>.conf` (+ `sites-enabled`
symlink), sites `/var/www/<domain_underscored>/{files,htmldocs,logs}`
(proxy-only: `logs/` only), nested subdomains under
`/var/www/<parent>/subdomains/<label>/`, certificates
`/etc/letsencrypt/live/<domain>/`, shared ACME webroot
`/var/www/letsencrypt/`, logrotate rule
`/etc/logrotate.d/nginx-vhosts`, logrotate settings
`/etc/nginx-vhost-generator/logrotate.conf`, backups
`/var/backups/nginx-vhost-generator/`.

## Creating VHosts

Wizard (prompts on the terminal, summary before writing) or the
full-parameter one-liner — every wizard field has a CLI equivalent:

```bash
sudo nginx-vhost-generator --wizard
sudo nginx-vhost-generator --create app.example.com proxy 127.0.0.1:9000 \
  --websockets --enable --ssl --email admin@example.com --method http --yes
```

Layout is an explicit choice (`--layout`, asked in the wizard):
`domain` (default) gives every name its own directory, so
`example.domain.de` can be laid out exactly like `domain.de`
(`/var/www/example_domain_de/htmldocs`); `subdomain` nests it under
the parent derived by stripping the first label
(`/var/www/domain_de/subdomains/example/htmldocs`):

```bash
sudo nginx-vhost-generator --create example.domain.de static --layout domain
sudo nginx-vhost-generator --create example.domain.de static --layout subdomain
```

Rotated logs are compressed by default (`compress` +
`delaycompress`, plus `missingok`/`notifempty`/`sharedscripts`).
Turn it off globally — persisted in
`/etc/nginx-vhost-generator/logrotate.conf` and respected by every
later ensure/update — with:

```bash
sudo nginx-vhost-generator --ensure-logrotate --logrotate-compress off
```

Types: `static`, `php`, `laravel` (document root `htmldocs/public`),
`proxy`, `node` (upstream `host:port`), `redirect` (target URL, path
preserved). All options are listed in [OPTIONS.md](OPTIONS.md).

## Custom stub types

Your own VHost type is two files in the configuration directory
(created by the installer, never overwritten by updates), plus an
optional location fragment:

```text
/etc/nginx-vhost-generator/stubs/myapp.http.stub
/etc/nginx-vhost-generator/stubs/myapp.https.stub
/etc/nginx-vhost-generator/stubs/locations/myapp.stub   (optional)
```

The HTTP stub carries a metadata header; `based-on` picks the
builtin type whose layout, document root, options and wizard
prompts the custom type follows, and `extra` is the positional
argument (`none|upstream|socket|redirect`, matching based-on):

```nginx
# NVM stub: myapp
# NVM description: My application proxy
# NVM extra: upstream
# NVM based-on: proxy
```

Copy a builtin stub from `/opt/nginx-vhost-generator/src/templates/`
as the starting point, adjust it, then check and use it:

```bash
sudo nginx-vhost-generator --list-stubs
sudo nginx-vhost-generator --create app.example.com myapp 127.0.0.1:9000 --yes
```

`--list-stubs` shows builtin and custom types and reports invalid
custom stubs with their error (bad name, builtin collision, symlink,
missing HTTPS stub, metadata or placeholder violations — only the
documented placeholders are allowed). Custom types work with
`--create`, the wizard (listed dynamically), `--adopt DOMAIN myapp`,
`--regenerate`, `--enable-ssl`, `--show` and `--delete`; the config
marker keeps the custom name (`# NVM type: myapp`). Full rules and a
complete example: [OPTIONS.md](OPTIONS.md#custom-stub-types).

## TLS

`--ssl` (or `--request-certificate` + `--enable-ssl`) requests the
certificate via Certbot HTTP-01 webroot or Cloudflare DNS-01
(wildcards supported), then renders the HTTPS block from the stub:
TLS 1.2/1.3, HTTP/2, HTTP 301 to HTTPS, ACME challenge location
preserved, no HSTS by default (add it via `--header` if wanted).
`--check-renewal` runs `certbot renew --dry-run
--no-random-sleep-on-renew` (without the flag Certbot sleeps a random
delay of up to ~8 minutes per certificate and looks hung).

## Adopting and migrating existing VHosts

`--adopt DOMAIN [TYPE [EXTRA]]` takes over a hand-written VHost:
backup first, align the site directory to the underscored standard,
detect type and every representable option (www mode, headers,
charset, index, exact locations, error pages + internal root,
proxy hardening, …), re-render from the stub, show the diff, replace
only after confirmation, `nginx -t` before reload, rollback on any
failure. Directives the stubs cannot represent are refused unless
`--force` is given; multi-VHost files (foreign `server_name`) are
always refused — split them first. Ownership of existing content is
preserved (no recursive `chown -R`); generated Laravel
`bootstrap/cache` files are cleared after a move.

Migration recipe: full backup (`/etc/nginx`, `/etc/letsencrypt`,
`/var/www`), baseline curl checks for every host, adopt one by one,
compare status/redirects/headers after each, roll back on mismatch.

`--regenerate` re-renders a managed VHost from stubs + markers
(no-op when unchanged). The same option flags as `--create`/`--adopt`
change options on one managed VHost, e.g.
`sudo nginx-vhost-generator --regenerate app.example.com --no-access-log --proxy-cache off`;
unspecified options keep their marker value, repeatable lists
replace the stored list, and `--regenerate --all` takes no option
flags. `--delete` removes config and site directory
with a backup, `--list`/`--show` inspect without root.

## Security options in one place

For auth/API proxies: `--no-access-log`/`--no-error-log` keep
secrets in URLs out of logs, `--forwarded-for overwrite` makes the
client IP unspoofable, `--allow` restricts routes/methods,
`--local-path` keeps health endpoints loopback-only,
`--no-intercept-errors` preserves upstream JSON errors,
`--max-body-size`/`--proxy-timeout` bound abuse, `--error-page`
serves a maintenance page on backend outage. Full table and a
complete example: [OPTIONS.md](OPTIONS.md).

## Troubleshooting

- **Dev download 404:** the repository is private; use a local clone
  with a deploy key and `--channel dev` inside it.
- **Update says "already up to date" on dev:** fixed — the marker
  records the commit; a new commit updates even at the same version.
- **Certbot renewal seems to hang:** random sleep per certificate;
  `--check-renewal` already passes `--no-random-sleep-on-renew`.
- **Adopt refuses directives:** they are not representable yet; read
  the diff, use the matching option, or `--force` to drop them.
- **Custom stub not listed / invalid:** run `--list-stubs`; it names
  the exact problem (name, metadata header, missing HTTPS stub,
  symlink, disallowed placeholder). Fix the file in
  `/etc/nginx-vhost-generator/stubs/` — no restart needed, stubs are
  read on every run.
- **500 after adopting a Laravel app:** check ownership/permissions
  of `storage/` and clear `bootstrap/cache` (adopt does both
  conservatively); confirm the root points at `htmldocs/public`.
- **First curl after reload hits the old worker:** retry once.

Design background: [ARCHITECTURE.md](ARCHITECTURE.md);
certificates: [certbot-integration.md](certbot-integration.md),
[tls-activation.md](tls-activation.md); live acceptance:
[LIVE-TEST.md](LIVE-TEST.md); releasing: [RELEASING.md](RELEASING.md).
