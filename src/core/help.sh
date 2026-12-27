#!/usr/bin/env bash
# CLI help text (split from bootstrap.sh).
app_print_help() {
    printf '%s\n' "${APP_NAME} ${APP_DISPLAY_VERSION}" "" "${APP_DESCRIPTION}" "" \
        "Usage:" \
        "  nginx-vhost-generator [--help|--version]" \
        "  nginx-vhost-generator --wizard" \
        "  nginx-vhost-generator --create DOMAIN TYPE [EXTRA] [--layout subdomain|domain] [--websockets|--no-websockets]" \
        "      [--no-access-log|--access-log] [--forwarded-for append|overwrite]" \
        "      [--local-path /path ...] [--allow 'METHOD =/path' ...]" \
        "      [--no-intercept-errors] [--max-body-size SIZE] [--proxy-timeout SEC]" \
        "      [--no-error-log|--error-log] [--www-mode none|alias|to-www|to-apex]" \
        "      [--index 'a b'] [--root-return CODE|--no-root-return]" \
        "      [--autoindex|--no-autoindex] [--header 'Name: value' ...|--no-headers]" \
        "      [--charset NAME] [--exact-location '/path mime/type' ...|--no-exact-locations]" \
        "      [--deny-sensitive|--no-deny-sensitive] [--deny-hidden|--no-deny-hidden]" \
        "      [--server-tokens|--no-server-tokens]" \
        "      [--error-page 'CODE =/path' ...|--no-error-pages] [--error-root PATH|--no-error-root]" \
        "      [--error-snippet on|off|--no-error-snippet] [--proxy-cache on|off]" \
        "      [--logrotate-compress on|off]" \
        "      [--enable|--no-enable]" \
        "      [--ssl --email E [--method http|cloudflare]] [--yes]" \
        "  nginx-vhost-generator --enable DOMAIN" \
        "  nginx-vhost-generator --disable DOMAIN" \
        "  nginx-vhost-generator --list-stubs" \
        "  nginx-vhost-generator --list" \
        "  nginx-vhost-generator --show DOMAIN" \
        "  nginx-vhost-generator --ensure-logrotate [--logrotate-compress on|off]" \
        "  nginx-vhost-generator --logrotate-compress on|off" \
        "  nginx-vhost-generator --request-certificate DOMAIN METHOD EMAIL [--wildcard]" \
        "  nginx-vhost-generator --enable-ssl DOMAIN" \
        "  nginx-vhost-generator --check-renewal" \
        "  nginx-vhost-generator --adopt DOMAIN [TYPE [EXTRA]] [--force] [--yes] [--layout subdomain|domain]" \
        "      [--no-access-log|--access-log] [--forwarded-for append|overwrite]" \
        "      [--local-path /path ...] [--allow 'METHOD =/path' ...] [--no-allow]" \
        "      [--no-intercept-errors] [--max-body-size SIZE] [--proxy-timeout SEC]" \
        "      [--no-error-log|--error-log] [--websockets|--no-websockets]" \
        "      [--www-mode none|alias|to-www|to-apex] [--index 'a b']" \
        "      [--root-return CODE|--no-root-return] [--autoindex|--no-autoindex]" \
        "      [--header 'Name: value' ...|--no-headers] [--charset NAME]" \
        "      [--exact-location '/path mime/type' ...|--no-exact-locations]" \
        "      [--deny-sensitive|--no-deny-sensitive] [--deny-hidden|--no-deny-hidden]" \
        "      [--server-tokens|--no-server-tokens]" \
        "      [--error-page 'CODE =/path' ...|--no-error-pages] [--error-root PATH|--no-error-root]" \
        "      [--error-snippet on|off|--no-error-snippet] [--proxy-cache on|off] [--logrotate-compress on|off]" \
        "  nginx-vhost-generator --regenerate DOMAIN [--yes] [OPTION ...]" \
        "  nginx-vhost-generator --regenerate --all [--yes]" \
        "  nginx-vhost-generator --delete DOMAIN [--yes]" "" \
        "Types: static, php, laravel, proxy, node, redirect, plus custom" \
        "       stub types from /etc/nginx-vhost-generator/stubs (see --list-stubs)" \
        "Methods: http, cloudflare" "" \
        "EXTRA: PHP-FPM socket (php/laravel), upstream host:port (proxy/node)," \
        "       redirect target URL (redirect); custom types follow their" \
        "       '# NVM extra:' metadata (none|upstream|socket|redirect)" \
        "--list-stubs: builtin + custom stub types; invalid custom stubs" \
        "       are listed with their error and the command exits non-zero" \
        "--no-access-log: render 'access_log off;' (toggle back with --access-log);" \
        "       recorded in a marker, preserved by --regenerate/--enable-ssl" \
        "--forwarded-for overwrite: proxy/node only; X-Forwarded-For is set to" \
        "       the client address instead of appending (default: append)" \
        "--local-path /path: proxy/node only, repeatable; exact-match location" \
        "       that only answers loopback clients (e.g. /healthz stays local)" \
        "--allow 'METHOD =/path'|'METHOD /prefix/': proxy/node only, repeatable;" \
        "       main location returns 404, only allowed routes proxy" \
        "--no-intercept-errors / --max-body-size SIZE / --proxy-timeout SEC:" \
        "       proxy/node tuning (defaults: intercept on, body 0, timeout 3600)" \
        "--no-error-log: render 'error_log off;' (toggle back with --error-log)" \
        "Server options (all toggleable, marker-persisted, preserved by" \
        "       --regenerate/--enable-ssl, detected by --adopt, asked in the wizard):" \
        "--www-mode none|alias|to-www|to-apex: www handling (default none;" \
        "       alias serves both names, to-www/to-apex 301-redirect the" \
        "       non-canonical name to the canonical one)" \
        "--index 'a b': index files, space-separated (default: stub index;" \
        "       --no-index restores the stub index)" \
        "--root-return CODE: location / returns CODE instead of serving" \
        "       (toggle off with --no-root-return)" \
        "--autoindex / --no-autoindex: directory listing on/off (default off)" \
        "--header 'Name: value': repeatable add_header ... always;" \
        "       --no-headers clears the list" \
        "--charset NAME: render 'charset NAME;' (NAME=off renders none)" \
        "--exact-location '/path mime/type': repeatable exact-match location" \
        "       with default_type mime/type; --no-exact-locations clears" \
        "--deny-sensitive / --no-deny-sensitive: deny .env/.ini/.log/.sql/" \
        "       .sqlite/.bak/.conf/.dist files (default off)" \
        "--deny-hidden / --no-deny-hidden: deny hidden files except" \
        "       /.well-known (stub default on for static/php/laravel)" \
        "--server-tokens / --no-server-tokens: nginx version in error pages" \
        "       and Server header (default on; off renders server_tokens off;)" \
        "--error-page 'CODE [CODE...] /path': repeatable custom error page" \
        "       keeping the original status (e.g. '502 503 504" \
        "       /maintenance.html'); '=/path' takes the page status;" \
        "       internal location is generated; --no-error-pages clears" \
        "--proxy-cache on|off: off renders 'proxy_cache off;' (proxy/node)" \
        "--error-root PATH: directory holding the error-page files" \
        "       (default: site root); --no-error-root clears" \
        "--error-snippet on|off: global error-location snippet include" \
        "       in the HTTPS block (default on)" \
        "--logrotate-compress on|off: compress rotated logs (default on;" \
        "       persisted in the config tree, respected by --ensure-logrotate," \
        "       install/update and --create; off renders nocompress)" \
        "--regenerate DOMAIN [OPTION ...]: change marker-persisted options" \
        "       on a managed VHost (same flags as --create/--adopt;" \
        "       unspecified options keep their marker value, repeatable" \
        "       lists replace the stored list; --all takes no options)" \
        "--layout subdomain|domain: explicit site layout (default domain:" \
        "       own <webroot>/<domain_underscored>/ directory, so a" \
        "       subdomain can be laid out like its own domain; subdomain:" \
        "       nested under the parent derived by stripping the first" \
        "       label, at <webroot>/<parent>/subdomains/<label>/)" "" \
        "Options:" "  -h, --help       Show this help" "  -V, --version    Show version"
}
