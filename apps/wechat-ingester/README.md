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
| Decrypted DB reader (SQLCipher 4) | `internal/db` | **interface only — wire on first decrypt** |
| Orchestration | `internal/pipeline` | scan done; ingest loop done, gated on `db` |
| CLI | `main.go` | done |

### The two deliberately-unwired points

1. **`internal/key/chatlog.go`** — the SQLCipher key exists only in the running
   WeChat process. It is obtained there by the vetted local helper
   [`chatlog`]. The exact invocation/output differ by OS and version, so it is
   left as a thin wrapper to pin on first run rather than shipping a guess.
2. **`internal/db/db.go`** — `OpenEncrypted` is isolated behind an interface so
   the SQLCipher driver choice (a cgo SQLCipher driver, or a pure-Go
   SQLCipher-compatible reader) and the exact 4.x table/column queries are
   finalized against the live, decrypted databases.

Everything else — discovery, media decode/resolve/preserve, archive format,
incremental state — works today and is exercised by `scan` and `deobfuscate`,
which need no key.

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
