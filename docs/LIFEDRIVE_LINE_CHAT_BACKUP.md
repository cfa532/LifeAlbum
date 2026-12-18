# LINE chat backup (Tier-2)

Back up LINE conversations — messages, 1:1 contact names and avatars, and
user-exported file attachments — from a Mac and read them in LePan. This is the
Tier-2 successor to the retired [Tier-1 media archive](LIFEDRIVE_LINE_MEDIA.md),
which kept files but could not attribute them to a chat.

Last updated 2026-12-19.

## Architecture

Unlike WeChat backup (which reads WeChat's **live** Mac database), LINE backup
reads LINE's data out of the **iPhone's encrypted MobileSync backup** on the Mac.
Nothing reads LINE's own Mac database (see "Mac database" below for why).

```
iPhone  --(encrypted Wi-Fi backup)-->  private snapshot on the Mac
   Mac:  wci line-decrypt  (FDA'd binary)  ->  decrypted Line.sqlite + thumbs
         line_media_meta.py (file names/sizes)
         wci line-chat-push  ->  local receiver :18787  ->  node backup area
```

- **Decrypt** (`internal/line/decrypt.go`, `wci line-decrypt`): a Go port of the
  iOS backup decryptor (double PBKDF2 → RFC 3394 key unwrap → AES-CBC Manifest.db
  and per-file). Runs through the Full-Disk-Access-granted `LINE Backup.app`
  binary so MobileSync can be read unattended. Reads the iPhone backup-encryption
  password from a user-owned mode-600 file.
- **Extract + push** (`internal/line/chat.go`, `wci line-chat-push`): reads the
  decrypted `Line.sqlite`, builds a per-conversation encrypted archive, and sends
  it to the node through the shared `chatarchive` pipeline. Names/avatars come
  from `ZUSER` (`ZCUSTOMNAME`/`ZADDRESSBOOKNAME`/`ZNAME` and `ZPICTUREURL`, the
  latter fetched from LINE's public CDN `obs.line-scdn.net/<path>/preview`);
  messages from `ZMESSAGE`; group names from `ZUNIFIEDGROUP`.
- **Schedule** — The Mac mini runs `com.inoku.wci-line-chat-push` at login and
  hourly. It reads the phone's Back up LINE switch before capturing. An
  unavailable node or a disabled switch leaves any pending backup alone.

The on/off switch and chat reader exist in both apps (iOS Synced LINE section;
Android LINE card), mirroring WeChat.

## Automatic Wi-Fi backup

1. Pair the iPhone with the Mac by cable. In Finder, select the phone, open
   General, enable Show this iPhone when on Wi-Fi and click Apply. Keep local
   backup encryption enabled with the existing password. Disconnect USB and
   keep the iPhone on the same network. Approve any prompts on the phone.
2. Install the Homebrew `libimobiledevice` tools and the signed LINE helper.
   Keep the existing private `~/.wci-line-chat.env`. The Wi-Fi job uses the last
   component of `LINE_BACKUP_DIR` solely to identify the paired device.
3. Install `scripts/line_wifi.py` alongside `line_media_meta.py` in
   `LINE_SCRIPTS_DIR`. The launch agent runs
   `/bin/bash ~/.local/bin/wci-line-chat-push.sh --wifi` with an absolute
   script path, `RunAtLoad` enabled and `StartInterval` set to 3600.
   Running the driver without arguments still imports an existing Finder
   backup and leaves it in place.

The job uses `idevicebackup2` in network mode. It needs space for a fresh
encrypted phone backup on each cycle. It stops capture if free space drops
to 10 GiB. Only the LINE archive goes to the node. The full phone backup
under `~/.lifealbum-line/wifi/snapshot/` stays on the Mac until confirmation.
This temporary copy cannot serve as a permanent device restore point.

The job checks the device ID, completed snapshot status and encryption before
extracting LINE. It uses private temporary storage for the decrypted database.
After the helper confirms the final upload, the job compares the message and
file counts and asks the receiver to check the same manifest against the
catalog again. A successful exit alone is insufficient. Only a confirmed
snapshot with no outstanding files is eligible for deletion. If the upload
fails, the next run retries that snapshot before starting another capture.
The phone, Finder backups, credentials, contact cache and archive state are
outside the cleanup directory.

## What works

- **Messages** sync reliably from every backup, including torn ones (see below).
- **Group chat names** (from `ZUNIFIEDGROUP`, which survives).
- **1:1 contact names and avatars** — once a *consistent* backup has seeded the
  contacts cache. After that they persist across subsequent (torn) backups.
- **File attachments**: matched to their message by **byte size** (the file name
  the OS gives an export is unreliable); the user exports a file from LINE into
  `~/Downloads`, and the next run attaches it.
- **On/off + reader** in both iOS and Android; file transfer stays off the cloud
  gateway per the project's node-transfer rules.

## What does not work / known gaps

- **The user's own avatar** is not captured. `ZUSER` holds *contacts*; the self
  profile picture is stored separately by LINE (account/settings, not in the
  message databases we extract) — confirmed absent from every decrypted store.
  Adding it would mean sourcing the self picture URL (likely a preferences plist),
  a new extractor field, and a display change in both apps. Deferred as cosmetic
  (it is only the owner's picture next to the owner's own messages). 2026-11-30.
- **Contacts depend on a consistent backup to seed.** Until one lands, 1:1 names
  and avatars are blank (messages still sync). See the WAL-tearing learning below.
- **Mac database is not usable** (encrypted). See below.

## Key learnings

### iOS tears LINE's WAL-mode database

LINE's `Line.sqlite` is SQLite in **WAL** mode. iOS backs up the database files
**raw and non-atomically**, so a backup taken while LINE has uncommitted WAL
pages (i.e. recently active) is **torn**: the main file's header page-count runs
ahead of its body, the `-wal` is backed up empty (0 bytes), and the trailing
pages the snapshot misses are simply gone. SQLite reports the result as
`database disk image is malformed`.

- The trailing pages hold **`ZUSER` (contacts)** — the source of every 1:1 name
  and avatar. Messages (`ZMESSAGE`) and the chat list (`ZCHAT`) live in earlier
  pages and survive, so `sqlite3 .recover` salvages messages but yields an empty
  `ZUSER`.
- **No local recovery can rebuild pages that are not in the backup.** `.recover`
  and patching the header page-count both fail for `ZUSER` (its b-tree references
  pages 382–403 that the backup never captured).
- **A consistent snapshot requires LINE to have checkpointed.** None of these
  forces it: force-quit, reboot, leaving LINE idle, or running LINE's own in-app
  cloud backup. All were tried on 2026-11-30 and still produced torn snapshots.
  The one historical success (2026-11-28) was a lucky checkpoint moment.
- **Deleting + reinstalling LINE on the iPhone works.** A fresh install builds a
  new, small `Line.sqlite` that checkpoints cleanly, so the backup taken right
  after (contacts re-downloaded from LINE's servers) is consistent, with `ZUSER`
  fully populated. This seeds the cache and restores names/avatars. History is
  restorable from LINE's own cloud backup if the user ran it with a PIN; treat it
  as the re-seed procedure if names ever drift.

### Do not push a torn snapshot blindly

An early fix ran `sqlite3 .recover` and pushed the result; because the recovered
archive had **no contacts**, it **overwrote** the node's good names/avatars with
blanks. Lesson: a torn iOS backup is bad input from the service (iOS), not our
bug to patch over — do not push a degraded archive that destroys good data.

### Design: consistency gate + contacts cache + message recovery

The driver (`scripts/wci-line-chat-push.sh`) now:

1. **Consistency check** (`line_consistent`): the snapshot is "good" when
   `PRAGMA schema_version` succeeds and `ZUSER` has rows while 1:1 chats exist.
2. **Consistent snapshot** → push it and **dump `ZUSER` to a cache**
   (`~/.lifealbum-line/cache/zuser.sql`) for later torn backups.
3. **Torn snapshot** → `sqlite3 .recover` the messages, and **overlay the cached
   `ZUSER`** when present (its `Z_PK` is stable, so `ZMESSAGE.ZSENDER` still
   resolves). Push. Without a cache yet, push messages with whatever the recovery
   holds so recent messages still sync.

Because every consistent backup refreshes the cache, once names are known they
are restored on every later torn backup and are never clobbered. Commits:
`a1a2f28` (`.recover`, wrong) → `b645458` (gate) → `f94ff98` (cache overlay) →
`efca930` (recover-and-sync messages on torn snapshots).

### Mac database is SQLCipher-encrypted (not usable)

LINE for Mac keeps a complete live database at
`~/Library/Containers/jp.naver.line.mac/Data/Library/Containers/jp.naver.line/Data/db/<hash>.edb`
(plus a real `-wal` on disk, unlike the iPhone backup). It is **SQLCipher**: the
100-byte SQLite header is left plaintext (patching the 16-byte magic lets the
header parse, but `.tables` is empty because the b-tree pages are encrypted). The
decryption key is held by LINE in the macOS Keychain or derived from account
secrets; extracting it is a real reverse-engineering effort. Investigated and
**deferred** 2026-11-30. The container is also TCC-protected (readable only by an
FDA process). The only plaintext SQLite in that folder is sticker metadata.

## Operational notes

- **Re-seed names/avatars**: delete + reinstall LINE on the iPhone, log in, let
  contacts sync, then back up the iPhone to the Mac. The next run seeds the cache.
- **Trigger a run now**: `launchctl kickstart gui/$(id -u)/com.inoku.wci-line-chat-push`
  — do NOT add `-k` while one is running (it SIGTERMs mid-commit). A run can take
  more than a minute for the node commit. In Wi-Fi mode check
  `~/Library/Logs/wci-line-chat-push.log` for the node confirmation followed
  by `Removed this job's confirmed local iPhone backup.`
- **Full Disk Access**: only the signed `LINE Backup.app` binary has it; running
  the decrypt from a non-FDA shell fails on MobileSync. The user's Terminal has
  FDA; the agent path proves the bundle's FDA.
- **Secrets**: `~/.lifealbum-line/backup-password` and `.../chat-password`
  (mode 600, user-created). Never in the repo, never printed.
