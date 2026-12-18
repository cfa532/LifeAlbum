#!/bin/bash
# No arguments: import an existing encrypted Finder backup, without deleting it.
# --wifi: own the capture, retry, node verification and cleanup via line_wifi.py.
#
# The decrypt runs through the Full-Disk-Access-granted "LINE Backup.app" wci
# binary (`wci line-decrypt`), so MobileSync can be read unattended without
# granting python any disk access. The push and the media-metadata step read
# only the decrypted output (a normal folder), so they need no special access.
#
# Honors the phone's "Back up LINE" switch (/LINE/control.json): when the switch
# is off or the node is unreachable, it does nothing.
#
# Secrets are read from user-owned files (mode 600); this script never contains
# or prints them:
#   LINE_BACKUP_PW_FILE  the iPhone backup-encryption password (to decrypt)
#   LINE_CHAT_PW_FILE    the chat-backup password (to encrypt the archive)
set -euo pipefail
umask 077
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
config="${WCI_LINE_CHAT_ENV:-$HOME/.wci-line-chat.env}"
[[ -f "$config" ]] || { echo "LINE chat config missing: $config" >&2; exit 1; }
# shellcheck disable=SC1090
source "$config"

: "${LINE_BACKUP_DIR:?set LINE_BACKUP_DIR (…/MobileSync/Backup/<udid>)}"
: "${LINE_SCRIPTS_DIR:?set LINE_SCRIPTS_DIR}"
: "${LINE_BACKUP_PW_FILE:?set LINE_BACKUP_PW_FILE}"
: "${LINE_CHAT_PW_FILE:?set LINE_CHAT_PW_FILE}"
: "${LINE_FILES_DIR:=$HOME/Downloads}"
endpoint="${LINE_ENDPOINT:-http://127.0.0.1:18787/chat-ingest}"
token_file="${LINE_TOKEN_FILE:-$HOME/.lifealbum-line/receiver-token}"
# Must be the FDA-granted bundle binary so line-decrypt can read MobileSync.
binary="${WCI_BIN:-$HOME/Applications/LINE Backup.app/Contents/MacOS/wci}"
python="${LINE_PYTHON:-/usr/bin/python3}"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }

# Pass paths only. Keep the receiver token out of command lines and logs.
extra=(-token-file "$token_file")
case "${1:-}" in
  --wifi)
    exec "$python" -I "$LINE_SCRIPTS_DIR/line_wifi.py" "$0" "${LINE_BACKUP_DIR%/}" "$endpoint" "$token_file"
    ;;
  --snapshot)
    # Private, fresh scratch directory supplied by line_wifi.py. Never remove
    # anything at the configured Finder path, even on a failed retry.
    LINE_BACKUP_DIR=$2
    LINE_OUT_DIR="$3/decrypted"
    mkdir "$LINE_OUT_DIR"
    extra+=(-out "$3/archive")
    ;;
  "")
    line_control="${endpoint%/chat-ingest}/line-control"
    state="$(printf 'Authorization: Bearer %s\n' "$(cat "$token_file")" |
      curl -q -fsS --noproxy '*' -m 20 -H @- "$line_control")"
    case "$state" in
      *'"backup":true'*) : ;;
      *) log "Back up LINE is off."; exit 0 ;;
    esac
    [[ -f "$LINE_BACKUP_DIR/Manifest.plist" ]] || { log "Finder backup unavailable."; exit 0; }
    LINE_OUT_DIR="$(mktemp -d "$HOME/.lifealbum-line/import.XXXXXXXX")"
    trap 'rm -rf -- "$LINE_OUT_DIR"' EXIT
    ;;
  *) log "Unknown backup mode."; exit 2 ;;
esac

# 2. Extract LINE only, leaving the encrypted input untouched.
log "decrypting LINE data from the iPhone backup…"
"$binary" line-decrypt -backup "$LINE_BACKUP_DIR" -password-file "$LINE_BACKUP_PW_FILE" -out "$LINE_OUT_DIR"

line_db=""; ug_db=""
for f in "$LINE_OUT_DIR/"*Messages__Line.sqlite; do [[ -f "$f" ]] && line_db="$f"; done
for f in "$LINE_OUT_DIR/"*Messages__UnifiedGroup.sqlite; do [[ -f "$f" ]] && ug_db="$f"; done
[[ -n "$line_db" ]] || { log "no Line.sqlite in backup; nothing to push."; exit 0; }

