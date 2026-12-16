# LifeDrive WeChat ingester + off-site reachability + hosting tiers

Status: transport, encrypted chat-text archives, and the phone backup switch
are implemented. Background-service templates are included; installing them is
a separate operator step. Deployment tiers and pricing remain design work.

This is a **product feature**, not a one-off backup: let a LifeDrive/LePan user
preserve their WeChat history — conversation text plus attachments — into their
own LePan drive, where attachments survive WeChat's own cleanup as durable
links. It drove two adjacent designs: how a node is reachable off-site over
HTTPS, and how we host the node for users who can't self-host. WeChat is the
**first** ingester; the same framework is built to take other major IM apps
(§2a).

## 1. What is proven (prototype)

Verified on a real account (`wxid_oh2a7t0mcwo12`, WeChat 4.1.13/4.1.15 on macOS
Sequoia), entirely on the user's own machine:

- **Key extraction**: the SQLCipher key is not recoverable from disk; it lives
  in WeChat's running process. `wxkey` (the maintained successor to the
  now-removed `chatlog`) extracts it via a re-signed shadow WeChat + PBKDF
  breakpoint. Requires a one-time SIP-disable on macOS. Keys are per-DB, mapped
  by each DB's salt in `~/.config/wxcli/config.json`.
- **Decryption**: SQLCipher-4 (AES-256-CBC per 4096-byte page, salt in the
  page-1 header). Reimplemented in Go stdlib (`apps/wechat-ingester`,
  `DecryptToFile`), verified byte-for-byte against `sqlcipher` 4.5.6.
- **Extraction**: 218 conversations, ~209k messages. ZSTD `message_content`
  decoded (CJK intact), senders resolved via `Name2Id` rowid + contact display
  names, self-messages detected, `Msg_<md5(talker)>` tables matched to contacts
  and unioned across `message_0.db` + `message_1.db`. Reference in
  `apps/wechat-ingester/reference/extract_wechat4.py`.

Confirmed WeChat 4.x schema is documented in the ingester README.

## 2. Architecture

```
┌─ user's computer (where WeChat runs) ─┐        ┌─ LePan node (gen8 or cloud) ─┐
│  wxkey: extract per-DB keys           │        │  ingester:                   │
│  (one-time SIP-off on macOS)          │ HTTPS  │   decrypt → extract          │
│  stage encrypted DBs + keys  ─────────┼────────┼→  → back up attachments to   │
│                                       │ domain │     LePan (IPFS CID)         │
└───────────────────────────────────────┘        │   → write conversation      │
                                                  │     manifests to the drive  │
                                                  └──────────────────────────────┘
```

- **Capture stays on the computer.** The key only exists in WeChat's live
  process, which runs on the user's Mac/PC, not the node. So key extraction is
  always client-side. macOS needs a one-time SIP-off; Windows is an intended capture platform, but its key acquisition, packaging,
  scheduling, and complete backup workflow still need development and testing.
  Do not describe Windows capture as ready for users.
- **Transport**: the computer reaches the node **by domain over HTTPS** (§4) and
  ships the encrypted DBs + per-DB keys.
- **Ingester runs on the node** (explicit requirement). It decrypts, extracts,
  backs up attachments, and writes the archive to the owner's drive.
- **Attachment backup = durable LePan link.** LePan files are IPFS
  content-addressed, so each attachment is added to the drive and referenced by
  `https://lepan.org/ipfs/<cid>?name=<file>&n=<node-id>` — no server round-trip
  to mint the link (see `LIFEDRIVE_SHARED_LINKS.md`,
  `apps/lifedrive-server/ipfs_entries.go`). Implemented behind
  `internal/lepan.Backend`; each manifest `MediaEntry` carries
  `cid, lepan_url, backup_status (pending|backed_up|missing)` with the local
  copy retained until backed up.
- **Image `.dat`** files are the keyed V1/V2 format on 4.1.x; decoding them to
  real images needs the image key (`wxkey image-key`). `msg/file` and
  `msg/video` are already plaintext and back up directly.

### Trust note on "ingester on node"

Running the ingester on the node means the **decryption keys and raw DBs travel
to the node** and are processed there. Acceptable when the node is the owner's
own trusted machine. The alternative — decrypt/extract on the computer and
upload only the finished archive + media — keeps keys off the node. This choice
becomes critical for cloud nodes (§5).

