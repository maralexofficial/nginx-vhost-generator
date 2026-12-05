# TLS activation

## Preconditions

- The managed VHost configuration must exist and be enabled.
- Certbot must have issued a certificate named exactly after the domain.
- `/etc/letsencrypt/live/<domain>/fullchain.pem` and `privkey.pem` must resolve to non-empty files.

## Enable HTTPS

```bash
sudo bash bin/nginx-vhost-generator --enable-ssl example.com
```

The manager creates a second server block by cloning the generated HTTP VHost, changing the listeners to port 443 with TLS, and adding the Certbot certificate paths. The original HTTP server's ordinary root location is changed to a 301 redirect. The dedicated `/.well-known/acme-challenge/` location is retained before the general redirect so HTTP-01 renewals remain possible.

The TLS policy enables TLS 1.2 and TLS 1.3, a shared session cache, a one-day session timeout, and disables session tickets. HSTS is deliberately omitted because it can make a domain and its subdomains HTTPS-only in browsers for a long period.

## Safety and rollback

The command refuses symlinked configuration files, unmanaged or disabled VHosts, missing certificate files, and already TLS-enabled configurations. A per-VHost lock prevents concurrent manager operations. It writes a temporary configuration in the same directory, preserves the existing file mode and ownership, and replaces the file atomically. Nginx configuration validation runs before reload. On validation or reload failure, the exact original configuration is restored; after a failed reload, the manager attempts to reload the restored configuration.

This phase does not delete certificates or implement TLS disable/renewal workflows. Certificate lifecycle management is handled in a later phase.
