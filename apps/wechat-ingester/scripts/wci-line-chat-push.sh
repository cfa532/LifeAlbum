#!/bin/bash
# Scheduled LINE Tier-2 chat backup for the launchd agent (Option A: reuse the
# existing Finder backup, no second copy). It decrypts LINE's data out of the
# iPhone's encrypted MobileSync backup and pushes the chat archive to the node.
#
# The decrypt runs through the Full-Disk-Access-granted "LINE Backup.app" wci
# binary (`wci line-decrypt`), so MobileSync can be read unattended without
# granting python any disk access. The push and the media-metadata step read
# only the decrypted output (a normal folder), so they need no special access.
#
# Honors the phone's "Back up LINE" switch (/LINE/control.json): when the switch
# is off or the node is unreachable, it does nothing. Freshness comes from
# Finder — keep "Back up this iPhone to this Mac" on, so a new backup lands
# whenever the phone is connected; this job then syncs it to the node.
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
: "${LINE_OUT_DIR:?set LINE_OUT_DIR}"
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

# 1. Cheap gate first: honor the Back up LINE switch before any heavy work.
line_control="${endpoint%/chat-ingest}/line-control"
token="$(cat "$token_file")"
state="$(curl -sS -q --noproxy '*' -m 20 -H "Authorization: Bearer $token" "$line_control" || true)"
case "$state" in
  *'"backup":true'*) : ;;
  *) log "Back up LINE is off (or node unreachable); nothing to do."; exit 0 ;;
esac

[[ -f "$LINE_BACKUP_DIR/Manifest.plist" ]] || { log "no backup at $LINE_BACKUP_DIR; nothing to do."; exit 0; }

# 2. Decrypt LINE's data out of the existing backup (FDA'd binary reads MobileSync).
rm -rf "$LINE_OUT_DIR"; mkdir -p "$LINE_OUT_DIR"
log "decrypting LINE data from the iPhone backup…"
"$binary" line-decrypt -backup "$LINE_BACKUP_DIR" -password-file "$LINE_BACKUP_PW_FILE" -out "$LINE_OUT_DIR"

line_db=""; ug_db=""
for f in "$LINE_OUT_DIR/"*Messages__Line.sqlite; do [[ -f "$f" ]] && line_db="$f"; done
for f in "$LINE_OUT_DIR/"*Messages__UnifiedGroup.sqlite; do [[ -f "$f" ]] && ug_db="$f"; done
[[ -n "$line_db" ]] || { log "no Line.sqlite in backup; nothing to push."; exit 0; }

# 2b. Only push a consistent snapshot. iOS backs up LINE's WAL-mode SQLite files
#     raw and non-atomically, so a backup taken while LINE is writing is torn: the
#     main file's header page count runs ahead of its body with an empty -wal, so
#     SQLite reports the database "malformed" and whole tables the snapshot missed
#     are simply gone — notably ZUSER, which supplies every 1:1 chat's name and
#     avatar. Those pages are absent from the backup, so no recovery can rebuild
#     them, and pushing the partial archive would overwrite the good names and
#     avatars already on the node with blanks. So when the snapshot is torn we
#     keep the last good archive and wait for a consistent backup — which iOS can
#     copy whole once LINE is idle/quit at backup time and its database has
#     checkpointed.
line_consistent() {
  local db="$1" users ones
  sqlite3 "$db" 'PRAGMA schema_version;' >/dev/null 2>&1 || return 1
  users=$(sqlite3 "$db" 'select count(*) from ZUSER where ZMID is not null;' 2>/dev/null) || return 1
  ones=$(sqlite3 "$db" "select count(*) from ZCHAT where ZMID glob 'u*';" 2>/dev/null) || return 1
  # Direct chats present but no contacts at all means the snapshot lost ZUSER.
  [ "${ones:-0}" -gt 0 ] && [ "${users:-0}" -eq 0 ] && return 1
  return 0
}
if ! line_consistent "$line_db"; then
  log "LINE backup snapshot is torn (contacts missing); keeping the last good archive. Retake the backup with LINE fully quit so its database checkpoints."
  exit 0
fi
# A torn optional group DB is dropped rather than failing the whole push.
[[ -n "$ug_db" ]] && ! sqlite3 "$ug_db" 'PRAGMA schema_version;' >/dev/null 2>&1 && ug_db=""

# 3. Media metadata (file names/sizes). Pure stdlib python reading the decrypted
#    DB only — no Full Disk Access, no third-party packages.
meta="$LINE_OUT_DIR/line_media_meta.json"
"$python" -I "$LINE_SCRIPTS_DIR/line_media_meta.py" "$line_db" > "$meta"

# 4. Build + push the chat archive. line-chat-push re-checks the switch itself.
log "pushing LINE chat archive…"
exec "$binary" line-chat-push \
  -db "$line_db" \
  ${ug_db:+-ug "$ug_db"} \
  -thumbs "$LINE_OUT_DIR/thumbs" \
  -meta "$meta" \
  -files "$LINE_FILES_DIR" \
  -owner line \
  -password-file "$LINE_CHAT_PW_FILE" \
  -endpoint "$endpoint" \
  -token-file "$token_file"
