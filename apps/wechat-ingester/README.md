# wechat-ingester

## Guided Mac installation

Open the signed **WeChat Backup.app**. It installs itself at the stable user
Applications path, then asks for the WeChat app/account, a backup name, access
file if needed, backup password, and LePan connection. It discovers WeChat and
WeChat2 separately from their bundle identifiers and uses their separate data
containers. Reusing an existing connection supports two WeChat accounts for the
same LePan user without another receiver or phone enrollment.

Each profile has private configuration, keys, encryption state, and a separate
capture launch agent under `~/.config/lepan-wechat/profiles/<id>/`. A shared
connection has one tunnel, not one competing tunnel per profile. Existing Mac
shell configuration is imported as literal data, never executed. Importing the
original account preserves its password and state; an active legacy capture is
not interrupted. Setup may be completed with the new profile paused. Neither
setup nor Resume turns on the account-wide phone switch. Native visibility is
local to each phone and does not reset that shared setting.

The user still grants macOS access, prepares/imports the local WeChat keys, and
establishes SSH host trust and sign-in. Setup does not change SIP or acquire keys.
New-node automatic receiver configuration currently supports running Linux nodes
with the bundled receiver and an existing SSH connection. It discovers the node
from its process and validates the invitation's node/user before reuse. It
does not replace a standalone receiver, another user's enrollment, or restart
Leither. An existing standalone receiver is reused through the Mac's existing
connection. Windows setup remains unsupported.

`wci setup` opens the same dialogs. The installed agents call
`wci backup --profile <id> --scheduled`; `wci chat-push` remains compatible.
For packaging, build the binary, assemble with `scripts/package-macos-wci.sh`,
and use the same Developer ID as the installed app. `--unsigned` assembles an
artifact for the owner to sign; the installer refuses an unverified signature.

## Deleting backed-up chats

Deleting a conversation from either native app records an account/archive
cutoff on the identity service and purges its existing message objects from the
live catalog. It never edits the WeChat source. Both phones use that cutoff for
chat lists, cached messages and attachment galleries. A later capture excludes
messages at or before the cutoff; new messages can bring the conversation back.

The receiver's authenticated `/chat-deletions` endpoint supplies capture
cutoffs. Manifests and staged uploads carry the deletion revision; the node
rejects stale captures at admission and commit, including already-accepted
ingress. Install the matching identity, receiver and Mac builds when deploying
this feature. The node stores only opaque chat identifiers/times, not keys or
chat text. Encrypted media packs may be shared by other conversations; deleting
a chat does not remove shared attachments still referenced elsewhere or
promise secure erasure of immutable historical content.

A repeatable, local ingester that turns a WeChat **desktop** install into a
durable, portable archive — conversations as text with their media attached —
and preserves media **before WeChat's own cleanup deletes it**. It is a
LifeDrive source: the output is plain files plus per-conversation JSON manifests
that LifeDrive can store and serve.

It runs **locally** on the machine that hosts WeChat desktop (macOS or Windows).
It uses **no network** and provides no server: it reads the local WeChat
container and writes a local archive.

## Why desktop, not phone / API

- **Phone**: WeChat exposes no usable export location (verified on iOS; it
  rejects third-party Files providers and demands physical external storage).
- **Developer platforms**: official/service accounts, mini programs, and even
  企业微信 session-archiving cannot read a user's *personal* chat history.
  Personal WeChat has no sanctioned API for your own history — by design.
- **Desktop**: stores chats locally. Media lives in plaintext files; message
  text lives in SQLCipher-encrypted databases. That is the only workable source.

So the flow is: run WeChat desktop, migrate history down from the phone
(迁移与备份), then run this ingester on that machine.

## What it produces

```
<archive>/
  media/<ab>/<sha256>.<ext>        content-addressed, de-duplicated media
  conversations/<hash(talker)>.json per-conversation manifest (messages + media)
<state>/
  <wxid>.highwater.json            incremental progress (resume point)
  keys.json                        cached SQLCipher key (0600) — see Security
```

