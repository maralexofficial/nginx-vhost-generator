# Certbot integration

The manager checks Certbot availability on every startup. A working installation must be discoverable in `PATH` and return successfully from `certbot --version`.

When Certbot is missing or fails its version check, SSL features remain unavailable. The manager continues to support non-SSL virtual host operations.

During an interactive dashboard launch on Debian 13, a root user is offered an optional installation. Installation is never automatic: the user must explicitly confirm the prompt. The installer refreshes APT metadata and installs the `certbot` package from the system's configured Debian repositories, then verifies the executable again.

The installation offer is not shown for command-oriented invocations, non-interactive sessions, unsupported operating systems, or non-root users. In those cases the manager reports the missing dependency and continues without SSL functionality.

The manager does not configure a Certbot authenticator, request certificates, modify Nginx TLS configuration, or schedule renewals in this phase. Those operations belong to subsequent SSL phases.
