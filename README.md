# Nginx VHost Manager

A modular, English-only Bash CLI for managing Nginx virtual hosts on Debian 13.

## Status

The project is under phased development. Phase 1 provides the core foundation and terminal UI. VHost, PHP-FPM, Laravel, SSL, and diagnostics features are scheduled for later phases.

## Requirements

- Debian 13 (target platform)
- Bash 5+
- Nginx (required by the future management modules)

## Development

Run the CLI from the repository:

```bash
bash bin/nginx-vhost-generator --help
bash bin/nginx-vhost-generator --version
bash bin/nginx-vhost-generator
```

Run the helper tests:

```bash
bash tests/unit/test_helpers.sh
```

Run ShellCheck when installed:

```bash
shellcheck bin/nginx-vhost-generator src/core/*.sh tests/unit/*.sh
```

## Project principles

- English-only user interface and documentation.
- Safe, validated, and non-destructive system changes.
- Centralized terminal output and color handling.
- No silent overwrites, deletions, or certificate removal.
- Test Nginx configuration before reloads.
- Changes are implemented in explicitly approved phases.
