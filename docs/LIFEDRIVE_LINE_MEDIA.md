# LINE media archive (Tier-1)

> **Retired.** Tier-1 is superseded by the Tier-2 chat backup
> ([LIFEDRIVE_LINE_CHAT_BACKUP.md](LIFEDRIVE_LINE_CHAT_BACKUP.md)), which
> attributes messages, contacts, avatars and files to each conversation. The
> "LINE Media" bucket is hidden in both apps. This document is kept for history.

Preserve the photos, videos and voice messages received in LINE chats before
LINE's servers expire them (chat media is purged roughly 1–2 weeks after it is
sent; once gone it is unrecoverable). LINE for Mac decodes received media and
keeps it, plaintext, in a long-lived on-disk cache; this feature copies that
media into a durable archive and, optionally, into the LifeDrive backup area so
it is on the node and every device.

This is **Tier-1**: the cache is content-addressed with no per-conversation
labels and mixes chat photos with stickers and profile pictures, so the archive
**keeps the files but does not attribute them to a chat or sender**. Per-chat
attribution (joining the plaintext iPhone `Line.sqlite`) is a later tier.

## Pieces

- `internal/line` — shared scan/classify/state core (read-only on LINE's files).
- `cmd/line-media-archiver` — local export: cache → a durable, de-duplicated,
  date-foldered folder on the computer. No node needed.
- `wechat-ingester line-push` — scans the cache and sends new media to a node's
  `/line-ingest`, which writes it into the backup area under `LINE Media/`.
  Reuses the same enrolled-device `serve` transport as `chat-push`; only the
  node-side write differs (plaintext files, not encrypted chat packs).

Media is detected by magic bytes (JPEG/PNG/GIF/WEBP/HEIC, MP4/M4V video, M4A/MP3
audio, PDF); stickers/emoji below `-min-bytes` (default 16 KB), encrypted `.eimg`
originals and LINE's internal blobs are skipped. De-duplication is by content
hash. An incremental state file makes re-runs cheap — run often to stay ahead of
the expiry window.

## Local export only (no node)

```bash
line-media-archiver -out ~/LINEArchive
```

Re-run any time; only new media is copied. `-dry-run` reports without writing.

## Node push (into the LifeDrive backup area)

`line-push` is the computer side; the node side is the existing `wci serve
-device`. **The `/line-ingest` route is served automatically whenever `serve`
runs with `-device`** — the same process that already receives WeChat chat
archives. With the current gen8 serve, LINE media therefore lands under that
device's folder as `<device>/LINE Media/…`.

For a clean top-level `LINE backup` folder instead, enroll a dedicated device
and run a second `serve` on another port:

```bash
# on the node, one time: enroll a LINE device (approve it in LePan → My devices)
wci enroll -invitation invitation.json -device ~/.wci-line-device.json -label "LINE backup"

# run its ingest endpoint (loopback; front it with the existing tunnel/port)
wci serve -device ~/.wci-line-device.json -token-file ~/.wci-token -addr 127.0.0.1:18788
```

Computer side (point `-endpoint` at the node's line-ingest URL):

```bash
# try it first without sending
line-push -dry-run

# send; -limit caps a first big run (oldest first), omit it afterwards
wechat-ingester line-push \
  -endpoint https://<node-host>/line-ingest \
  -token-file ~/.wci-token \
  -limit 200
```

`line-push` keeps its own state under `~/…/wci-state/line/`, separate from the
local export's state, so the two do not interfere.

### Scheduling

Run `line-push` on a timer (launchd on the Mac), every few days or hourly, so
new media is captured well inside LINE's expiry window. Model it on the existing
`com.inoku.wci-chat-push` launch agent.

## Transfer-rule note

Bytes go computer → node over the existing enrolled-device `serve` transport and
are written with the node's own identity-service loopback, into the owner's
backup area — no new public port, nothing through the gateway. Consistent with
the public file-transfer rules.

## Deployment caution

- Deploying the node side means redeploying the `wci` binary on the node. Do it
  **deliberately and never mid-upload** — it restarts the ingest endpoint.
- `wci` is an ordinary Go binary (not Leither `ixgo` MApp code), so the normal
  `go build` toolchain and standard library apply; the ixgo import restrictions
  do **not** apply here.
- Verify after deploy: a small `-limit` push, then confirm the files appear
  under `LINE Media/` in the backup area (and in the app's file view).
