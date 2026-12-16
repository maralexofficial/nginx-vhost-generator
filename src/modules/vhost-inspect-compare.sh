#!/usr/bin/env bash

# Adopt comparison helpers: normalization, intended-change rewrites
# and unrepresentable-directive / foreign-server-name detection.
# Read-only; comparison copies live in temp files.

vhost_strip_local_path_blocks() {
    local temp
    temp="$(mktemp)" || return 1
    awk '
        /^[[:space:]]*location[[:space:]]+\/[[:space:]]*\{[[:space:]]*return 404;[[:space:]]*\}/ { next }
        /^[[:space:]]*location[[:space:]]+(=[[:space:]]+)?\/[^[:space:]{]*[[:space:]]*\{/ {
            if ($2 == "=" || $2 ~ /\/$/) {
                in_block = 1; loc = $0; all = ""; extra = ""
                allow = 0; deny = 0; proxy = 0; limit = 0; internal = 0; next
            }
            print; next
        }
        in_block {
            all = all $0 "\n"
            if (/internal;/) { internal = 1; next }
            if (internal && /^[[:space:]]*root[[:space:]]/) next
            if (/allow[[:space:]]+127\.0\.0\.1;/) { allow = 1; next }
            if (/allow[[:space:]]+::1;/) next
            if (/deny[[:space:]]+all;/) { deny = 1; next }
            if (/limit_except[[:space:]]+[A-Z]+[[:space:]]*\{[[:space:]]*deny all;/) { limit = 1; next }
            if (/proxy_pass[[:space:]]+http:\/\//) { proxy = 1; next }
            if (/^[[:space:]]*\}/) {
                if (internal || ((allow && deny) || limit) && proxy) {
                    printf "%s", extra
                } else {
                    print loc; printf "%s", all
                }
                in_block = 0; next
            }
            if ($0 ~ /proxy_http_version|proxy_set_header (Upgrade|Connection|Host|X-Real-IP|X-Forwarded-For|X-Forwarded-Proto|X-Forwarded-Host)|proxy_cache_bypass|proxy_(read|send|connect)_timeout|proxy_buffering|client_max_body_size|proxy_intercept_errors/) next
            extra = extra $0 "\n"; next
        }
        { print }
    ' "$1" > "$temp" || { rm -f -- "$temp"; return 1; }
    printf '%s' "$temp"
}

# Normalizes a config for line comparison: drops Certbot's
# `if ($host ...) { return 301 ...; }` redirect block, strips
# full-line comments and trailing ` #...` comments, collapses
# whitespace, drops empty lines, and drops plain `listen 443 ssl;`
# lines (the stub renders them with `http2 on;`, a known safe upgrade, not
# a lost directive). The result is a sorted list of unique lines.
vhost_normalize_config() {
    local config_file="$1"
    awk '
        /if[[:space:]]*\(\$host/ { skip=1; next }
        skip && /^[[:space:]]*\}/ { skip=0; next }
        !skip { print }
    ' "$config_file" |
    sed -E \
        -e 's/^[[:space:]]*#.*$//' \
        -e 's/[[:space:]]+#.*$//' |
    sed -E -e 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]+/ /g' -e 's|^location / \{ (.*); \}$|location / {\n\1;\n}|' |
    grep -v -E '^$' |
    grep -v -F -e 'include /etc/nginx/snippets/global-error-location.conf;' -e 'listen 443 ssl;' -e 'listen [::]:443 ssl;' -e 'listen 443 ssl http2;' -e 'listen [::]:443 ssl http2;' -e 'http2 on;' -e 'include /etc/letsencrypt/options-ssl-nginx.conf;' -e 'ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem;' |
    grep -v -E '^listen \[::\]:443 ssl ipv6only=on;$' |
    sed -E -e 's#^(error_page [0-9 ]+) /#\1 =/#' -e 's/proxy_set_header Host \$http_host;/proxy_set_header Host $host;/' -e 's/proxy_set_header Connection "upgrade";/proxy_set_header Connection '\''upgrade'\'';/' -e 's|^location /\.well-known/acme-challenge/ \{$|location ^~ /.well-known/acme-challenge/ {|' -e 's#location ~\* \^/[(]files[|]uploads[)]/.*\\.php\$ [{]#location ~* ^/(?:files|uploads)/.*\\.php(?:/|$) {#' |
    sort -u
}

# Writes a copy of a config with literal string replacements applied
# (OLD1 -> NEW1, OLD2 -> NEW2, ...) and prints the temp file path.
# Adopt uses it to rewrite the old document root, ACME webroot and log
# paths to the new standard paths before comparing, so intended
# normalization changes are not reported as lost directives.
# Usage: vhost_rewrite_paths CONFIG_FILE OLD1 NEW1 [OLD2 NEW2 ...]
vhost_rewrite_paths() {
    local config_file="$1"
    shift
    local content old new result rest temp
    content="$(<"$config_file")"
    while [[ $# -ge 2 ]]; do
        old="$1"; new="$2"; shift 2
        if [[ -n "$old" && "$old" != "$new" ]]; then
            result=''; rest="$content"
            while [[ "$rest" == *"$old"* ]]; do
                result+="${rest%%"$old"*}${new}"
                rest="${rest#*"$old"}"
            done
            content="${result}${rest}"
        fi
    done
    temp="$(mktemp)" || return 1
    printf '%s' "$content" > "$temp" || {
        rm -f -- "$temp"
        return 1
    }
    printf '%s' "$temp"
}

# Builds the adopt comparison copy: rewrites intended normalization
# changes (standard paths, access-log / X-Forwarded-For option modes)
# in the old config so they are not reported as lost directives.
# Option rewrites use full-line literals, never bare words.
# Usage: vhost_adopt_compare_config CONFIG OLD_ROOT STD_DOCROOT
#        ACME_OLD ACME_NEW ACCESS_OLD ACCESS_MODE(on|off) TARGET_DIR
#        ERROR_OLD FORWARDED_FOR [INTERCEPT] [MAX_BODY] [TIMEOUT]
#        [WEBSOCKETS] [ERROR_MODE]
vhost_adopt_compare_config() {
    local config_file="$1" old_root="$2" std_docroot="$3"
    local acme_old="$4" acme_new="$5" access_old="$6" access_mode="$7"
    local target_dir="$8" error_old="$9" forwarded_for="${10}"
    local intercept="${11:-on}" max_body="${12:-0}" timeout="${13:-3600}"
    local websockets="${14:-yes}" error_mode="${15:-on}"
    local cmp_domain="${16:-}" cmp_www="${17:-none}" canonical=''
    local -a rewrites=(
        "$old_root" "$std_docroot"
        "$acme_old" "$acme_new"
    )
    if [[ "$error_mode" == off ]]; then
        rewrites+=("$error_old" "off")
    elif [[ "$error_old" == off ]]; then
        rewrites+=("error_log off;" "error_log ${target_dir}/logs/error.log;")
    else
        rewrites+=("$error_old" "${target_dir}/logs/error.log")
    fi
    if [[ "$access_mode" == off ]]; then
        rewrites+=("$access_old" "off")
    elif [[ "$access_old" == off ]]; then
        rewrites+=("access_log off;" "access_log ${target_dir}/logs/access.log;")
    else
        rewrites+=("$access_old" "${target_dir}/logs/access.log")
    fi
    if [[ "$forwarded_for" == overwrite ]]; then
        rewrites+=('proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;' 'proxy_set_header X-Forwarded-For $remote_addr;')
    else
        rewrites+=('proxy_set_header X-Forwarded-For $remote_addr;' 'proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;')
    fi
    local rewritten stripped normalized
    if [[ -n "$cmp_domain" ]]; then
        canonical="$(vhost_canonical_name "$cmp_domain" "$cmp_www")"
        rewrites+=('return 301 https://$host$request_uri;' "return 301 https://${canonical}\$request_uri;")
        rewrites+=("return 301 https://${cmp_domain}\$request_uri;" "return 301 https://${canonical}\$request_uri;")
        rewrites+=("return 301 https://www.${cmp_domain}\$request_uri;" "return 301 https://${canonical}\$request_uri;")
    fi
    rewritten="$(vhost_rewrite_paths "$config_file" "${rewrites[@]}")" || return 1
    normalized="$(mktemp)" || { rm -f -- "$rewritten"; return 1; }
    sed -E \
        -e "s/proxy_intercept_errors[[:space:]]+(on|off);/proxy_intercept_errors ${intercept};/" \
        -e "s/client_max_body_size[[:space:]]+[^;]+;/client_max_body_size ${max_body};/" \
        -e "s/(proxy_(read|send|connect)_timeout)[[:space:]]+[^;]+;/\1 ${timeout}s;/" \
        -e 's/proxy_set_header X-Forwarded-Host [^;]+;/proxy_set_header X-Forwarded-Host $host;/' \
        "$rewritten" > "$normalized" || { rm -f -- "$rewritten" "$normalized"; return 1; }
    rm -f -- "$rewritten"; rewritten="$normalized"
    if [[ "$websockets" == no ]]; then
        normalized="$(mktemp)" || { rm -f -- "$rewritten"; return 1; }
        grep -v -e 'proxy_set_header Upgrade' -e "proxy_set_header Connection 'upgrade';" -e 'proxy_cache_bypass' "$rewritten" > "$normalized" || true
        rm -f -- "$rewritten"; rewritten="$normalized"
    fi
    stripped="$(vhost_strip_local_path_blocks "$rewritten")" || {
        rm -f -- "$rewritten"; return 1
    }
    rm -f -- "$rewritten"
    printf '%s' "$stripped"
}

# Prints the normalized lines of OLD_FILE that the rendered NEW_FILE
# does not contain — the directives the stubs cannot represent. Prints
# nothing when every line of the old config is represented.
# Usage: vhost_unrepresentable_lines OLD_FILE NEW_FILE
vhost_unrepresentable_lines() {
    local old_file="$1" new_file="$2"
    comm -23 <(vhost_normalize_config "$old_file") <(vhost_normalize_config "$new_file")
}

# Prints the sorted unique server_name entries of a config that do not
# belong to DOMAIN (the domain itself and its www alias belong; every
# other name means the file holds an additional VHost that adopt would
# silently drop). Prints nothing for a single-VHost file.
# Usage: vhost_foreign_server_names CONFIG_FILE DOMAIN
vhost_foreign_server_names() {
    local config_file="$1" domain="$2" clean
    clean="$(vhost_clean_config_copy "$config_file")" || return 1
    awk -v domain="$domain" '
        /^[[:space:]]*server_name[[:space:]]/ {
            sub(/^[[:space:]]*server_name[[:space:]]+/, "")
            sub(/;.*$/, "")
            for (i = 1; i <= NF; i++) {
                if ($i != domain && $i != "www." domain && "www." $i != domain) {
                    print $i
                }
            }
        }
    ' "$clean" | sort -u
    local rc=${PIPESTATUS[0]}
    rm -f -- "$clean"
    return "$rc"
}
