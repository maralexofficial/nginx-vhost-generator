#!/usr/bin/env bash
# Sourced scenario fragment; setup lives in the entry test.

# --- Parsing, environment precedence and conflicts -------------------

init_case
nvm_channel_parse_args --allow-downgrade
nvm_channel_normalize
assert_eq "$NVM_RELEASE_CHANNEL" stable 'default channel is stable'
if nvm_channel_selection_is_explicit; then
    fail 'default selection must not count as explicit'
fi
assert_eq "${NVM_CHANNEL_REMAINING_ARGS[*]}" '--allow-downgrade' \
    'unknown arguments are passed through'

reset_case
export NVM_CHANNEL=dev NVM_VERSION=v0.3.1
nvm_channel_init
nvm_channel_parse_args --channel stable --version v0.4.0
nvm_channel_normalize
assert_eq "$NVM_RELEASE_CHANNEL" stable 'CLI channel wins over env'
assert_eq "$NVM_RELEASE_VERSION_PIN" 0.4.0 'CLI version wins over env'

reset_case
export NVM_REF=feature/test
nvm_channel_init
nvm_channel_normalize
assert_eq "$NVM_RELEASE_CHANNEL" dev 'NVM_REF selects the dev channel'
assert_eq "$NVM_RELEASE_REF" feature/test 'NVM_REF value is kept'

expect_normalize_fail() {
    local label="$1"
    shift
    if ( reset_case; eval "$1"; nvm_channel_init; shift; nvm_channel_parse_args "$@"; nvm_channel_normalize ) \
        >"$TEST_ROOT/normalize.out" 2>"$TEST_ROOT/normalize.err"; then
        fail "$label should be refused"
    fi
}
expect_normalize_fail 'invalid channel' ':' --channel nightly
expect_normalize_fail 'invalid version' ':' --version v0.4
expect_normalize_fail 'dev version pin' ':' --version v0.4.0-dev
expect_normalize_fail 'version with dev channel' ':' --channel dev --version v0.4.0
expect_normalize_fail 'ref with stable channel' 'export NVM_REF=main' --channel stable
expect_normalize_fail 'invalid repo' 'export NVM_REPO=not-a-repo'
expect_normalize_fail 'invalid ref' 'export NVM_REF=../main'
if ( init_case; nvm_channel_parse_args --channel ) >/dev/null 2>&1; then
    fail '--channel without a value should be refused'
fi
if ( init_case; nvm_channel_parse_args --version= ) >/dev/null 2>&1; then
    fail 'empty --version= should be refused'
fi
if ( init_case; nvm_channel_parse_args --channel= ) >/dev/null 2>&1; then
    fail 'empty --channel= should be refused'
fi

# --- Repository slug derivation from the clone origin ----------------

slug_case() {
    local origin="$1" expected="$2" label="$3"
    reset_case
    MOCK_GIT_ORIGIN="$origin"
    MOCK_GIT_EXIT=0
    nvm_channel_init "$TEST_ROOT"
    assert_eq "$NVM_RELEASE_REPO" "$expected" "$label"
}
slug_case 'https://github.com/somefork/nginx-vhost-generator' \
    'somefork/nginx-vhost-generator' 'https origin slug is derived'
slug_case 'https://github.com/somefork/nginx-vhost-generator.git' \
    'somefork/nginx-vhost-generator' 'https origin with .git suffix'
slug_case 'git@github.com:somefork/nginx-vhost-generator.git' \
    'somefork/nginx-vhost-generator' 'scp-style ssh origin slug is derived'
slug_case 'git@github-maralex:somefork/nginx-vhost-generator.git' \
    'somefork/nginx-vhost-generator' 'ssh alias host origin slug is derived'
slug_case 'ssh://git@github.com-maralex/somefork/nginx-vhost-generator.git' \
    'somefork/nginx-vhost-generator' 'ssh:// alias host origin slug is derived'
slug_case 'https://github.com/somefork/other-project.git' \
    'maralexofficial/nginx-vhost-generator' \
    'unrelated repository origin falls back to the default'
