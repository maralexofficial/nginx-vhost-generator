# Nginx VHost Manager

A modular, English-only Bash CLI for managing Nginx virtual hosts on Debian 13.

## Current status

Phase 2 provides creation, enable, and disable workflows for Static, PHP-FPM, and Laravel virtual hosts. SSL certificate issuance and lifecycle management, deletion, listing, and diagnostics are scheduled for later phases. Certbot availability is checked at startup; an interactive Debian 13 root session can opt into its installation. See [Certbot integration](docs/certbot-integration.md).

[![CI](https://github.com/maralexofficial/nginx-vhost-generator/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/maralexofficial/nginx-vhost-generator/actions/workflows/ci.yml)

## Requirements

- Debian 13 (target platform)
- Bash 5+
- Nginx
- Root privileges for system changes
- PHP-FPM and its Unix socket for PHP-FPM and Laravel virtual hosts
- Optional: Certbot for SSL functionality (Debian 13 APT package integration)

## Run

```bash
sudo bash bin/nginx-vhost-generator
sudo bash bin/nginx-vhost-generator --create example.com static
sudo bash bin/nginx-vhost-generator --create example.com php /run/php/php8.4-fpm.sock
sudo bash bin/nginx-vhost-generator --create example.com laravel /run/php/php8.4-fpm.sock
sudo bash bin/nginx-vhost-generator --enable example.com
sudo bash bin/nginx-vhost-generator --disable example.com
```

Run `bash bin/nginx-vhost-generator --help` for command syntax.

## Generated layout

```text
/var/www/example.com/
├── htmldocs/       # Public document root
├── logs/
│   ├── access.log
│   └── error.log
└── files/          # Private directory outside the document root
```

Nginx configuration is written to `/etc/nginx/sites-available/<domain>.conf`. New VHosts are created disabled. Enabling creates a symlink in `/etc/nginx/sites-enabled/`; disabling removes only that managed symlink. Neither operation deletes website files, configurations, or certificates.

For Laravel, `htmldocs` is the public document root. The Laravel front controller placed there must bootstrap the application code stored outside the document root in `files`; this CLI does not scaffold or move a Laravel application.

## Safety behavior

- Domain names and PHP-FPM socket paths are validated.
- Existing site directories and configuration files are never overwritten.
- The private `files` directory is outside the configured document root.
- Generated configuration is temporarily enabled for `nginx -t` validation, then left disabled.
- Enable and disable operations test the Nginx configuration before reload.
- Failed configuration tests roll back the filesystem change.
- All CLI output and documentation are English-only.

## Tests and CI

GitHub Actions runs on every push to `main` and can also be started manually from the Actions tab. It checks Bash syntax, runs unit and isolated integration tests, and runs ShellCheck.

Run the same checks locally:

```bash
bash tests/unit/test_helpers.sh
bash tests/unit/test_vhost_validation.sh
bash tests/unit/test_certbot.sh
sudo bash tests/integration/test_vhost_create.sh
shellcheck --severity=warning bin/nginx-vhost-generator src/core/*.sh src/modules/*.sh tests/unit/*.sh tests/integration/*.sh
```

The integration test uses isolated temporary directories and stub Nginx/systemctl commands. It does not modify the host's Nginx configuration.