# 2b. Keep names/avatars across torn backups with a contacts cache. iOS backs up
#     LINE's WAL-mode SQLite non-atomically, so a backup taken while LINE is active
#     is torn: the trailing pages it misses hold ZUSER (contacts) — the source of
#     every 1:1 chat's name and avatar — while messages (ZMESSAGE) and the chat
#     list (ZCHAT) survive in earlier pages. A consistent snapshot only occurs once
#     LINE has checkpointed (idle time; not on force-quit). So on a consistent
#     snapshot we push it and refresh the contacts cache; on a torn one we recover
#     the messages and overlay the cached contacts, so names and avatars persist
#     while messages stay current. With no cache yet (no consistent backup seen),
#     skip rather than push blanks that would overwrite the node's good data.
cache_dir="$HOME/.lifealbum-line/cache"; mkdir -p "$cache_dir"
zuser_cache="$cache_dir/zuser.sql"

line_consistent() {
  local db="$1" users ones
  sqlite3 "$db" 'PRAGMA schema_version;' >/dev/null 2>&1 || return 1
  users=$(sqlite3 "$db" 'select count(*) from ZUSER where ZMID is not null;' 2>/dev/null) || return 1
  ones=$(sqlite3 "$db" "select count(*) from ZCHAT where ZMID glob 'u*';" 2>/dev/null) || return 1
  # Direct chats present but no contacts at all means the snapshot lost ZUSER.
  [ "${ones:-0}" -gt 0 ] && [ "${users:-0}" -eq 0 ] && return 1
  return 0
}

if line_consistent "$line_db"; then
  # Complete contacts this time: refresh the cache for future torn backups.
  if sqlite3 "$line_db" ".dump ZUSER" > "$zuser_cache.tmp" 2>/dev/null && [ -s "$zuser_cache.tmp" ]; then
    mv -f "$zuser_cache.tmp" "$zuser_cache"
  else
    rm -f "$zuser_cache.tmp"
  fi
else
  log "snapshot torn; recovering messages…"
  rec="$line_db.recovered"; rm -f "$rec"
  sqlite3 "$line_db" .recover 2>/dev/null | sqlite3 "$rec" 2>/dev/null || true
  if ! sqlite3 "$rec" 'PRAGMA schema_version;' >/dev/null 2>&1; then
    rm -f "$rec"; log "recovery failed; keeping the last good archive."; exit 0
  fi
  # Overlay cached contacts when we have them, so names/avatars persist across
  # torn snapshots (ZUSER.Z_PK is stable, so ZMESSAGE.ZSENDER still resolves).
  # Once any consistent backup has seeded the cache, every later torn backup
  # restores the same names, so names are never clobbered. Without a cache yet,
  # push messages with whatever contacts the recovery holds, so recent messages
  # still sync; the node keeps unchanged conversation files either way.
  if [ -s "$zuser_cache" ]; then
    sqlite3 "$rec" 'DROP TABLE IF EXISTS ZUSER;' 2>/dev/null
    sqlite3 "$rec" < "$zuser_cache" 2>/dev/null
  fi
  mv -f "$rec" "$line_db"; rm -f "$line_db-wal" "$line_db-shm"
fi
# A torn optional group DB is dropped rather than failing the whole push.
[[ -n "$ug_db" ]] && ! sqlite3 "$ug_db" 'PRAGMA schema_version;' >/dev/null 2>&1 && ug_db=""

if [[ "${1:-}" == --snapshot ]]; then
  # A successful .recover can still have produced an empty database.
  count="$(sqlite3 -readonly "$line_db" 'SELECT count(*) FROM ZMESSAGE JOIN ZCHAT ON ZCHAT.Z_PK=ZMESSAGE.ZCHAT WHERE length(ZCHAT.ZMID)>0;')"
  [[ "$count" =~ ^[1-9][0-9]*$ ]] || { log "No readable LINE messages."; exit 1; }
  printf '%s\n' "$count" > "$3/message-count"
fi

# 3. Media metadata (file names/sizes). Pure stdlib python reading the decrypted
#    DB only — no Full Disk Access, no third-party packages.
meta="$LINE_OUT_DIR/line_media_meta.json"
"$python" -I "$LINE_SCRIPTS_DIR/line_media_meta.py" "$line_db" > "$meta"

# 4. Build + push the chat archive. line-chat-push re-checks the switch itself.
log "pushing LINE chat archive…"
"$binary" line-chat-push \
  -db "$line_db" \
  ${ug_db:+-ug "$ug_db"} \
  -thumbs "$LINE_OUT_DIR/thumbs" \
  -meta "$meta" \
  -files "$LINE_FILES_DIR" \
  -owner line \
  -password-file "$LINE_CHAT_PW_FILE" \
  -endpoint "$endpoint" \
  "${extra[@]}"