## 2a. Extensible to other IM apps (planned)

WeChat is the first source; the ingester is a framework so other major IM apps
(QQ, WhatsApp, Telegram, Line, …) slot in as additional sources. Each source
implements a small interface:

- **locate** its on-disk data for an account on the user's computer,
- **obtain its key(s)** (delegated to an external, per-app extractor — never
  bundled; see §7),
- **decrypt + extract** into the shared normalized model (conversation,
  message, sender, timestamp, media reference), and
- **resolve media** files for backup.

Everything downstream of the normalized model is shared and app-agnostic: LePan
attachment backup (IPFS links), the conversation manifest format, incremental
state, and the node ingest endpoint. Adding an IM app is then a new source
module plus its key-extraction dependency, not a new pipeline. The Go package
layout reflects this: `internal/source/<app>` per app, shared `internal/model`,
`internal/archive`, `internal/lepan`, `internal/state`.

## 3. Why off-site reachability is hard (measured)

- **Leither has no TLS.** A node cannot serve HTTPS itself (`SystemVars.json`
  exposes only `ServicePort`). TLS must be terminated in front of Leither.
- **Many home ISPs filter 80/443.** Measured: gen8 (China Telecom) has 80 and
  443 filtered; only high ports pass. This rules out ACME HTTP-01 and
  TLS-ALPN-01 on gen8, so the node cannot obtain its own cert there.
- Browsers need a secure origin for the Ed25519 WebCrypto auth, so HTTP-only is
  not a long-term option for the web client (native clients are unaffected).

See `LIFEDRIVE_UNIVERSAL_APP_AND_HTTPS.md` and `LIFEDRIVE_REACHING_A_NODE.md`.

## 4. Reachability / HTTPS transport options

All give the client a stable HTTPS hostname for the node; TLS terminates at the
edge/tunnel, never on Leither.

1. **Cloudflare Tunnel (`cloudflared`) — best for a filtered/CGNAT home node.**
   Outbound connection from the node to Cloudflare: **no open inbound port, no
   port-forward**, immune to the 443 filter. Real HTTPS on a hostname; traffic
   rides the tunnel to Leither's HTTP port. New capability (the repo has no
   tunnel/relay today).
2. **Cloudflare-proxied DNS record → HTTP origin on a high port** (the model in
   `LIFEDRIVE_UNIVERSAL_APP_AND_HTTPS.md`). Needs one router forward of an
   obscure Cloudflare-allowed port the ISP passes (e.g. 2052; not 8080/8880).
3. **Own ACME cert via `setup-photo-https.sh`** — real per-node cert, but only
   on nodes whose ISP allows inbound 443 (e.g. minipc; not gen8).

Capacity for LePan-issued names: plain DNS records are limited to **1,000 per
zone** (free, post-Sept-2024), with **unlimited zones** — thousands of nodes,
~$0. A **wildcard + node-id routing** (the existing gateway design) removes the
per-zone cap entirely if ever needed. The **100** free "custom hostnames"
(Cloudflare for SaaS, then $0.10/hostname/mo) applies only to terminating SSL on
*users' own* domains under our account — a different, cost-bearing mechanism.

### 4a. Node ingest wiring (implemented)

The node ingest endpoint and the computer-side pusher are built into
`wechat-ingester` as the `serve` and `push` commands (`internal/transport`):

- **Capture bundle**: `push` packages only what the extractor reads — the
  encrypted `contact.db` + `message_*.db`, the `msg/attach` media tree, the
  wxkey `keys.json`, and a `meta.json` (owner wxid + image-key material) — into
  one gzip tar and POSTs it to the node with a `Bearer` token. It can also write
  the bundle to a file (`-out`) for inspection or out-of-band transfer.
- **Node receiver**: `serve` listens on plain HTTP bound to localhost, guards
  `/ingest` with a constant-time token check, unpacks the bundle into a temp
  dir (path-traversal–safe, size-capped via `-maxbytes`), runs the extractor
  with the LePan backend, and returns a JSON summary. `/healthz` is unauthenticated
  for tunnel/uptime checks. A `-dryrun` mode accepts and unpacks without
  decrypting, for transport health-checks that need no `sqlite3`/`ffmpeg`.

