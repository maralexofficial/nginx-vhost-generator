# Options reference

Every VHost option is independently toggleable, recorded in its own
`# NVM ...:` marker in the generated config, preserved by
`--regenerate` and `--enable-ssl`, detected and kept by `--adopt`
(the same flags override or clear it), prompted for in `--wizard`,
listed by `--show`, and available in the non-interactive one-liner.
Defaults need no marker.

Changing options on a managed VHost uses the same flags on
`--regenerate DOMAIN`: unspecified options keep their marker value,
a given flag replaces it (including back to the default, e.g.
`--www-mode none`, `--max-body-size 0`, `--websockets`,
`--no-index`), and a repeatable list (`--header`, `--allow`,
`--local-path`, `--exact-location`, `--error-page`) replaces the
stored list as soon as one value is given — clear it with
`--no-headers`/`--no-allow`/`--no-local-paths`/
`--no-exact-locations`/`--no-error-pages`. Diff, confirmation,
backup, `nginx -t` and rollback work as for a plain regenerate.
`--regenerate --all` takes no option flags (no mass changes);
type, layout, upstream and SSL stay structural (own commands or
delete + create).

```bash
sudo nginx-vhost-generator --regenerate app.example.com --no-access-log --proxy-cache off
sudo nginx-vhost-generator --regenerate app.example.com --error-page '502 503 504 /maintenance.html' --yes
```

## Commands

| Command | Purpose |
|---|---|
| `--wizard` | Interactive creation (prompts on the terminal) |
| `--create DOMAIN TYPE [EXTRA] [options]` | Create a VHost |
| `--enable DOMAIN` / `--disable DOMAIN` | Enable/disable (symlink) |
| `--list` / `--show DOMAIN` | List/inspect VHosts (read-only) |
| `--list-stubs` | List builtin + custom stub types (invalid custom stubs with their error; exit non-zero) |
| `--adopt DOMAIN [TYPE [EXTRA]] [options]` | Take over a hand-written VHost |
| `--regenerate DOMAIN [options]` / `--regenerate --all` | Re-render from stubs + markers; option flags change one managed VHost |
| `--delete DOMAIN` | Delete with backup (soft, restorable) |
| `--request-certificate DOMAIN METHOD EMAIL [--wildcard]` | Certbot `certonly` |
| `--enable-ssl DOMAIN` | Render the HTTPS block from the stub |
| `--check-renewal` | `certbot renew --dry-run --no-random-sleep-on-renew` |
| `--ensure-logrotate [--logrotate-compress on\|off]` | Install/refresh the logrotate rule, optionally set compression |
| `--logrotate-compress on\|off` | Set persisted logrotate compression and refresh the rule |

Types: `static`, `php`, `laravel` (root `htmldocs/public`), `proxy`,
`node` (EXTRA = upstream `host:port`), `redirect` (EXTRA = target URL).
php/laravel EXTRA is the PHP-FPM socket. Custom stub types (below)
work everywhere a builtin type does.

## Custom stub types

Drop your own type into the configuration directory — updates never
overwrite it, because it does not live in the program tree:

```text
/etc/nginx-vhost-generator/stubs/<name>.http.stub      (required)
/etc/nginx-vhost-generator/stubs/<name>.https.stub     (required)
/etc/nginx-vhost-generator/stubs/locations/<name>.stub (optional)
```

Without a location fragment, the based-on builtin `location /`
fragment is used. The HTTP stub starts with a metadata header (the
HTTPS stub may repeat it identically or omit it):

```nginx
# NVM stub: myapp
# NVM description: My application proxy
# NVM extra: upstream
# NVM based-on: proxy
server {
    listen 80;
    server_name @@DOMAIN@@;
    root @@WEB_ROOT@@;
    access_log @@ACCESS_LOG@@;
    error_log @@ERROR_LOG@@;
    location ^~ /.well-known/acme-challenge/ {
        root @@ACME_WEBROOT@@;
        default_type text/plain;
        try_files $uri =404;
    }
@@MAIN_LOCATION@@
}
```

- `based-on` (a builtin type) selects every generic behaviour: site
  layout, document root, which options apply (proxy options only for
  based-on `proxy`/`node`, `--index`/`--root-return` only for
  based-on `static`/`php`/`laravel`), wizard prompts and adopt
  detection. All options in this reference work for custom types
  exactly as for their based-on builtin.
- `extra` is the positional argument of `--create`/`--adopt` and
  must match based-on: `static`→`none`, `php`/`laravel`→`socket`
  (PHP-FPM socket), `proxy`/`node`→`upstream` (`host:port`),
  `redirect`→`redirect` (target URL). `extra: none` refuses an
  EXTRA argument.
- Names must match `^[a-z][a-z0-9-]*$` (max 32 chars) and must not
  collide with a builtin type. Symlinks, a symlinked stubs
  directory and path traversal are refused.