Each run reads only messages newer than the stored high-water mark, resolves
each media message to its file on disk, decodes `.dat` images to real images,
copies the bytes into the archive (so they survive WeChat's cleanup), and
updates the manifests.

## Architecture

| Layer | Package | Status |
|------|---------|--------|
| Container discovery (macOS/Windows paths, account, version) | `internal/source` | done |
| Conversation↔folder mapping (`md5(talker)`) | `internal/talker` | done |
| `.dat` image decode (legacy single-XOR; keyed V1/V2 flagged) | `internal/media` | legacy done; keyed path TODO |
| Media resolution (message → file) | `internal/media` | done |
| Archive: content-addressed media + manifests | `internal/archive` | done |
| Incremental progress | `internal/state` | done |
| Key cache + acquisition | `internal/key` | cache done; chatlog invocation TODO |
| SQLCipher-4 decrypt (stdlib AES) | `internal/db/sqlcipher.go` | **done — verified vs sqlcipher 4.5.6** |
| Decrypted-DB read (SQLite CLI) | `internal/db/sqlite_cli.go` | done |
| Schema inspect (table/row/col dump) | `internal/db` `Inspect` | done |
| Conversation extraction (Go) | `internal/wechat` | **done — verified on the real 4.x schema** |
| In-process ZSTD | `github.com/klauspost/compress/zstd` (vendored) | done |
| Archive: content-addressed media + manifests | `internal/archive` | done |
| LePan attachment backup (IPFS links) | `internal/lepan` | interface done; upload wiring = next phase |
| CLI (`scan`/`extract`/`inspect`/`decrypt`/`ingest`/`status`/`deobfuscate`) | `main.go` | done |

### Extraction (done)

`internal/wechat.Extract` decrypts `contact.db` + every `message_*.db` with the
salt→key map (from wxkey's `~/.config/wxcli/config.json`), unions each
conversation's `Msg_<md5(talker)>` table across DBs, decompresses ZSTD
`message_content` in-process, resolves senders via `Name2Id` rowid + contact
display names, detects self-messages, and writes per-conversation manifests.
Run it:

```
wechat-ingester extract -keys ~/.config/wxcli/config.json \
  -dbdir <account>/db_storage -msgdir <account>/msg -owner <wxid> -archive OUT
```

Verified end-to-end against a synthetic encrypted database built to the
confirmed real schema (per-DB-key decrypt, ZSTD + plain text, rowid sender
resolution, self-detection, media typing), and the same logic is validated on
real data via `reference/extract_wechat4.py` (218 conversations, ~209k
messages). Runtime needs the `sqlite3` CLI; the module **vendors** its one
dependency so `go build -mod=vendor ./...` needs no network (safe on a node
behind the GFW).

### Decryption (done)

`DecryptToFile` implements SQLCipher-4 read decryption with Go stdlib only
(AES-256-CBC per 4096-byte page, IV at the start of the 80-byte reserve, salt
from the page-1 header). It is verified byte-for-byte against a known-key
database made with `sqlcipher` 4.5.6 (raw-key mode, exactly how WeChat keys its
DBs). Decrypted DBs are read with the `sqlite3` CLI (ships with macOS) to avoid
a cgo/module dependency.

### Key acquisition

The raw key is not on disk in recoverable form (confirmed empirically: 34k
candidate windows in `key_info.db`, zero HMAC matches), so it comes from the
running WeChat process via the vetted local helper **`wxkey`** (the maintained
successor to `chatlog`, which was removed under Tencent's DMCA notice). `wxkey`
supports WeChat 4.1.x on macOS Sequoia via a re-signed shadow WeChat + PBKDF
breakpoint; it needs a one-time SIP-disable and writes per-DB keys to
`~/.config/wxcli/config.json` — the salt→key map `extract` consumes.

### macOS privacy access for scheduled capture

`chat-push` captures locally cached owner, contact, group, and message sender
avatars, using the existing saved-key map. Each avatar is compressed to at most
200,000 bytes; there is no count or combined-size limit. Avatars are encrypted
in `avatars.json.enc`, independently of frequently updated chat metadata.
Missing avatars use placeholders and never prevent chat backup. No contact URL
is fetched.

The encrypted path also captures `msg/` originals, resolves current hardlink
metadata, and extracts cached voice payloads. Original `.dat` photos are always
preserved; a separate owner-only `image-key.json` under the account state adds
viewable previews without sending the image key to the node. See the
[user manual](../../docs/LEPAN_WECHAT_BACKUP_USER_MANUAL.md) for setup and reading.
New archives publish recent chat months and their required packs first, then
backfill older months, resuming against the node's live receipts. The computer
keeps an encrypted pack only until the node has committed the complete snapshot,
then removes its copy; `journal.json` records which packs are on the node and
stops their attachments being captured again. After that the node holds the only
copy of an attachment WeChat itself has deleted. `chat-verify` restores removed
packs while it runs. It reads back and checks every complete file;
`-month YYYY-MM` verifies a completed checkpoint before backfill finishes.

Routine `chat-push` reads the saved key map and the encrypted database files; it
does not attach to WeChat or acquire keys again. If macOS reports `operation
not permitted` opening `contact.db`, first check System Settings → Privacy &
Security → Files & Folders → WeChat Backup → WeChat. The user must enable that scoped
permission. Keep SIP enabled when repairing this file-access denial.

Package Mac builds as a real app bundle before installing them, using a
consistent Developer ID Application identity and signing identifier:

```sh
bash scripts/package-macos-wci.sh ./wci './WeChat Backup.app' \
    'Developer ID Application: <your identity>'
```

Install that bundle at `~/Applications/WeChat Backup.app`. The wrapper prefers
its native executable; an explicit `WCI_BIN` must point inside the installed
bundle too. The capture launch-agent template associates the job with bundle
ID `uk.inoku.wechat-ingester`. Preserve the bundle path, ID and signing identity
across upgrades. Register the installed bundle with Launch Services before
requesting access:

```sh
touch "$HOME/Applications/WeChat Backup.app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -f "$HOME/Applications/WeChat Backup.app"
```

The package includes the LePan avatar with a WeChat badge at the lower right.
Its PNG master is `assets/wechat-backup.png`; packaging generates the macOS icon
sizes and bundles the `.icns` before signing. Touch and re-register the installed
bundle after an update so macOS refreshes its cached icon.

A bare CLI can fail scoped app-data authorization on macOS
27 with `access requires indirect object have an associated app bundle`, even
when it has a valid Developer ID signature.

The default Go linker signature is ad hoc (`a.out`) and does not provide a
stable developer identity across builds. A stale privacy grant may need to be
removed and granted again after replacing an ad-hoc build. Packaging and signing
do not grant file access: the user still authorizes it in System Settings.
Reopen the settings panel after replacement so it displays the current executable.

### Remaining (next phase)

1. **Media backup to LePan** — resolve each media message's file, decode keyed
   `.dat` images, upload to the node, and fill `cid`/`lepan_url` via
   `internal/lepan.Backend`. The `.dat` decoder is **done** (`internal/wechat`
   `DecodeDatV4` + the `datdecode` command): WeChat 4.0/4.1 image `.dat`,
   AES-128-ECB header region (per-account 16-byte key + single-byte XOR tail,
   both from `wxkey image-key`) — verified on real 4.1.x files (JPEG/PNG out).
   **Media enumeration is done** too: `extract` (and the standalone `media`
   command) walk each conversation's `attach/<suffix>` tree, decode images,
   store JPEG/PNG directly, and store WeChat's proprietary **`wxgf`** originals
   as-is with their thumbnail decoded to a **JPEG preview** — recorded as a
   per-conversation media gallery (local filenames aren't in the message rows,
   so media is a gallery, not per-message). Verified on real data.
   **Node upload is implemented** (`internal/lepan.CLIBackend`): on the node it
   shells to the Leither binary (`ipfs add` → CID, `ipfs pin add <cid>`, `getvar
   hostid` for `?n=`) and fills each media entry's `cid`/`lepan_url` (and
   `preview_url` for wxgf). It is **off by default** — `extract`/`media` only
   touch the node when given `-leither <binary> [-node <id>]`; otherwise the
   backend is a no-op and the archive stays local/pending. Confirmed on a live
   gen8 run (CID + node id parsed; pin takes the bare CID).
   **wxgf → JPEG is implemented** (`internal/wechat/wxgf.go` + the `wxgf`
   command): WeChat's proprietary `wxgf` is a container whose pixels are HEVC
   (H.265) Annex-B; we locate the HEVC parameter-set start code (skipping the
   proprietary header without parsing it) and transcode the first frame to JPEG
   with `ffmpeg`. `extract`/`media` do this automatically when `ffmpeg` is on
   PATH (override/disable with `-ffmpeg`): the viewable JPEG becomes
   `archive_path` and the `wxgf` original is kept as `original_path` provenance;
   if `ffmpeg` is absent or a file can't be decoded, it falls back to the wxgf
   original plus the `_t` thumbnail JPEG preview. Verified end-to-end on an
   HEVC-backed fixture; a real-sample pass is pending a staged 4.1.x wxgf.
   **Hydrate is implemented**: `hydrate -msgdir <msg>` scans `attach` and lists,
   per conversation, images present only as `_t` thumbnails (CDN-only, not yet
   downloaded) so hydration is targeted and verifiable; `scripts/hydrate-wechat.
   applescript` drives WeChat desktop to load a chat's originals, after which
   `extract` (or `push`) picks them up. When a Mac is linked for agentic
   computer-use the same sweep can be driven live.
2. **Off-site transport + node ingest endpoint** — **done**
   (`internal/transport`, the `push` and `serve` commands). `push` (on the
   computer) packages the encrypted DBs + `msg/attach` + `keys.json` + owner/
   image-key meta into one gzip tar and POSTs it with a Bearer token; `serve`
   (on the node) token-checks, unpacks safely (path-traversal-safe, size-capped),
   runs the extractor with the LePan backend, and returns a JSON summary.
   `-dryrun` validates transport without `sqlite3`/`ffmpeg`. TLS is terminated by
   a Cloudflare Tunnel in front (deploy snippet in the design doc §4a). Verified
   end-to-end over loopback (auth, bundle layout, path-traversal containment).

`scan` and `deobfuscate` need no key. `extract`, `inspect` and `decrypt` need
the key map / key.

## WeChat 4.x schema (confirmed on a live 4.1.x account)

Verified against a real account: **218 conversations, ~209k messages**.

- Messages span **multiple files** (`message_0.db`, `message_1.db`, …); a
  conversation's `Msg_<md5(talker)>` table must be **unioned across all of
  them**. The suffix `md5(talker username)` is the **same hash** as the
  `msg/attach/<hash>/` media folder, linking a conversation to its media.
  Columns: `local_id`, `sort_seq` (high-water key), `create_time` (unix s),
  `local_type` (1 text, 3 image, 34 voice, 43 video, 49 appmsg/file,
  47 sticker, 10000 system; appmsg packs its subtype in the high 32 bits,
  e.g. 57<<32|49 is a quoted reply — manifests store `type` and `sub_type`,
  with the appmsg's title/des/announcement as `text`), `real_sender_id`, `status`, `message_content`
  (ZSTD when `WCDB_CT_message_content == 4`), `packed_info_data` (protobuf,
  media paths), `compress_content`, `WCDB_CT_source`.
- `Name2Id(user_name, …)`: sender resolves by **ROWID** —
  `real_sender_id == Name2Id.rowid`. `real_sender_id == 0`, or a rowid that
  maps to the owner wxid, means the message is self-sent.
- `contact.db` `contact(username, alias, nick_name, remark, …)` (snake_case):
  display priority `remark > nick_name > alias > username`.
- Each DB is keyed separately: the SQLCipher raw key is looked up by the DB's
  own salt (first 16 bytes) in wxkey's `~/.config/wxcli/config.json` map.
- Media: image/video refs come from the content XML (md5) and/or
  `packed_info_data`; files live under `msg/<kind>/…` keyed by `md5(talker)`.

## Attachment backup to LePan (the point of the archive)

The conversation text is the backup; each attachment becomes a **durable LePan
link** instead of a file WeChat will later purge. LePan/LifeDrive files are IPFS
content-addressed, so backing up an attachment is: add it to the user's Leither
node, read back its CID, and compose the link with no server round-trip —

```
https://lepan.org/ipfs/<cid>?name=<url-encoded-filename>&n=<node-id>
```

The add goes through LifeDrive's chunked upload API (`upload_begin` →
`upload_write` → `upload_commit`), which stages bytes in a scratch MiMei and
copies them into the drive; a `FilesStat` on the stored path returns the CID
(see `apps/lifedrive-server/upload_entries.go`, `ipfs_entries.go`, and
`docs/LIFEDRIVE_SHARED_LINKS.md`). This lives behind `internal/lepan.Backend`
so the ingester builds and runs with no live node — attachments are marked
`pending` (local copy retained) until a backend is configured, then flipped to
`backed_up` with a live `lepan_url`. Each manifest `MediaEntry` carries
`kind, original_name, sha256, archive_path, cid, lepan_url, backup_status`.

Image `.dat` files are the keyed V1/V2 format on 4.1.x, so decoding them to real
images before backup needs the image key (`wxkey image-key`); `msg/file` and
`msg/video` are already plaintext and back up directly. Images that decode to
WeChat's proprietary `wxgf` (HEVC-backed) are transcoded to a full-size JPEG
with `ffmpeg` before backup (see the remaining-work section); the original is
retained as provenance.

### Reference extractor

`reference/extract_wechat4.py` reads decrypted DBs and emits per-conversation
manifests. **Verified end-to-end on real decrypted databases**: ZSTD text
decompressed (CJK intact), senders resolved via `Name2Id` rowid + contact
display names, self-messages detected, `Msg_<md5>` tables matched to contacts,
and messages unioned across `message_0.db` + `message_1.db`.

## Usage

```
wechat-ingester scan                      # inventory: version, DBs, media on disk
wechat-ingester deobfuscate SRC OUTDIR    # decode .dat images (no key)
wechat-ingester ingest                    # full incremental run (needs key)
wechat-ingester status                    # archive + progress
wechat-ingester extract  -keys … -dbdir … -msgdir … -owner …   # decrypt + archive + media
wechat-ingester media    -msgdir … -suffix … -imageaes … -imagexor …  # one chat's media only
wechat-ingester wxgf     -in F.dat -out F.jpg -aeskey … -xor …  # wxgf → JPEG (needs ffmpeg)
wechat-ingester hydrate  -msgdir …        # list chats with thumbnail-only images
wechat-ingester push     -keys … -dbdir … -msgdir … -owner … -endpoint … -token …  # ship capture to node
wechat-ingester serve    -token … -archive … [-leither … -node …]   # node ingest endpoint
```

`extract`/`media`/`push`/`serve` take `-leither <bin> [-node <id>]` to back
attachments up to the node as durable `lepan.org/ipfs/<cid>` links; without it
the archive stays local and each media entry is marked `pending`.

SQLCipher 4 parameters for reference when wiring `db`: 4096-byte pages, 16-byte
per-DB salt from the header, PBKDF2-HMAC-SHA512, page HMAC verification; open a
**copy** of each `.db` together with its `-wal`/`-shm` siblings, read-only,
while WeChat is not writing.

## Security

The cached key decrypts all of the account's messages. It is stored mode `0600`
in a `0700` directory. On a shared machine, replace `FileStore` with a native
secure store (macOS Keychain / Windows DPAPI) behind the same `key.Provider`
interface. The ingester only ever reads your own account on your own machine.

[`chatlog`]: https://github.com/sjzar/chatlog
