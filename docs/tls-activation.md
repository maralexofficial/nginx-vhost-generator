# TLS activation

## Preconditions

- The managed VHost configuration must exist and be enabled.
- Certbot must have issued a certificate for the domain. The exact
  directory `/etc/letsencrypt/live/<domain>/` is preferred; when only
  a suffixed directory exists (for example
  `/etc/letsencrypt/live/mail.maralexno.de-0001/`), the highest-numbered
  suffixed directory with usable files is used instead.
- `/etc/letsencrypt/live/<domain>/fullchain.pem` and `privkey.pem` (or
  the corresponding files in the suffixed directory) must resolve to
  non-empty files.
- The configuration must not contain `managed by Certbot` markers: a
  config Certbot has edited is refused unchanged (see below).

## Enable HTTPS

```bash
sudo bash bin/nginx-vhost-generator --enable-ssl example.com
```

The manager renders a second server block from the type's HTTPS stub and
re-renders the original HTTP block from the type's HTTP stub, with the
ordinary root location replaced by a 301 redirect. The dedicated
`/.well-known/acme-challenge/` location is retained before the general
redirect so HTTP-01 renewals remain possible. No generated configuration
is edited with regular expressions; both blocks come from stubs with only
their placeholders replaced.

The HTTPS block listens with `http2` and includes the central error pages
(`include /etc/nginx/snippets/global-error-location.conf;`). The TLS
block (certificate lines, protocols, session cache) sits directly after
the `access_log`/`error_log` lines and before the error-page include —
the node1 standard position. The TLS
policy enables TLS 1.2 and TLS 1.3, a shared session cache, a one-day session timeout, and disables session tickets. HSTS is deliberately omitted because it can make a domain and its subdomains HTTPS-only in browsers for a long period.

## Certbot-managed configurations are refused

Only this tool edits VHost configurations; Certbot only fetches
certificates (`certbot certonly`). If a configuration contains
`managed by Certbot` markers, Certbot (or a previous `certbot --nginx`
run) has rewritten it, and `--enable-ssl` refuses it with a clear error
instead of silently re-rendering over the foreign changes. Remove the
Certbot-managed lines — typically the duplicated `if ($host = ...)`
redirect and the appended `ssl_certificate` lines — or recreate the
VHost, then run `--enable-ssl` again. Never run `certbot --nginx` on a
host managed by this tool.

## Safety and rollback

The command refuses symlinked configuration files, unmanaged or disabled VHosts, missing certificate files, already TLS-enabled configurations, and configurations containing `managed by Certbot` markers. A per-VHost lock prevents concurrent manager operations. It writes a temporary configuration in the same directory, preserves the existing file mode and ownership, and replaces the file atomically. Nginx configuration validation runs before reload. On validation or reload failure, the exact original configuration is restored; after a failed reload, the manager attempts to reload the restored configuration.

This phase does not delete certificates or implement TLS disable workflows. Renewal itself is Certbot's job; `--check-renewal` runs a read-only `certbot renew --dry-run --no-random-sleep-on-renew` diagnosis and reports success/failure per certificate (see [Certbot integration](certbot-integration.md)).
