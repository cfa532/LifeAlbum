# wechat-ingester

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
| Message/contact queries | `internal/db` `store` | pending real-schema confirm |
| Orchestration | `internal/pipeline` | scan + ingest loop done |
| CLI (`scan`/`inspect`/`decrypt`/`ingest`/`status`/`deobfuscate`) | `main.go` | done |

### Decryption (done)

`DecryptToFile` implements SQLCipher-4 read decryption with Go stdlib only
(AES-256-CBC per 4096-byte page, IV at the start of the 80-byte reserve, salt
from the page-1 header). It is verified byte-for-byte against a known-key
database made with `sqlcipher` 4.5.6 (raw-key mode, exactly how WeChat keys its
DBs). Decrypted DBs are read with the `sqlite3` CLI (ships with macOS) to avoid
a cgo/module dependency.

### The two remaining points

1. **`internal/key/chatlog.go`** — the raw 32-byte key is not on disk in
   recoverable form (confirmed empirically: 34k candidate windows in
   `key_info.db`, zero HMAC matches), so it must come from the running WeChat
   process. It is obtained there by the vetted local helper [`chatlog`]; the
   thin wrapper is pinned on first run.
2. **`store.Contacts` / `store.MessagesSince`** — the extraction logic is proven
   in `reference/extract_wechat4.py` against the real 4.x schema (below). The Go
   port lands on a networked build because it needs an in-process ZSTD decoder
   (`github.com/klauspost/compress/zstd`); it mirrors the reference exactly. The
   only runtime gate is the key.

`scan` and `deobfuscate` need no key. `inspect` and `decrypt` need the key and
confirm the schema / prove the decrypt on real data.

## WeChat 4.x schema (confirmed)

- `message_0.db` (and `biz_message_0.db`): one table per conversation named
  `Msg_<md5(talker username)>` — the **same hash** as the `msg/attach/<hash>/`
  media folder, which links a conversation to its media with no guessing.
  Columns: `local_id`, `sort_seq` (high-water key), `create_time` (unix s),
  `local_type` (1 text, 3 image, 34 voice, 43 video, 49 app/file, 10000 system),
  `real_sender_id` (→ `Name2Id.user_name`; 0 = self), `status` (2 = sent),
  `message_content` (ZSTD-compressed when `WCDB_CT_message_content == 4`),
  `packed_info_data` (protobuf; holds media paths), `compress_content`.
- `Name2Id(id, user_name)`: resolves a row's sender in group chats.
- `contact.db` `contact(username, alias, NickName, Remark, …)`: display priority
  Remark > NickName > alias > username.
- Media: image/video refs come from the content XML (md5) and/or
  `packed_info_data`; files live under `msg/<kind>/…` keyed by `md5(talker)`.

### Reference extractor

`reference/extract_wechat4.py` reads decrypted DBs and emits per-conversation
manifests. Verified end-to-end on a database built to the schema above:
ZSTD text decompressed, senders resolved via `Name2Id` + contact names,
self-messages detected, `Msg_<md5>` tables matched to contacts, and image
messages resolved to their media files.

## Usage

```
wechat-ingester scan                      # inventory: version, DBs, media on disk
wechat-ingester deobfuscate SRC OUTDIR    # decode .dat images (no key)
wechat-ingester ingest                    # full incremental run (needs key)
wechat-ingester status                    # archive + progress
```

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
