# Nginx VHost Manager

A modular, English-only Bash CLI for managing Nginx virtual hosts on Debian 13.

## Current status

Phase 3.4 adds Nginx TLS configuration for existing Certbot certificates, TLS 1.2/1.3, and HTTP-to-HTTPS redirects while preserving the HTTP-01 challenge location. Certificate issuance, HTTPS activation, deletion, listing, diagnostics, and renewal lifecycle are managed by separate commands/phases.

[![CI](https://github.com/maralexofficial/nginx-vhost-generator/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/maralexofficial/nginx-vhost-generator/actions/workflows/ci.yml)

## Requirements

- Debian 13, Bash 5+, Nginx, and root privileges for system changes
- PHP-FPM and its Unix socket for PHP-FPM and Laravel virtual hosts
- Certbot for certificate issuance; the Cloudflare DNS authenticator is installed from APT when required

## Run

```bash
sudo bash bin/nginx-vhost-generator
sudo bash bin/nginx-vhost-generator --create example.com static
sudo bash bin/nginx-vhost-generator --create example.com php /run/php/php8.4-fpm.sock
sudo bash bin/nginx-vhost-generator --create example.com laravel /run/php/php8.4-fpm.sock
sudo bash bin/nginx-vhost-generator --enable example.com
sudo bash bin/nginx-vhost-generator --disable example.com
sudo bash bin/nginx-vhost-generator --request-certificate example.com http admin@example.com
sudo bash bin/nginx-vhost-generator --request-certificate example.com cloudflare admin@example.com
sudo bash bin/nginx-vhost-generator --request-certificate example.com cloudflare admin@example.com --wildcard
sudo bash bin/nginx-vhost-generator --enable-ssl example.com
```

See [Certbot integration](docs/certbot-integration.md) for Cloudflare token setup and challenge requirements.

## Generated layout

```text
/var/www/example.com/
├── htmldocs/
├── logs/
│   ├── access.log
│   └── error.log
└── files/
```

Nginx configuration is stored in `/etc/nginx/sites-available/<domain>.conf` and enabled through a symlink in `sites-enabled`. New VHosts are created disabled.

## TLS behavior

The `--enable-ssl` command requires an enabled managed VHost and existing Certbot files under `/etc/letsencrypt/live/<domain>/`. It adds a TLS server block, changes the ordinary HTTP location to a 301 HTTPS redirect, and keeps `/.well-known/acme-challenge/` reachable over HTTP. TLS 1.2 and 1.3 are enabled; HSTS is intentionally not enabled automatically.

The command uses an atomic replacement, validates with `nginx -t`, reloads Nginx, and restores the original file if validation or reload fails. It refuses to modify a configuration that already contains the manager's TLS marker.

## Safety

- Domain and PHP-FPM socket validation; no overwrite of existing site directories or configurations
- Private files stay outside the document root
- Nginx configuration is tested before reload; failed TLS changes are rolled back
- Cloudflare credentials are not committed, sourced as shell code, logged, or passed as command-line arguments
- All CLI output and documentation are English-only

## Tests and CI

GitHub Actions checks Bash syntax, unit tests, isolated integration tests, and ShellCheck. Run locally:

```bash
bash tests/unit/test_helpers.sh
bash tests/unit/test_vhost_validation.sh
bash tests/unit/test_certbot.sh
bash tests/unit/test_certbot_issue.sh
sudo bash tests/integration/test_vhost_create.sh
sudo bash tests/integration/test_vhost_ssl.sh
shellcheck --severity=warning bin/nginx-vhost-generator src/core/*.sh src/modules/*.sh tests/unit/*.sh tests/integration/*.sh
```
