# Certbot integration

## The certificate rule

**Certbot only fetches certificates. It never edits Nginx configuration —
only this tool renders and edits VHost configurations.**

- Certificate requests always run as `certbot certonly` (webroot HTTP-01
  or Cloudflare DNS-01). The manager refuses to invoke Certbot any other
  way; a runtime guard (`certbot_assert_allowed_args` in
  `src/modules/certbot/certbot-issue.sh`) aborts anything that is not a
  `certonly` command — including `certonly --nginx` and any
  `--installer`/`--authenticator nginx|apache` mode, since the nginx
  authenticator temporarily rewrites VHost configs.
- The only other Certbot invocation the tool makes is the read-only
  renewal diagnosis `--check-renewal`, which runs exactly
  `certbot renew --dry-run --no-random-sleep-on-renew` and nothing
  else. It never performs a real
  renewal and never touches Nginx configuration. The guard allows
  exactly that two-word argument list and refuses `renew` with any
  extra argument.
- **Never run `certbot --nginx`** (or any Certbot installer/authenticator
  mode that writes into Nginx configuration) on a host managed by this
  tool. Certbot's nginx plugin rewrites VHost configs, duplicates
  redirects and appends certificate lines with `# managed by Certbot`
  comments — exactly the damage this tool's stub system exists to prevent
  (see the 2026-12-08 incident on node1).
- A configuration containing `# managed by Certbot` markers is refused
  unchanged by `--enable-ssl`. Remove the Certbot-managed lines (or
  recreate the VHost) and run `--enable-ssl` again.
- The rule is guarded by `tests/unit/test_certbot_rule.sh`: a static scan
  of the shipped code for config-editing Certbot invocations plus a
  runtime assertion that the issued command starts with `certonly`, and
  that the guard allows exactly that renewal diagnosis and refuses every
  other `renew` form and any `--nginx`/`--apache` installer mode.

The manager checks Certbot availability at startup. During an interactive dashboard launch on Debian 13, a root user can opt into installation through APT.

## HTTP-01

HTTP-01 uses Certbot's webroot authenticator. The domain must resolve to this server, inbound TCP port 80 must be reachable, and the managed VHost must exist and be enabled. Generated templates explicitly allow `/.well-known/acme-challenge/`; the challenge location serves from the webroot below.

The webroot defaults to the shared directory `/var/www/letsencrypt/`
(node1 standard: one directory answers the challenge for every domain).
It is created automatically (best effort) when a VHost is created or a
certificate is requested with the default. Set the `CERTBOT_WEBROOT`
environment variable to override it for one invocation; the override
wins over the default. There is no config-file value for the webroot:
the manager reads no general config file (only the Cloudflare token
file), so the environment override is the only override.

Existing VHosts never silently change webroot: `--adopt` and
`--regenerate` keep the webroot read from the existing config, so a
VHost created before this default still serves challenges from its
document root until its config is edited. Only newly created VHosts get
the shared default.

## DNS-01 with Cloudflare

DNS-01 uses the Debian package `python3-certbot-dns-cloudflare`. The API token should have only `Zone:DNS:Edit` permissions and be scoped to the zones you manage. Do not use the Global API Key.

Copy `.env.example` to `/etc/nginx-vhost-generator/.env` and set `CLOUDFLARE_API_TOKEN`. The file must be root-owned with mode `0600`; its directory is root-owned with mode `0700`. The manager parses only the documented key and never sources the file as shell code. The token is not printed or passed as a command-line argument. A Certbot credentials file is generated with mode `0600`.

DNS-01 supports wildcard certificates. The wildcard option requests both the apex and `*.<domain>` names.

## Commands

```bash
sudo bash bin/nginx-vhost-generator --request-certificate example.com http admin@example.com
sudo bash bin/nginx-vhost-generator --request-certificate example.com cloudflare admin@example.com
sudo bash bin/nginx-vhost-generator --request-certificate example.com cloudflare admin@example.com --wildcard
sudo bash bin/nginx-vhost-generator --check-renewal
```

HTTP-01 requires an enabled VHost. DNS-01 does not require an enabled web server or open port 80. The request operation only obtains certificates; it does not install TLS directives or configure redirects. Those belong to `--enable-ssl`.

## Suffixed certificate directories (`-0001`)

Certbot creates a suffixed directory (`<domain>-0001`, `-0002`, ...)
when the requested certificate name is already taken. `--enable-ssl`
(and `--show`) recognise those: the exact
`/etc/letsencrypt/live/<domain>/` directory is preferred when it holds
a usable certificate; otherwise the highest-numbered suffixed
directory with usable files is used, and the rendered
`ssl_certificate` lines point at the directory actually found.

## Renewal diagnosis (`--check-renewal`)

```bash
sudo bash bin/nginx-vhost-generator --check-renewal
```

Runs `certbot renew --dry-run --no-random-sleep-on-renew` — a
simulation only, never a real
renewal — and reports one line per certificate (`OK: <name>` or
`FAIL: <name>`) plus a summary. On failure it also prints Certbot's
output so the cause is visible. It never touches Nginx configuration.
The manager never deletes existing certificates. Certbot remains responsible for certificate storage and renewal configuration. Renewal reuses the authenticator stored at issuance (webroot or DNS-01) and never touches Nginx configuration — there is no installer involved, so `certbot renew` cannot rewrite a VHost.
