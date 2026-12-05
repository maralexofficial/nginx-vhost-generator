# Nginx VHost Manager

A modular, English-only Bash CLI for managing Nginx virtual hosts on Debian 13.

## Current status

Phase 2 provides creation, enable, and disable workflows for Static, PHP-FPM, and Laravel virtual hosts. Phase 3.3 adds Let's Encrypt certificate requests using HTTP-01 or Cloudflare DNS-01. TLS installation, HTTPS redirects, deletion, listing, diagnostics, and renewal management are scheduled for later phases.

[![CI](https://github.com/maralexofficial/nginx-vhost-generator/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/maralexofficial/nginx-vhost-generator/actions/workflows/ci.yml)

## Requirements

- Debian 13, Bash 5+, Nginx, and root privileges for system changes
- PHP-FPM and its Unix socket for PHP-FPM and Laravel virtual hosts
- Optional Certbot; the Cloudflare DNS authenticator is installed from APT when required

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

## Safety

- Domain and PHP-FPM socket validation; no overwrite of existing site directories or configurations
- Private files stay outside the document root
- Nginx configuration is tested before reload; failed changes are rolled back
- Cloudflare credentials are not committed, sourced as shell code, logged, or passed as command-line arguments
- All CLI output and documentation are English-only

## Tests and CI

GitHub Actions checks Bash syntax, unit tests, isolated integration tests, and ShellCheck. Run locally:

```bash
bash tests/unit/test_helpers.sh
bash tests/unit/test_vhost_validation.sh
bash tests/unit/test_certbot.sh
sudo bash tests/integration/test_vhost_create.sh
shellcheck --severity=warning bin/nginx-vhost-generator src/core/*.sh src/modules/*.sh tests/unit/*.sh tests/integration/*.sh
```