TLS is terminated by the tunnel in front; `serve` never speaks TLS (Leither
can't either, §3). Wiring on gen8:

```bash
# on the node (gen8): run the ingest endpoint, uploads enabled
wechat-ingester serve -addr 127.0.0.1:8787 -token "$WCI_TOKEN" \
  -archive ~/wechat-archive -leither /home/pi/demo/Leither \
  -tmp /home/pi/wci-tmp -ffmpeg ffmpeg

# expose it over HTTPS with a Cloudflare Tunnel (no inbound port / no 443 filter)
cloudflared tunnel --no-autoupdate run --token "$CF_TUNNEL_TOKEN"
#   ingress: wci.<subdomain>.lepan.org  ->  http://127.0.0.1:8787
```

```bash
# on the computer (where WeChat + wxkey ran): ship the capture
wechat-ingester push -keys ~/.config/wxcli/config.json \
  -dbdir "<account>/db_storage" -msgdir "<account>/msg" -owner <wxid> \
  -imageaes "$(wxkey image-key --key)" -imagexor "$(wxkey image-key --xor)" \
  -endpoint https://wci.<subdomain>.lepan.org/ingest -token "$WCI_TOKEN"
```

The node needs `sqlite3` and (for wxgf) `ffmpeg` on PATH. The token is a shared
secret provisioned with the free subdomain; the tunnel hostname is the stable
`https://` name from §4. **`serve` is dormant until run** — it is a separate
command, so the ordinary local `extract` path is unaffected.

## 5. Deployment models

### A. Self-hosted household node

User owns the device at home. Hardest for laymen: installing the node and, with
transport option 2, configuring port-forwarding. Transport option 1 (tunnel)
removes the port-forward, which is the main friction.

### B. Cloud node (hosted by LePan) — new paid tier

LePan runs the user's Leither node in the cloud. **No home device, no
port-forward, clean public TLS** (open 443), so §3's constraints vanish and the
node gets a `<node>.lepan.org` name trivially. This is the lowest-friction
option for non-technical users and the natural home for the WeChat ingester
(runs on the cloud node; the user's computer ships DBs + keys to it).

**Privacy is the design question, not a given.** "Keep data private" on a cloud
node is only as true as the encryption story, because the user's drive — and, if
the ingester runs there, their WeChat keys and decrypted chats — sit on
LePan-operated infrastructure. IPFS/MiMei content is addressed by hash, not
encrypted at rest by default, so the operator can technically read it unless:

- the drive is **encrypted with a key only the user holds** (client-side
  encryption), and
- WeChat keys are **used transiently and never persisted** on the cloud node
  (or decryption is done client-side and only ciphertext is uploaded).

Until there is a client-side-encryption design, a cloud node should be described
honestly as *hosted*, not *zero-knowledge*. Recommended direction: decrypt/extract
on the user's computer, upload only an **archive encrypted to the user's key**,
so the cloud node stores ciphertext it cannot read — this contradicts
"ingester on node" for the cloud tier, so the two tiers may legitimately differ
(node-side ingest for a trusted home node; client-side ingest + encrypted upload
for the cloud tier).

## 6. Tiers

### Free tier (build this first)

Every user runs **their own household node**. A **free LePan-issued subdomain**
(`<node>.lepan.org`) is provisioned **on demand, only when the user turns on an
off-site feature** — WeChat-ingester capture from away from home, or remote
photo/file access. A purely at-home setup needs no subdomain at all, **including
at-home WeChat ingestion**, which reaches the node over the LAN. So the subdomain
is tied to *off-site reachability in general*, not to the WeChat ingester
specifically.

For the **first 50 early users this subdomain is free forever** — an
early-adopter benefit, not a time-limited trial. Near-zero marginal cost (a DNS
/ tunnel hostname; capacity is thousands per §4). Default experience: own your
node, own your data, and — when you want it — reach it off-site at a stable name,
at no cost.

### Paid tiers (designed, deferred)

| Tier | What | Cost to us | Direction |
|---|---|---|---|
| **BYO** (bring-your-own) | User's own domain on their own Cloudflare + own tunnel | $0 | free; power-user self-serve |
| **Managed SSL on your domain** | User's own domain, SSL under our account (Cloudflare for SaaS) | $0.10/hostname/mo past 100 | annual (recurring cost) |
| **Cloud node** | LePan-hosted node; no device, no port-forward | hosting + storage | subscription; premium for the private-by-encryption variant (§5) |

Cloud node is the larger paid play (it removes the self-hosting + port-forward
friction entirely, §5), but it is **not** part of the free-feature work; it is
documented here and deferred.

## 7. Legal posture

Tencent's Jan-2026 DMCA wave (§1201 anti-circumvention) removed the major WeChat
export/decrypt tools, including `chatlog`, and GitHub blocks forks. Implications
baked into this design:

- The ingester contains **no key-cracking**; it decrypts with a key the *user*
  supplies, and key extraction is delegated to the external `wxkey`. The
  circumvention step stays out of our tree.
- This is a **user-run, own-data** feature, not a bundled one-click. Keep
  `wechat-ingester` in the **private** repo; do not ship circumvention in the
  public installer.
- Legal declarations (e.g. store export-compliance) are the owner's to make.

## 8. Phasing

1. **Node ingest endpoint** — **done**: `serve` (node) + `push` (computer) over
   an authenticated HTTPS bundle; see §4a. Tunnel is a deploy-time artifact
   (cloudflared config), not code.
2. **LePan backend** — **done**: `internal/lepan.CLIBackend` shells to Leither
   (`ipfs add` → CID, `pin add <cid>`, `getvar hostid`) and fills
   `cid`/`lepan_url`; confirmed on a live gen8 run.
3. **Go port** of the extractor — **done**: `internal/wechat` with vendored
   `klauspost/compress/zstd`; verified on the real 4.x schema.
4. **Image `.dat` + wxgf** — **done**: `DecodeDatV4` (per-account AES + XOR) and
   `wxgf` → JPEG via HEVC + ffmpeg.
5. **Hydrate** — **done** (planning + manual drive): `hydrate` flags the
   conversations whose images are thumbnail-only (CDN-only), and
   `scripts/hydrate-wechat.applescript` drives WeChat desktop to load a chat's
   originals; agentic computer-use can drive the same sweep when a Mac is linked.
6. **Cloud-node tier** with the client-side-encryption design from §5 —
   remaining.
7. **Encrypted chat archive in the user's backup area** — **implemented for
   chats and locally cached attachments**: `chat-push` extracts and encrypts on the computer, and
   `/chat-ingest` stores only the encrypted archive. Native apps read it.
   Originals and decoded previews use encrypted media packs. The older `push` / `/ingest`
   path still sends raw DBs and keys to the trusted node (§4a).

## 8a. Chat archive format read by the apps

Settings → Auto sync → WeChat reveals WeChat and its shared backup switch on Synced;
existing LINE archives also remain browsable. Each archive is ordinary
backup-area content, so it is listed,
shared, trashed and pinned like any other backup:

```text
/<device folder>/<App>/<account>/key.json
/<device folder>/<App>/<account>/index.json.enc
/<device folder>/<App>/<account>/avatars.json.enc
/<device folder>/<App>/<account>/attachments.json.enc
/<device folder>/<App>/<account>/media/<HMAC>.bin.enc
/<device folder>/<App>/<account>/chats/<conversation id>/<YYYY-MM>.json.enc
```

`<App>` is the persisted folder name `WeChat` or `LINE` (never localized);
`<device folder>` is the computer's top-level backup folder. An app may have
several accounts and several computers; the chat list merges every archive it
finds. `<account>` and `<conversation id>` must not reveal names (use hashes).

**Encryption (required).** Chats are encrypted on the computer with a key
derived from a chat-backup password the user chooses; the node only ever
stores ciphertext. Each phone asks for the password once per archive and keeps
the derived key in its keychain.

- `key.json` (plaintext): `{"version": 1, "kdf": "pbkdf2-sha256",
  "iterations": 600000, "salt": "<base64, 16+ bytes>", "check": "<base64>"}`.
  The key is PBKDF2-HMAC-SHA256(password, salt, iterations, 32 bytes).
  `check` is the encrypted-file layout below for the plaintext
  `lepan chat archive` with associated data `key-check`; a phone that cannot
  open it reports a wrong password.
- Every `.enc` file is `"LPC1" ‖ nonce (12 bytes) ‖ AES-256-GCM ciphertext ‖
  tag (16 bytes)`, with a fresh random nonce per file. The associated data is
  the file's path relative to the account folder without `.enc`
  (`index.json`, `chats/<id>/<YYYY-MM>.json`), so files cannot be swapped.
- Attachments stored for chats follow the same rule; they are not given public
  `lepan.org/ipfs` links.

Decrypted `index.json`:

```json
{
  "version": 1,
  "app": "WeChat",
  "account": "<16 hex characters>",
  "owner_id": "<hashed sender ID>",
  "avatars_file": "avatars.json",
  "avatars_tag": "<keyed content tag>",
  "conversations": [
    {"id": "<hex>", "name": "Display name", "is_room": false,
     "last_time": "2026-11-02T18:55:00+08:00", "last_preview": "text",
     "messages": 1234, "months": ["2026-11", "2026-10"]}
  ]
}
```

A decrypted month file is `{"messages": [...]}` in time order, each message in the
manifest shape `{"time", "from_me", "sender", "sender_id", "type", "sub_type", "text"}`.
`months` lists the files that exist; the app opens the newest and loads
earlier months on demand. Times are RFC 3339.

Each conversation may include `avatar`, the base64 bytes of its locally cached
contact or group image. This optional field stays inside encrypted `index.json.enc`;
the node never receives public avatar links or plaintext avatar objects. The Mac
reads `head_image/head_image.db` with saved database keys, with a local account
cache fallback. Valid locally cached JPEG/PNG avatars are included with no count
or total image-byte limit. Each avatar is at most 200 kB (200,000 bytes): smaller
originals stay intact; larger images are compressed and downsampled as needed,
preserving PNG transparency. Oversized images are not simply skipped. Missing avatars preserve chat text
and show the app's existing placeholder. Older indexes remain readable.

The encrypted index may also include `owner_id` and an `avatars` dictionary,
keyed by SHA-256 of the local sender username. Month messages carry the matching
optional `sender_id`; `sender` remains the display name. This lets the viewer
show the owner's image on outgoing messages and each participant's image in
group chats. No new plaintext receiver paths are introduced. Older
archives use the contact avatar for direct chats and placeholders where a
sender image is unavailable.

The iOS and Android conversation viewers use a grey canvas, square avatars,
white incoming bubbles and green outgoing bubbles. Centered timestamps appear
at the first message, a date change, or a gap of at least five minutes. Group
sender names appear above incoming bubbles. The viewer has no composer or bottom
status footer; the menu supports copying the conversation name and loading
earlier messages. Both appearances support dark mode and system text sizes.
Conversation entry and foreground activation revalidate the encrypted avatar
index independently of the chat list, retaining decrypted images while offline.
Missing images are placeholders for data absent from the local capture, rather
than pending requests to WeChat's servers.

The native clients retain only confirmed shared switch values, scoped to the
enrollment and content generation, then revalidate on entry. An unknown value
shows loading instead of briefly claiming capture is off. Chat-list entry
discovers current index/key metadata independently of photo-list caching;
month files are resolved by indexed path when opened. A manual pull-to-refresh
is no longer required to discover an already-uploaded archive.

## 8b. The "Back up WeChat" switch and status

Settings → Auto sync has a **WeChat** toggle, initially off. When it is off,
Synced has no WeChat entry. Enabling it checks Files for a WeChat user manual;
if any supported language edition exists, no manual is created or overwritten.
Otherwise English and the current supported app language edition are added
(English is written only once). The WeChat entry then appears in Synced, with
**Back up WeChat still off** until first-time setup is complete. Disabling the
settings toggle hides the entry and pauses the shared capture switch without
deleting archives or guides.

The settings choice belongs to the phone's account scope. The actual capture
switch remains shared per app through the backup area as described below.
The web app does not show WeChat backups: its Synced page never lists or opens
a device's `WeChat` folder, and internal top-level chat control folders are never
device roots. This display rule does not delete stored archives.
The standard LifeDrive installation now bundles a receiver-only executable
managed by the identity service after explicit account enrollment. The Mac
ingester remains a separate installation. See
`LIFEDRIVE_WECHAT_RECEIVER_INSTALLATION.md` for setup and migration details.

**Why a node-relayed switch.** The capture must run on the computer where WeChat
runs (the SQLCipher key lives only in WeChat's process — §2), so the switch is
an instruction *to that computer*. But the computer reaches only the node's
`serve` endpoint over HTTPS (the push token), never the identity service, while
the phone reaches only the identity service, never `serve`. The one channel
both share is the backup area, so the switch lives there and the node relays it:

```
phone  ──writes──▶  /WeChat/control.json  ──read by node serve──▶  computer's chat-push
computer ──push──▶  node serve  ──writes──▶  /WeChat/status.json  ──read by──▶  phone
```

**Storage (both plaintext).** Two files per chat app at a fixed top-level path:

```text
/<App>/control.json   the phone writes the on/off intent
/<App>/status.json    the node writes after each ingest (no password needed)
```

- `control.json`: `{"version": 1, "backup": true, "updated_at": "<RFC3339>"}`.
- `status.json`: `{"version": 1, "last_backup": "<RFC3339>", "computer": "<hostname>",
  "account": "<hash>", "conversations": N, "messages": N}`.

`<App>` is the persisted folder name (`WeChat`, `LINE`), never localized.

This fixed top-level `/<App>/` path is deliberately **not** under the archive's
`<device>/<App>/<account>/` folder (§8a): the phone can address it before any
backup exists, without knowing the ingester's device-folder name or the account
hash. It stays invisible to the Synced **device** list because both apps already
exclude a top-level folder whose name is a chat app, and invisible to the
**archive** scan, which only matches the 5-part `key.json` / `index.json.enc`
paths. The backup area is one per-user container and `sync_root` is only a label
(not a write boundary), so any of the user's devices may write these files.

**Who reads and writes what.**

- Phone: writes `control.json` through its own device client when the switch is
  toggled; reads `status.json` to fill the status row (plaintext, so no password
  is needed to show it). A phone shows WeChat once `status.json` is in its
  backup listing. A saved listing is refreshed only by that phone's own uploads,
  so while it lacks `status.json` an automatic refresh asks for that one file and
  lists again when it exists, so WeChat also shows on a client that seldom
  uploads.
- Node `serve`: answers a token-guarded `GET /chat-control` with the current
  `backup` value (read from `control.json`), and writes `status.json` after a
  successful `/chat-ingest`. The capturing computer's hostname rides in the chat
  `manifest.json` (`computer`) so the node can record it.
- Computer `chat-push`: calls `/chat-control` before doing any work and exits
  quietly while the switch is off (`-force` overrides). A node too old to answer
  (`404`) is treated as on, so an un-upgraded node keeps backing up.

The switch is global per app; only the user's own computer and node are set up
(one-click setup on other people's computers stays out of scope — §9).

**Deployment.** LifeDrive manages the bundled encrypted receiver after its account
is configured; the computer runs `chat-push` on an hourly timer that self-checks
the switch. Bundled receiver setup and migration are in
`docs/LIFEDRIVE_WECHAT_RECEIVER_INSTALLATION.md`; the older standalone service
procedure remains in `docs/WECHAT_INGESTER_E2E_RUNBOOK.md` for existing installs.

**Mac privacy access.** Run the capture executable inside the Developer ID-signed
`~/Applications/WeChat Backup.app` bundle. The wrapper prefers this path, and the
capture launch agent associates itself with `uk.inoku.wechat-ingester`. The user
grants Files & Folders → WeChat Backup → WeChat in System Settings. A standalone
CLI can appear in that panel yet fail to save its scoped permission on macOS 27
(`SystemPolicyAppDataDetailed`: no associated app bundle). Signing the bare
executable alone was insufficient in the observed case. Routine captures use
saved database keys, so this file-access repair does not require disabling SIP.
Packaging instructions are in the ingester README; Windows capture still needs
development and testing.

## 9. Open questions

- Node-side ingest (keys to node) vs client-side ingest + encrypted upload —
  likely split by tier (home vs cloud).
- Client-side-encryption design for the cloud node (what the operator can read).
- **Windows development and testing required:** implement and validate account
  discovery, key acquisition, extraction, encrypted upload, hourly scheduling,
  switch and status behavior, and recovery on a real Windows installation.
  See the checklist in `LEPAN_WECHAT_BACKUP_USER_MANUAL.md`.
- Where the archive lives in the drive tree, and how the LePan web/iOS client
  browses a WeChat conversation (new view vs generic Files).

## References

- `LEPAN_WECHAT_BACKUP_USER_MANUAL.md` — current Mac and node setup, daily use,
  troubleshooting, and the required Windows development and testing checklist

- `apps/wechat-ingester/README.md` — implementation + confirmed 4.x schema
- `LIFEDRIVE_SHARED_LINKS.md`, `apps/lifedrive-server/ipfs_entries.go`,
  `upload_entries.go` — IPFS links + upload API
- `LIFEDRIVE_UNIVERSAL_APP_AND_HTTPS.md`, `LIFEDRIVE_REACHING_A_NODE.md` —
  reachability + HTTPS constraints
- `LIFEDRIVE_OWN_DOMAIN_PHOTO_BACKUP.md`, `apps/lifedrive-identity/` — ACME
  own-cert path (option 3)
- Superseded: `LIFEDRIVE_WECHAT_SYNC.md` (the earlier iOS Files-provider attempt,
  closed 2026-09-10)

## Encrypted attachments and history order (4 November 2026)

`chat-push` now archives all available account `msg/` originals and media DB
voice payloads on the computer. The attachment journal retains prior captures
even if WeChat later removes its local copy. Names, checksums, message links,
and part offsets live inside encrypted metadata. Originals, including `.dat`,
are retained; compatible decoded photo previews are separate encrypted items.

Media is packed into immutable 8 MiB AES-GCM objects, named by keyed content
tags, with part references and whole-original SHA-256 checksums. There is no
attachment-size cap: large files span packs. The node plans against stored
receipts and live backup objects, receives resumable bounded batches, and must
have every referenced pack before accepting its conversation metadata. Catalog
errors stop upload rather than being treated as an empty archive.

A pack stays on the computer only until `chat-push` has sent a complete
snapshot, which returns once the node reports every file committed. The helper
then saves the pack's name and size under `released` in `journal.json` and
removes the file (16 December 2026; before that, packs stayed for good and took
19 GB). Later manifests still list released packs, so the node keeps checking
that it has them. If it ever lacks one, the upload stops with an error naming
it: the computer cannot resend it. Setting the `attachments` state folder aside
captures everything WeChat still has again. A snapshot made with `-out` alone
does not contain released packs, and a helper older than this change cannot run
once packs have been released. `line-chat-push` does not release packs.

The local encrypted `.history/YYYY-MM` checkpoints are uploaded newest month
first. A new archive publishes an index containing only completed months;
updates retain the previously visible index while replacing recent month files
first. Each month waits for its required original and preview packs. The full
catalog, unlinked originals, and final index follow the historical backfill.
`history-plan.json` and checkpoint directories are local transport material,
not files uploaded into the backup area.

Avatars are in `avatars.json.enc`, referenced by `avatars_file` and
`avatars_tag` in the encrypted index. Each avatar is at most 200,000 bytes with
no count or combined-size limit. Old embedded-avatar archives remain readable.
Native readers persist encrypted objects by content version, coalesce media
pack reads, reconstruct attachments locally, and check the complete SHA-256
before preview/export. The archive password and image keys never reach the node.

`chat-verify` reads all remote packs and reconstructs every catalog attachment
for checksum verification without writing plaintext restores. Durable ingress
acceptance is distinct from background IPFS/catalog publication. A successful
HTTP upload alone does not establish a complete published backup.

The Mac scheduled invocation polls the switch every 60 seconds and captures
on observed enable, then hourly while enabled. A failed scheduled capture is
retried after 10 minutes rather than every poll. Upload batches recheck the
switch. Manual capture remains immediate. **Windows runtime development and
end-to-end testing are still required**; cross-compilation is insufficient.

A message's optional `attachment` contains `id`, `name`, `kind`, `format`,
`size`, `sha256`, and `parts` (`file`, `offset`, `size`). Large originals span
multiple packs; `preview` is a separate attachment with the same structure.
The encrypted gallery retains originals even when no message link is resolved.

For an operator's full read-back, `chat-verify -readback-stream` accepts a tar
stream of ciphertext retrieved from that node over authenticated SSH. Order is
`attachments.json.enc`, other metadata sorted by path, then media packs sorted
by path. Missing objects are fetched through the enrolled receiver. Every
metadata tag, pack tag, reconstructed size and complete SHA-256 still verifies
on the Mac; no decryption key goes to the node and no plaintext restore is
written. This avoids storing another full ciphertext archive just to verify it.

Native chat readers re-resolve the saved index and refresh already-open month
files, so an in-progress backfill does not pin an older text-only view. Group
message rendering removes WeChat's serialized sender-ID line and keeps the
display name above the bubble. Per-application RPC queues avoid Leither's
concurrent invocation rejection; only its explicit pre-execution busy reply is
retried, without replaying uncertain mutations.
