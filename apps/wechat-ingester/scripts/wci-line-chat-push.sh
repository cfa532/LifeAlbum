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

# 2b. Repair a torn WAL snapshot. iOS backs up LINE's WAL-mode SQLite files raw,
#     so a backup taken while LINE is mid-write is inconsistent: the main file's
#     header page count runs ahead of its body and the decrypted -wal is empty,
#     which SQLite reports as "database disk image is malformed" even though every
#     committed row is present in the main file. Rebuild a clean database from it
#     with SQLite's recovery and read that. The decrypt is byte-faithful; this
#     only reconciles the inconsistency iOS left in the snapshot, which is the
#     standard way to read an iOS WAL backup.
recover_if_torn() {
  local db="$1"
  sqlite3 "$db" 'PRAGMA schema_version;' >/dev/null 2>&1 && return 0
  log "$(basename "$db") is a torn WAL snapshot; recovering it…"
  local rec="$db.recovered"
  rm -f "$rec"
  sqlite3 "$db" .recover 2>/dev/null | sqlite3 "$rec" 2>/dev/null || true
  if sqlite3 "$rec" 'PRAGMA schema_version;' >/dev/null 2>&1; then
    mv -f "$rec" "$db"; rm -f "$db-wal" "$db-shm"
  else
    rm -f "$rec"; return 1
  fi
}
recover_if_torn "$line_db" || { log "could not recover Line.sqlite; nothing to push."; exit 1; }
[[ -n "$ug_db" ]] && { recover_if_torn "$ug_db" || { log "could not recover UnifiedGroup.sqlite; dropping it."; ug_db=""; }; }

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
