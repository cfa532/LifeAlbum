#!/bin/bash
# User-owned shell configuration, mode 600; never enable shell tracing here.
set -euo pipefail
umask 077
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
config="${WCI_CHAT_ENV:-$HOME/.wci-chat.env}"
if [[ ! -f "$config" ]]; then
    echo "WeChat backup configuration is missing: $config" >&2
    exit 1
fi
source "$config"
: "${WCI_OWNER:?Set WCI_OWNER in the configuration}"
: "${WCI_DBDIR:?Set WCI_DBDIR in the configuration}"
if [[ -n "${WCI_TOKEN_FILE:-}" ]]; then
    token_file="$WCI_TOKEN_FILE"
else
    : "${WCI_TOKEN:?Set WCI_TOKEN or WCI_TOKEN_FILE in the configuration}"
    private_state="${WCI_STATE:-$HOME/.lifealbum-wechat/chat}"
    mkdir -p "$private_state"
    chmod 700 "$private_state"
    token_file="$private_state/receiver-token"
    token_temp="$(mktemp "$private_state/.receiver-token.XXXXXX")"
    printf '%s\n' "$WCI_TOKEN" > "$token_temp"
    mv -f "$token_temp" "$token_file"
fi
# macOS records scoped app-data access against the signed app bundle. Keep the
# old path as a compatibility fallback for existing installations.
binary="${WCI_BIN:-$HOME/Applications/WeChat Backup.app/Contents/MacOS/wci}"
if [[ -z "${WCI_BIN:-}" && ! -x "$binary" ]]; then
    binary="$HOME/.local/bin/wci"
fi
capture_args=("$binary" chat-push)
if [[ "${1:-}" == "--scheduled" ]]; then capture_args+=(-scheduled); fi
exec "${capture_args[@]}" \
    -keys "${WCI_KEYS:-$HOME/.config/wxcli/config.json}" \
    -dbdir "$WCI_DBDIR" -owner "$WCI_OWNER" \
    -password-file "${WCI_PASSWORD_FILE:-$HOME/.wci-chat-password}" \
    -state "${WCI_STATE:-$HOME/.lifealbum-wechat/chat}" \
    -endpoint "${WCI_ENDPOINT:-http://127.0.0.1:18787/chat-ingest}" \
    -token-file "$token_file"