- Placeholders are allowlisted at load: `@@DOMAIN@@`, `@@WEB_ROOT@@`,
  `@@ACCESS_LOG@@`, `@@ERROR_LOG@@`, `@@ACME_WEBROOT@@`,
  `@@PHP_FPM_SOCKET@@`, `@@UPSTREAM@@`, `@@REDIRECT_TARGET@@` anywhere;
  `@@MAIN_LOCATION@@` only in the HTTP/HTTPS stubs (required there,
  together with domain/root/log/ACME placeholders);
  `@@SSL_CERTIFICATE@@`/`@@SSL_CERTIFICATE_KEY@@` only in the HTTPS
  stub (required there, with `listen 443 ssl;`). Internal option
  placeholders are not available — generic options are applied by
  the renderer. Stub content is never executed.
- The generated config records `# NVM type: <name>`, so
  `--regenerate`, `--enable-ssl`, `--show` and `--delete` keep using
  the custom stub. If the stub is later removed or broken,
  regenerate/enable-ssl fail with the stub error; show/delete still
  work from the config itself.
- `--list-stubs` lists builtin and custom types; invalid custom
  stubs are listed with their error and the command exits non-zero.
  The wizard and the dashboard list valid custom types dynamically
  and warn about invalid ones.
- The installer creates `stubs/` + `stubs/locations/` (mode `0700`);
  updates only ensure the directories exist and never touch their
  content. `NVM_STUBS_DIR` overrides the directory,
  `NVM_CONFIG_DIR` relocates the configuration tree.

```bash
sudo nginx-vhost-generator --list-stubs
sudo nginx-vhost-generator --create app.example.com myapp 127.0.0.1:9000 \
  --no-access-log --local-path /healthz --enable --yes
sudo nginx-vhost-generator --adopt old.example.com myapp --yes
```

## Log rotation

The managed rule `/etc/logrotate.d/nginx-vhosts` rotates
`<web root>/*/logs/*.log` daily, keeps 14 rotations and always renders
`missingok`, `notifempty`, `sharedscripts`,
`create 0640 <web owner> <web group>` and a `postrotate` nginx rotate.

`--logrotate-compress on|off` is a global setting (not per VHost),
default **on**: the rule renders `compress` + `delaycompress` (the
newest rotation stays plain until the next cycle). `off` renders
explicit `nocompress`, so a global `compress` in `logrotate.conf`
cannot silently re-enable it. The choice is persisted as data in
`/etc/nginx-vhost-generator/logrotate.conf`
(`logrotate_compress=on|off`, mode `0600`, never sourced; invalid
content fails closed) and is respected by `--ensure-logrotate`,
install/update/migrate and the best-effort ensure on `--create`.
The wizard prompts for it (default: current setting), the
`--create` one-liner accepts it, and `--show` lists it.

```bash
sudo nginx-vhost-generator --ensure-logrotate --logrotate-compress off
sudo nginx-vhost-generator --logrotate-compress on
```

## Layout options

| Option | Default | Meaning |
|---|---|---|
| `--layout subdomain\|domain` | `domain` | Explicit layout: `domain` = own `<webroot>/<domain_underscored>/` (a subdomain laid out like its own domain); `subdomain` = nested under the parent derived by stripping the first label, at `<webroot>/<parent>/subdomains/<label>/{files,htmldocs,logs}`. There is no separate parent option |

Examples:

```bash
sudo nginx-vhost-generator --create example.com static --layout domain
sudo nginx-vhost-generator --create cms.example.com laravel --layout subdomain
sudo nginx-vhost-generator --create cms.dev.example.com laravel --layout subdomain
# -> nested under dev.example.com: /var/www/dev_example_com/subdomains/cms/
```
| `--enable` / `--no-enable` | enable | Enable after creation |
| `--ssl --email E [--method http\|cloudflare]` | off | Request certificate and enable SSL |
| `--yes` | prompt | Non-interactive confirmation |

## Logging and proxy security options (proxy/node where noted)

| Option | Default | Meaning |
|---|---|---|
| `--no-access-log` / `--access-log` | on | `access_log off;` (no request URLs in logs) |
| `--no-error-log` / `--error-log` | on | `error_log off;` |
| `--forwarded-for append\|overwrite` | append | Overwrite sets X-Forwarded-For to the client address (unspoofable rate-limit key) |
| `--local-path /path` (repeatable) | none | Exact location answering loopback only (e.g. `/healthz`); `--no-local-paths` clears |
| `--allow 'METHOD =/path'` / `'METHOD /prefix/'` (repeatable) | none | Only these routes proxy; `location /` returns 404; `--no-allow` clears |
| `--no-intercept-errors` / `--intercept-errors` | on | Off lets upstream JSON errors reach the client unchanged |
| `--proxy-cache on|off` | on | Off renders `proxy_cache off;` |
| `--max-body-size SIZE` | `0` (unlimited) | `client_max_body_size`, e.g. `16k`, `10m` |
| `--proxy-timeout SEC` | 3600 | connect/send/read timeouts, 1–86400 |
| `--websockets` / `--no-websockets` | yes | Upgrade headers on/off |

## Server options (all types)