slug_case 'https://example.com/somefork/nginx-vhost-generator.git' \
    'maralexofficial/nginx-vhost-generator' \
    'non-GitHub https origin falls back to the default'
slug_case 'not a url' \
    'maralexofficial/nginx-vhost-generator' \
    'unparseable origin falls back to the default'

# Dev-channel origin identity: exact slug, SSH aliases accepted.
origin_case() {
    local origin="$1" expected="$2" label="$3"
    init_case
    if nvm_channel_origin_is_this_project "$origin"; then
        assert_eq accept "$expected" "$label"
    else
        assert_eq refuse "$expected" "$label"
    fi
}
origin_case 'git@github.com:maralexofficial/nginx-vhost-generator.git' \
    accept 'github.com scp origin is this project'
origin_case 'git@github-maralexofficial-nginx-vhost-generator:maralexofficial/nginx-vhost-generator.git' \
    accept 'deploy-key SSH alias origin is this project'
origin_case 'github-maralexofficial-nginx-vhost-generator:maralexofficial/nginx-vhost-generator' \
    accept 'bare SSH alias origin is this project'
origin_case 'ssh://git@github-maralexofficial-nginx-vhost-generator/maralexofficial/nginx-vhost-generator.git' \
    accept 'ssh:// alias origin is this project'
origin_case 'https://github.com/maralexofficial/nginx-vhost-generator.git' \
    accept 'https origin is this project'
origin_case '/srv/mirrors/nginx-vhost-generator.git' \
    accept 'local path mirror stays operator-configured'
origin_case 'git@github-maralexofficial-nginx-vhost-generator:somefork/nginx-vhost-generator.git' \
    refuse 'alias origin with foreign owner is refused'
origin_case 'git@github.com:maralexofficial/other-project.git' \
    refuse 'origin with foreign repository is refused'
origin_case 'git@github.com:maralexofficial/nginx-vhost-generator-extra.git' \
    refuse 'origin with suffixed repository name is refused'
origin_case 'https://example.com/maralexofficial/nginx-vhost-generator.git' \
    refuse 'non-GitHub https origin is refused'
origin_case 'https://github.com.evil.example/maralexofficial/nginx-vhost-generator.git' \
    refuse 'lookalike github host is refused'

# Explicit NVM_REPO always wins over the clone origin.
reset_case
export NVM_REPO='explicit-owner/nginx-vhost-generator'
MOCK_GIT_ORIGIN='git@github.com:somefork/nginx-vhost-generator.git'
MOCK_GIT_EXIT=0
nvm_channel_init "$TEST_ROOT"
assert_eq "$NVM_RELEASE_REPO" 'explicit-owner/nginx-vhost-generator' \
    'explicit NVM_REPO wins over the clone origin'

# No clone / no origin: documented default.
reset_case
nvm_channel_init "$TEST_ROOT"
assert_eq "$NVM_RELEASE_REPO" 'maralexofficial/nginx-vhost-generator' \
    'no clone falls back to the documented default'

# --- Local source detection ------------------------------------------

local_tree="$TEST_ROOT/local-tree"
mkdir -p "$local_tree/bin" "$local_tree/bootstrap"
for f in bin/nginx-vhost-generator .env.example VERSION install.sh \
    update.sh migrate.sh uninstall.sh bootstrap/release-channel.sh \
    bootstrap/release-fetch.sh bootstrap/release-dev-clone.sh; do
    printf 'fixture\n' > "$local_tree/$f"
done
init_case
nvm_channel_normalize
assert_eq "$(nvm_channel_local_source_root "$local_tree/install.sh")" \
    "$local_tree" 'local checkout is detected without a selection'
assert_eq "$(nvm_channel_local_source_root "$local_tree/update.sh" "$local_tree")" \
    '' 'installed tree never counts as its own update source'
assert_eq "$(nvm_channel_local_source_root '')" '' \
    'piped entrypoint has no local source'
init_case
nvm_channel_parse_args --channel stable
nvm_channel_normalize
assert_eq "$(nvm_channel_local_source_root "$local_tree/install.sh")" '' \
    'explicit stable selection overrides the local checkout'

