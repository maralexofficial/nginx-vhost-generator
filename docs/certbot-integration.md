# Certbot integration

The manager checks Certbot availability at startup. During an interactive dashboard launch on Debian 13, a root user can opt into installation through APT.

## HTTP-01

HTTP-01 uses Certbot's webroot authenticator. The domain must resolve to this server, inbound TCP port 80 must be reachable, and the managed VHost must exist and be enabled. The webroot is `/var/www/<domain>/htmldocs`. Generated templates explicitly allow `/.well-known/acme-challenge/`.

## DNS-01 with Cloudflare

DNS-01 uses the Debian package `python3-certbot-dns-cloudflare`. The API token should have only `Zone:DNS:Edit` permissions and be scoped to the zones you manage. Do not use the Global API Key.

Copy `.env.example` to `/etc/nginx-vhost-generator/.env` and set `CLOUDFLARE_API_TOKEN`. The file must be root-owned with mode `0600`; its directory is root-owned with mode `0700`. The manager parses only the documented key and never sources the file as shell code. The token is not printed or passed as a command-line argument. A Certbot credentials file is generated with mode `0600`.

DNS-01 supports wildcard certificates. The wildcard option requests both the apex and `*.<domain>` names.

## Commands

```bash
sudo bash bin/nginx-vhost-generator --request-certificate example.com http admin@example.com
sudo bash bin/nginx-vhost-generator --request-certificate example.com cloudflare admin@example.com
sudo bash bin/nginx-vhost-generator --request-certificate example.com cloudflare admin@example.com --wildcard
```

HTTP-01 requires an enabled VHost. DNS-01 does not require an enabled web server or open port 80. The request operation only obtains certificates; it does not install TLS directives or configure redirects. Those belong to Phase 3.4.

The manager never deletes existing certificates. Certbot remains responsible for certificate storage and renewal configuration.