| Option | Default | Meaning |
|---|---|---|
| `--www-mode none\|alias\|to-www\|to-apex` | none | Alias serves both names; to-www/to-apex 301-redirect the non-canonical name |
| `--index 'a b'` / `--no-index` | stub index | Space-separated index files; `--no-index` restores the stub index |
| `--root-return CODE` / `--no-root-return` | serving | `location /` returns CODE (e.g. autoconfig root 404) |
| `--autoindex` / `--no-autoindex` | off | Directory listing |
| `--header 'Name: value'` (repeatable) | none | `add_header Name "value" always;` (CORS, security headers); `--no-headers` clears |
| `--charset NAME` | none | `charset NAME;` (`off` renders none) |
| `--exact-location '/path mime/type'` (repeatable) | none | Exact location with `default_type`; `--no-exact-locations` clears |
| `--deny-sensitive` / `--no-deny-sensitive` | off | Deny `.env/.ini/.log/.sql/.sqlite/.bak/.conf/.dist` |
| `--deny-hidden` / `--no-deny-hidden` | stub default | Deny dotfiles except `/.well-known` |
| `--server-tokens` / `--no-server-tokens` | on | Off hides the nginx version |

## Error pages

| Option | Default | Meaning |
|---|---|---|
| `--error-page 'CODE [CODE...] /path'` (repeatable) | none | Custom error page keeping the original status, e.g. `'502 503 504 /maintenance.html'`; the `=/path` form (also `= /path`) instead takes the status from the page itself. An `internal;` exact location is generated; `--no-error-pages` clears |
| `--error-root PATH` | site root | Directory holding the error-page files (e.g. `/opt/myapp`); `--no-error-root` clears |
| `--error-snippet on\|off` | on | Include `/etc/nginx/snippets/global-error-location.conf` in the HTTPS block; `--no-error-snippet` = off |

The global snippet is one operator's convention, not a requirement:
turn it off if your hosts have no such snippet, and give each VHost
its own pages with `--error-page`/`--error-root`. A maintenance page
for backend outages is just an error page for 502/503/504:

```bash
sudo nginx-vhost-generator --create app.example.com proxy 127.0.0.1:3001 \
  --error-page '502 503 504 /maintenance.html' --error-root /opt/myapp \
  --enable --ssl --email admin@example.com --method http --yes
```

`--adopt` detects existing `error_page` directives (plain, `=/path`
and `= /path` forms, kept distinct) plus their internal location
and root, and keeps them; the same flags override
or clear (`--no-error-pages`, `--no-error-root`, `--error-snippet on`).

## Examples

Hardened auth/API proxy (no logs with codes, allowlist, local health):

```bash
sudo nginx-vhost-generator --create auth.example.com proxy 127.0.0.1:8787 \
  --no-access-log --no-error-log --forwarded-for overwrite --no-websockets \
  --no-intercept-errors \
  --allow 'GET =/oauth/callback' --allow 'POST =/oauth/token' \
  --allow 'GET /updates/' --local-path /healthz \
  --max-body-size 16k --proxy-timeout 60s \
  --enable --ssl --email admin@example.com --method http --yes
```

Static site with www alias, CORS and security headers:

```bash
sudo nginx-vhost-generator --create example.com static --www-mode alias \
  --header 'Access-Control-Allow-Origin: *' \
  --header 'X-Frame-Options: SAMEORIGIN' --charset utf-8 --yes
```

See [USER-GUIDE.md](USER-GUIDE.md) for installation, bootstrap
channels, adoption/migration and troubleshooting, and
[ARCHITECTURE.md](ARCHITECTURE.md) for design decisions.

## Environment variables

Operator overrides, validated like CLI input (absolute safe paths,
plain owner/group names); invalid values are refused at startup:

| Variable | Default | Meaning |
| --- | --- | --- |
| `WEB_ROOT_BASE` | `/var/www` | Web root base for site directories |
| `NGINX_SITES_AVAILABLE` / `NGINX_SITES_ENABLED` | `/etc/nginx/sites-available` / `-enabled` | VHost config directories |
| `WEB_OWNER` / `WEB_GROUP` | `www-data` | Owner/group for logs and logrotate `create` |
| `PHP_FPM_SOCKET` | `/run/php/php8.4-fpm.sock` | Default PHP-FPM socket |
| `CERTBOT_WEBROOT` | `<web root>/letsencrypt` | HTTP-01 webroot override |
| `LOGROTATE_CONFIG` | `/etc/logrotate.d/nginx-vhosts` | Managed logrotate rule path |
| `BACKUP_ROOT` | `/var/backups/nginx-vhost-generator` | Backup root |
| `NVM_CONFIG_DIR` | `/etc/nginx-vhost-generator` | Configuration tree (custom stubs, logrotate settings) |
| `NVM_STUBS_DIR` | `<config dir>/stubs` | Custom stub directory |
| `NVM_LOGROTATE_SETTINGS` | `<config dir>/logrotate.conf` | Persisted logrotate setting |
| `NVM_LOCK_FILE` / `NVM_LOCK_TIMEOUT` | `/run/lock/nginx-vhost-generator.lock` / `30` | Global operation lock |
| `CERTBOT_ENV_FILE` | `<config dir>/.env` | Cloudflare token file (parsed as data, 0600) |
| `NVM_AUTO_INSTALL_DEPS` | unset | `true` installs hard/optional dependencies without asking |
