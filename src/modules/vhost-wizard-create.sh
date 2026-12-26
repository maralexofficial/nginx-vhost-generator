#!/usr/bin/env bash

# Interactive wizard create flow (prompts via vhost-wizard-prompts.sh,
# orchestration via app_create_full in vhost-wizard.sh).
# Split from vhost-wizard.sh by responsibility; behavior unchanged.

app_wizard_create() {
    wizard_open_tty || return 1
    trap wizard_close_tty RETURN
    local domain type extra='' parent='' websockets=yes enable=yes
    local access_log_mode=on error_log_mode=on forwarded_for=append local_paths=''
    local allow_rules='' intercept_errors=on max_body_size=0 proxy_timeout=3600 proxy_cache_mode=on
    local www_mode index_files root_return autoindex_mode custom_headers charset_value
    local exact_locations deny_sensitive deny_hidden server_tokens_mode headers_given exact_given error_pages error_root error_snippet error_pages_given
    vhost_server_option_defaults
    local ssl=no email='' method=http host port suggested_parent logrotate_compress logrotate_default layout=domain
    wizard_say "Create a new VHost (Ctrl+C aborts; nothing is written before the summary confirmation)."
    while true; do
        wizard_ask "Domain name" '' || return 1
        domain="$WIZARD_ANSWER"
        validate_domain "$domain" && break
        wizard_say "Invalid domain name: $domain"
    done
    wizard_say "Select VHost type:"
    local -a wizard_types=()
    local wizard_index=0 wizard_name wizard_error based_on extra_kind stub_custom=false
    while IFS= read -r wizard_name; do
        wizard_index=$((wizard_index + 1)); wizard_types+=("$wizard_name")
        wizard_say "  ${wizard_index}. ${wizard_name} ($(stub_builtin_description "$wizard_name"))"
    done < <(stub_builtin_types)
    custom_stub_discover
    for wizard_name in "${CUSTOM_STUB_VALID[@]}"; do
        custom_stub_load "$wizard_name" || continue
        wizard_index=$((wizard_index + 1)); wizard_types+=("$wizard_name")
        wizard_say "  ${wizard_index}. ${wizard_name} (${STUB_DESCRIPTION}; custom, based on ${STUB_BASED_ON})"
    done
    for wizard_error in "${CUSTOM_STUB_ERRORS[@]}"; do
        wizard_say "  Invalid custom stub: ${wizard_error}"
    done
    while true; do
        wizard_ask "Selection [1-${wizard_index}]" '' || return 1
        if [[ "$WIZARD_ANSWER" =~ ^[0-9]+$ && "$WIZARD_ANSWER" -ge 1 && "$WIZARD_ANSWER" -le "$wizard_index" ]]; then
            type="${wizard_types[$((WIZARD_ANSWER - 1))]}"
            break
        fi
        wizard_say "Please select 1-${wizard_index}."
    done
    vhost_stub_resolve "$type" || return 1
    based_on="$STUB_BASED_ON"; extra_kind="$STUB_EXTRA"; stub_custom="$STUB_CUSTOM"
    case "$based_on" in
        proxy|node)
            wizard_ask "Upstream host" "127.0.0.1" || return 1
            host="$WIZARD_ANSWER"
            while true; do
                wizard_ask "Upstream port" '' || return 1
                port="$WIZARD_ANSWER"
                validate_upstream "$host:$port" && break
                wizard_say "Invalid upstream: $host:$port (port 1-65535)"
            done
            extra="$host:$port"
            if wizard_yes_no "Websockets (Upgrade headers)?" yes; then
                websockets=yes
            else
                [[ $? -eq 2 ]] && return 1
                websockets=no
            fi
            while true; do
                wizard_ask "X-Forwarded-For mode (append/overwrite)" "append" || return 1
                forwarded_for="$WIZARD_ANSWER"
                [[ "$forwarded_for" == append || "$forwarded_for" == overwrite ]] && break
                wizard_say "Mode must be append or overwrite."
            done
            while true; do
                wizard_ask "Local-only paths, space-separated (empty for none, e.g. /healthz)" '' || return 1
                local_paths=''
                local lp valid=true
                for lp in $WIZARD_ANSWER; do
                    validate_local_path "$lp" || { valid=false; break; }
                    local_paths="$(vhost_local_paths_add "$local_paths" "$lp")"
                done
                [[ "$valid" == true ]] && break
                wizard_say "Each local path must be an absolute exact path without query or wildcards."
            done
            while true; do
                wizard_ask "Allow rules, semicolon-separated (empty for none, e.g. GET =/callback; POST =/token; GET /updates/)" '' || return 1
                allow_rules=''
                local rule valid_rule=true
                local IFS=';'
                for rule in $WIZARD_ANSWER; do
                    rule="$(trim_whitespace "$rule")"
                    [[ -z "$rule" ]] && continue
                    allow_rules="$(vhost_allow_rules_add_validated "$allow_rules" "$rule" 2>/dev/null)" || { valid_rule=false; break; }
                done
                unset IFS
                [[ "$valid_rule" == true ]] && break
                wizard_say "Each allow rule must be 'METHOD =/exact/path' or 'METHOD /prefix/'."
            done
            if wizard_yes_no "Intercept upstream errors (proxy_intercept_errors)?" yes; then
                intercept_errors=on
            else
                [[ $? -eq 2 ]] && return 1
                intercept_errors=off
            fi
            if wizard_yes_no "Enable proxy cache?" yes; then proxy_cache_mode=on; else [[ $? -eq 2 ]] && return 1; proxy_cache_mode=off; fi
            while true; do
                wizard_ask "Max body size (0 = unlimited, e.g. 10m)" "0" || return 1
                max_body_size="$WIZARD_ANSWER"
                validate_max_body_size "$max_body_size" && break
                wizard_say "Size must be 0 or like 512k, 10m, 1g."
            done
            while true; do
                wizard_ask "Proxy timeout in seconds" "3600" || return 1
                proxy_timeout="$(validate_proxy_timeout "$WIZARD_ANSWER")" && break
                wizard_say "Timeout must be 1-86400 seconds."
            done
            ;;
        redirect)
            while true; do
                wizard_ask "Redirect target URL (https://...)" '' || return 1
                extra="$WIZARD_ANSWER"
                if [[ "$extra" == https://* ]] && validate_redirect_target "$extra"; then
                    break
                fi
                wizard_say "Redirect target must be a valid https:// URL."
            done
            ;;
        php|laravel)
            wizard_ask "PHP-FPM socket (empty for default ${DEFAULT_PHP_FPM_SOCKET:-})" '' || return 1
            extra="$WIZARD_ANSWER"
            ;;
    esac
    if wizard_yes_no "Disable access log (no request URLs in logs)?" no; then
        access_log_mode=off
    else
        [[ $? -eq 2 ]] && return 1
        access_log_mode=on
    fi
    if wizard_yes_no "Disable error log?" no; then
        error_log_mode=off
    else
        [[ $? -eq 2 ]] && return 1
        error_log_mode=on
    fi
    logrotate_default=yes
    [[ "$(logrotate_compress_setting 2>/dev/null)" == off ]] && logrotate_default=no
    if wizard_yes_no "Compress rotated logs (logrotate, global setting)?" "$logrotate_default"; then
        logrotate_compress=on
    else
        [[ $? -eq 2 ]] && return 1
        logrotate_compress=off
    fi
    while true; do
        wizard_ask "WWW mode (none/alias/to-www/to-apex)" "none" || return 1
        www_mode="$WIZARD_ANSWER"
        case "$www_mode" in none|alias|to-www|to-apex) break ;; *) wizard_say "Mode must be none, alias, to-www or to-apex." ;; esac
    done
    if [[ "$based_on" == static || "$based_on" == php || "$based_on" == laravel ]]; then
        wizard_ask "Index files, space-separated (empty for stub default)" '' || return 1
        index_files="$WIZARD_ANSWER"
        wizard_ask "Root return code (empty for normal serving, e.g. 404)" '' || return 1
        root_return="$WIZARD_ANSWER"
    fi
    wizard_ask "Charset (empty for none, e.g. utf-8)" '' || return 1
    charset_value="$WIZARD_ANSWER"
    wizard_ask "Custom headers, |-separated 'Name: value' (empty for none)" '' || return 1
    custom_headers="$(printf '%s' "$WIZARD_ANSWER" | tr '|' '\n')"
    wizard_ask "Exact locations, |-separated '/path mime/type' (empty for none)" '' || return 1
    exact_locations="$(printf '%s' "$WIZARD_ANSWER" | tr '|' '\n')"
    wizard_ask "Error pages, |-separated 'CODE /path' (empty for none, e.g. 502 503 504 /maintenance.html; =/path takes the page status)" '' || return 1
    error_pages="$(printf '%s' "$WIZARD_ANSWER" | tr '|' '\n')"
    wizard_ask "Error page root directory (empty for site root, e.g. /opt/myapp)" '' || return 1
    error_root="$WIZARD_ANSWER"
    if wizard_yes_no "Include global error-page snippet?" yes; then error_snippet=on; else [[ $? -eq 2 ]] && return 1; error_snippet=off; fi
    if wizard_yes_no "Autoindex (directory listing)?" no; then autoindex_mode=on; else [[ $? -eq 2 ]] && return 1; fi
    if wizard_yes_no "Deny sensitive files (.env, .sql, ...)?" no; then deny_sensitive=on; else [[ $? -eq 2 ]] && return 1; fi
    if wizard_yes_no "Deny hidden files (dotfiles)?" yes; then deny_hidden=on; else [[ $? -eq 2 ]] && return 1; deny_hidden=off; fi
    if wizard_yes_no "Hide server tokens (server_tokens off)?" no; then server_tokens_mode=off; else [[ $? -eq 2 ]] && return 1; fi
    suggested_parent="${domain#*.}"
    [[ "$suggested_parent" == "$domain" || "$suggested_parent" != *.* ]] && suggested_parent=''
    while true; do
        wizard_ask "Layout (domain = own directory, subdomain = nested under parent)" "domain" || return 1
        layout="$WIZARD_ANSWER"
        case "$layout" in domain|subdomain) break ;; *) wizard_say "Layout must be domain or subdomain." ;; esac
    done
    if [[ "$layout" == subdomain ]]; then
        wizard_ask "Parent domain" "$suggested_parent" || return 1
        parent="$WIZARD_ANSWER"
        if [[ -z "$parent" ]] || ! vhost_site_dir_for "$domain" "$parent" >/dev/null; then
            wizard_say "Parent must be a parent domain of $domain: $parent"
            return 1
        fi
    fi
    if wizard_yes_no "Enable the VHost now?" yes; then
        enable=yes
    else
        [[ $? -eq 2 ]] && return 1
        enable=no
    fi
    if wizard_yes_no "Request a Let's Encrypt certificate via Certbot and enable SSL?" no; then
        ssl=yes
        enable=yes
        while true; do
            wizard_ask "Email address for the certificate" '' || return 1
            email="$WIZARD_ANSWER"
            [[ "$email" == *@*.* ]] && break
            wizard_say "Invalid email address: $email"
        done
        wizard_ask "Challenge method (http/cloudflare)" "http" || return 1
        method="$WIZARD_ANSWER"
        [[ "$method" == http || "$method" == cloudflare ]] || {
            wizard_say "Method must be http or cloudflare."
            return 1
        }
    else
        [[ $? -eq 2 ]] && return 1
    fi
    wizard_say ""
    wizard_say "Summary:"
    wizard_say "  Domain:     $domain"
    wizard_say "  Type:       $type$([[ "$stub_custom" == true ]] && printf ' (custom stub, based on %s, extra: %s)' "$based_on" "$extra_kind")"
    [[ -n "$extra" ]] && wizard_say "  Extra:      $extra"
    [[ "$based_on" == proxy || "$based_on" == node ]] && wizard_say "  Websockets: $websockets"
    wizard_say "  Access log: $access_log_mode"
    wizard_say "  Error log:  $error_log_mode"
    wizard_say "  Logrotate compress: $logrotate_compress (global)"
    [[ "$based_on" == proxy || "$based_on" == node ]] && wizard_say "  X-Forwarded-For: $forwarded_for"
    [[ "$based_on" == proxy || "$based_on" == node ]] && wizard_say "  Local paths: ${local_paths:-none}"
    [[ "$based_on" == proxy || "$based_on" == node ]] && wizard_say "  Allow rules: ${allow_rules:-none}"
    [[ "$based_on" == proxy || "$based_on" == node ]] && wizard_say "  Intercept:  $intercept_errors, Max body: $max_body_size, Timeout: ${proxy_timeout}s"
    wizard_say "  WWW mode:   $www_mode"
    [[ -n "$index_files" ]] && wizard_say "  Index:      $index_files"
    [[ -n "$root_return" ]] && wizard_say "  Root return: $root_return"
    [[ -n "$charset_value" ]] && wizard_say "  Charset:    $charset_value"
    [[ -n "$error_pages" ]] && wizard_say "  Error pages: $(printf '%s' "$error_pages" | paste -sd';' -)"
    wizard_say "  Error snippet: $error_snippet"
    wizard_say "  Layout:     $layout${parent:+ (parent: $parent)}"
    wizard_say "  Enable:     $enable"
    wizard_say "  SSL:        $ssl${email:+ ($method, $email)}"
    if ! wizard_yes_no "Create this VHost now?" no; then
        wizard_say "Cancelled; nothing was written."
        return 1
    fi
    app_create_full "$domain" "$type" "$extra" "$parent" "$websockets" \
        "$enable" "$ssl" "$email" "$method" "$access_log_mode" "$forwarded_for" "$local_paths" "$error_log_mode" "$allow_rules" "$intercept_errors" "$max_body_size" "$proxy_timeout" "$logrotate_compress" "$layout"
}
