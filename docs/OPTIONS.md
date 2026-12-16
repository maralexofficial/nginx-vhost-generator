# Options reference

Every VHost option is independently toggleable, recorded in its own
`# NVM ...:` marker in the generated config, preserved by
`--regenerate` and `--enable-ssl`, detected and kept by `--adopt`
(the same flags override or clear it), prompted for in `--wizard`,
listed by `--show`, and available in the non-interactive one-liner.
Defaults need no marker.

## Commands

| Command | Purpose |
|---|---|
| `--wizard` | Interactive creation (prompts on the terminal) |
| `--create DOMAIN TYPE [EXTRA] [options]` | Create a VHost |
| `--enable DOMAIN` / `--disable DOMAIN` | Enable/disable (symlink) |
| `--list` / `--show DOMAIN` | List/inspect VHosts (read-only) |
| `--adopt DOMAIN [TYPE [EXTRA]] [options]` | Take over a hand-written VHost |
| `--regenerate [DOMAIN\|--all]` | Re-render from stubs + markers |
| `--delete DOMAIN` | Delete with backup (soft, restorable) |
| `--request-certificate DOMAIN METHOD EMAIL [--wildcard]` | Certbot `certonly` |
| `--enable-ssl DOMAIN` | Render the HTTPS block from the stub |
| `--check-renewal` | `certbot renew --dry-run --no-random-sleep-on-renew` |
| `--ensure-logrotate` | Install/refresh the logrotate rule |

Types: `static`, `php`, `laravel` (root `htmldocs/public`), `proxy`,
`node` (EXTRA = upstream `host:port`), `redirect` (EXTRA = target URL).
php/laravel EXTRA is the PHP-FPM socket.

## Layout options

| Option | Default | Meaning |
|---|---|---|
| `--parent PARENT` | standard layout | Nest under `<webroot>/<parent>/subdomains/<label>/{files,htmldocs,logs}` |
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
| `--index 'a b'` | stub index | Space-separated index files |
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
| `--error-page 'CODE [CODE...] =/path'` (repeatable) | none | Custom error page, e.g. `'502 503 504 =/maintenance.html'`; an `internal;` exact location is generated; `--no-error-pages` clears |
| `--error-root PATH` | site root | Directory holding the error-page files (e.g. `/opt/myapp`); `--no-error-root` clears |
| `--error-snippet on\|off` | on | Include `/etc/nginx/snippets/global-error-location.conf` in the HTTPS block; `--no-error-snippet` = off |

The global snippet is one operator's convention, not a requirement:
turn it off if your hosts have no such snippet, and give each VHost
its own pages with `--error-page`/`--error-root`. A maintenance page
for backend outages is just an error page for 502/503/504:

```bash
sudo nginx-vhost-generator --create app.example.com proxy 127.0.0.1:3001 \
  --error-page '502 503 504 =/maintenance.html' --error-root /opt/myapp \
  --enable --ssl --email admin@example.com --method http --yes
```

`--adopt` detects existing `error_page` directives plus their
internal location and root, and keeps them; the same flags override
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
