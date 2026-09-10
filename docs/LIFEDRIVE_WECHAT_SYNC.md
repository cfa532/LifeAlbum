# WeChat storage sync to a LifeDrive node

Status: implemented in the iOS engine on `wechat-sync-plan`, merged with
`codex/ios-sync-download` and revised to the compatibility review's
corrections. The Synced tab lists WeChat archives; the Settings toggle and
folder picker are deliberately unwired, and device verification is pending.
Date: 2026-09-09, revised 2026-09-10.
Scope: copying the WeChat storage a user can expose on iPhone into that user's
personal drive on their LifeDrive node, as a third auto-sync source beside
photos and selected folders.

Related: [household design](LIFEDRIVE_HOUSEHOLD_USERS.md) (source-adapter
requirements), [iOS guide](../apps/lifedrive-ios/README.md) (current auto sync),
[current status](LIFEDRIVE_STATUS.md).

## 1. What is actually reachable, and from where

LifeDrive has no desktop client and the node cannot read another machine's
disks, so the only client that can reach WeChat storage today is the iOS app.

On iOS, WeChat does not give another app its sandbox, and LifeDrive must not
assume it can. What WeChat does provide is a **WeChat** location under
**On My iPhone** in the Files app: the chat files WeChat has downloaded and
chooses to expose, under user-visible names. That location is reachable by the
same mechanism the existing folder sync already uses — the system document
picker and a saved security-scoped bookmark. Everything else is out of reach
and stays out of scope:

| Content | Reachable | In scope |
|---|---|---|
| Files WeChat downloaded from chats and exposes in Files | Yes, via picker + bookmark | Yes |
| Files not yet opened/downloaded in WeChat | No | No |
| Message history, chat database, contacts | No | No |
| Node-side or desktop WeChat directories | No client exists | No |

Two WeChat behaviors shape the design. Clearing WeChat's cache removes exposed
files, and WeChat re-links its content as chats are renamed or reorganized, so
the same file can reappear under a different name or path. The archive must
survive both without duplicating itself.

This is a one-way, additive backup of user-authorized content: no deletion
propagation, no restore, no bidirectional sync. That matches the household
design's rule that export/import and incremental backup are distinct from app
restoration, and that adapters declare capabilities rather than implying them.

## 2. What exists to build on

The uncommitted `storage_set_limit` work in `apps/lifedrive-ios` already
provides the whole transfer half: consent dialogs, Wi-Fi/Low Data policy,
per-account scoping of preferences and receipts, `NSFileCoordinator`-staged
reads with chunked SHA-256 hashing, adaptive 256 KiB–4 MiB chunked uploads,
content-derived filenames, a `Phone sync <id>` destination, foreground cadence
(check on return plus every minute), and draining before user drive edits.

The server needs no WeChat knowledge. Uploads remain ordinary `folder_create`
and `upload_*` calls into the caller's personal drive; the household design
requires the server not depend on a particular mobile OS or social app.

## 3. Why WeChat is a source type, not just another selected folder

A user can already pick the WeChat folder through **Sync selected folders**
today. That path works but is wrong for WeChat over time:

- Folder sync keys receipts by relative path and treats a rename as a new file.
  WeChat re-links the same content under new names and paths, so a path-keyed
  archive accumulates duplicate copies of identical bytes on every
  reorganization.
- The consent disclosure, empty-because-cache-cleared state, and stale-bookmark
  recovery ("choose this folder again" after WeChat reinstalls) need
  WeChat-specific wording.
- The service notes require each social-app integration to keep its own source
  identity, checkpoints, capability declaration and per-source status rather
  than hiding inside a generic folder.

## 4. Design

### 4.1 Source identity

| Field | Value |
|---|---|
| `source_type` | `wechat` |
| `source_account_id` | none — iOS exposes no account identifier; never fabricate one |
| `source_instance_id` | the bookmark's UUID |

Receipts are keyed `wechat:<instance>:<relative path>` — one per origin —
because the [compatibility review](LIFEDRIVE_SYNC_COMPATIBILITY.md) rejected
digest-only keys: identical attachments from different chats or paths must
keep separate origin records. A per-pass digest index maps each content hash
to one confirmed node copy; identical bytes appearing at a new origin reuse
that copy server-side through `object_copy` rather than re-transferring, and
only genuinely new content uploads. The index derives from receipts at the
start of each pass, so it — like all local provenance — does not survive a
reinstall, which the review accepts as a documented limit.

### 4.2 Selection and consent

A **Sync WeChat files** toggle in Settings → Auto sync, initially off, opens the
same Agree-and-enable consent pattern as photos and folders. The disclosure
names the node and destination and states plainly:

- what copies: files WeChat has downloaded and exposes in Files, including
  future ones, with their folder and file names — names can reveal chats and
  contacts;
- who controls availability: WeChat. Items never opened in WeChat do not
  appear; clearing WeChat's storage removes them from the phone but never from
  the node;
- it is a copy, not a mirror: turning it off or WeChat deleting originals
  leaves node copies in place;
- what it is not: a chat backup. Messages, voice notes and conversation
  structure are not included and cannot be recovered from this archive.

The picker cannot be constrained to WeChat's container and LifeDrive cannot
verify a picked folder belongs to WeChat (app-container UUIDs are not
enumerable without private APIs). The user's selection in the picker is the
authorization, exactly as for folder sync; the source is labeled WeChat because
the user chose it from that flow.

### 4.3 Discovery and change detection

Enumerate recursively as folder sync does today — skip hidden files, packages
and symbolic links; preserve subfolder layout. Change detection gains a
stat fast path so a multi-gigabyte WeChat library is not fully re-hashed every
minute:

1. First sight of a path: stage, hash, upload if new content.
2. Known path with unchanged size and modification date, content verified
   within the re-verification window, and the node copy still present: skip
   without reading.
3. Otherwise: hash again. A matching digest at the same path is a verified
   unchanged file; a digest already known at another path reuses that
   confirmed node copy through `object_copy`.

Size and modification date are an optimization hint, not proof. Every file is
re-hashed within seven days of its last content verification, so a same-size
edit cannot hide indefinitely, and a successful pass reports what it actually
verified: "Up to date." only after a full content pass, and "No changes
detected by size and date. Full content check … ago." when stats skipped the
reading. A provider file with no modification date is always hashed. One
failed WeChat pass reports per-source status and does not suppress photos or
other folder sources.

### 4.4 Destination layout and the source-tree contract

```text
/Phone sync <id>/                    ← one root per device, shared by its sources
├── Photos/…                         ← iOS photos (codex/ios-sync-download)
├── Files/<source folder>/…          ← iOS selected folders (codex/ios-sync-download)
├── WeChat/<subfolders preserved>/   ← this plan
│   └── <stem>--<sha256>.<ext>
└── LINE/…                           ← future adapters, same rule
```

The iOS file-sync work on `codex/ios-sync-download` and this plan share one
rule: a device's sync root is a namespace of source-owned subtrees. Each
source — iOS photos, selected folders, WeChat, and later LINE or other social
apps — owns exactly one top-level child of `Phone sync <id>` and never writes
into another source's child. Adding an adapter adds a sibling; it never
re-parents or rewrites another source's archive. Receipt key prefixes
(`photo:`, `file:`, `wechat:`) keep the bookkeeping separated the same way,
and a source failing or being removed leaves its siblings untouched.

The existing content-suffix filename scheme stays. Same content under a new
name is skipped by digest; same name with different content becomes another
file, which preserves WeChat's repeated names across chats as distinct
versions. No JSON sidecar is written: the drive keeps its pure-filesystem
contract, and origin paths remain readable from the destination tree and the
local receipt. If a later feature needs richer source metadata, it is a
deliberate Stage-6-style sidecar decision, not part of this plan.

### 4.5 Failure and recovery states

| State | Behavior |
|---|---|
| Bookmark stale (WeChat reinstalled) | Surface "Choose the WeChat folder again"; existing renewal path stays |
| Folder unreadable | Per-source failure, retried in one minute; other sources unaffected |
| WeChat cache cleared | Pass finds nothing new; node copies remain; status reads up to date |
| Lost upload-completion reply | Digest receipt written only after confirmation; a matching existing node object completes the receipt, as folder sync does today |

### 4.6 Household topology: many users, many devices

A node serves several users and one user may hold several devices. Both axes
are already fixed by the rules above:

- **Across users, the personal drive is the isolation boundary.** WeChat
  copies go only into the syncing user's drive MiMei. Another member —
  including the household administrator, whose role manages membership and
  node settings, not file access — cannot browse them through LifeDrive. The
  node operator remains trusted with locally stored plaintext, exactly as for
  every other drive file. No WeChat copy crosses into a shared location,
  because no shared drive exists yet.
- **Across one user's devices, copies stay distinct.** Each device keeps its
  own `Phone sync <id>` root, receipts and checkpoints. This follows the
  service rule to keep two devices' copies distinct until an explicit
  reconciliation rule matches them. Two devices rarely both expose WeChat
  content (an iPad client caches different files than the phone), and
  identical content still costs one copy of bytes on the node: uploads are
  IPFS-added, so the same digest yields the same CID and only the second tree
  entry is new, not the stored content. Digest-suffixed leaf names make a
  later explicit merge — collapsing one user's per-device WeChat folders into
  a single per-user tree — a pure tree operation with no re-upload.
- **Sharing one per-user WeChat root across devices is a deliberate later
  option, not this plan.** A fixed per-user folder name needs a collision
  policy against user-created folders of the same name, and two devices
  first-syncing the same large file would each transfer its bytes even though
  the node stores them once. The per-device root avoids both until a merge
  rule is actually wanted.
- **The quota is node-wide.** `Datastore.StorageMax` bounds the whole Leither
  repository, so several members syncing large WeChat libraries compete for
  one limit, and per-user quotas do not exist yet (design Stage 4). Quota
  exhaustion surfaces as an ordinary per-source sync failure, not silent
  data loss.

### 4.7 Recovery reality, and the official WeChat backup

Losing the phone tests what the archive really is. It returns every file
WeChat exposed — media, documents, filenames, folder layout — from any
enrolled device. It does not return conversations: message text, voice notes,
senders and threading live only in WeChat's private database, which this sync
never sees. LifeDrive preserves what was shared, not what was said, and the
consent wording says so rather than letting a user assume a chat backup.

WeChat's own transfer functions bound what can be exploited:

| WeChat function | Can LifeDrive exploit it? |
|---|---|
| Chat migration (transfer to another phone) | No. Both devices must be alive and online together, and it is a live transfer, not a file — there is nothing to capture, and in the lost-phone scenario the source device is exactly what is gone. |
| Back up to computer (encrypted archive) | Yes, as a couriered artifact. The archive is an ordinary file only WeChat can decode. The node can store it, keep dated copies, and verify integrity by digest; restoring means pulling it from the drive, restoring through WeChat's computer client, then migrating to the new phone. |

Today, with no new code: point WeChat's computer client at a backup directory
that reaches LifeDrive — manual upload through the web client, or a backup
folder in iCloud Drive selected as an iOS folder-sync source. The folder
reader already stages provider reads and hashes in bounded chunks, with the
README's caveat that cloud providers need time to download originals. Each
backup is a fresh multi-gigabyte blob with no delta between copies, so dated
retention matters more than frequency.

A deliberate later option is a **chat-backup vault**: a source that watches
for new WeChat backup archives, labels them by date, retains a chosen number,
and surfaces the age of the last chat backup next to file sync — so the
household can see how recoverable conversations actually are. LifeDrive never
decrypts, deltas, or triggers the archive; creating it stays a WeChat-owned
action on the user's own devices.

## 5. Implementation steps

All inside `apps/lifedrive-ios`; no server, service or web changes.

1. Extend `SyncPreferences` with `wechat`, `wechatFolder`, `wechatStats` and
   `wechatLastFullCheck`. The decoder uses `decodeIfPresent` for every field
   so an older record keeps its destination and receipts; the downgrade is
   also explicit — an older build that re-saves the record drops the unknown
   fields, and WeChat consent decodes as disabled again after that downgrade.
2. Add the `wechat` branch to `syncPass` in `Core/AutoSync.swift`: stat fast
   path, digest-keyed receipts, `WeChat/` destination, per-source isolation.
3. Deferred by direction: the Settings UI section, consent wording and status
   row in `Screens/AutoSyncView.swift` are intentionally not changed. The
   engine exposes `setWechat`, `setWechatFolder` and `removeWechatFolder` on
   `AutoSync` as the integration points for whoever wires the UI.
4. Update `apps/lifedrive-ios/README.md`, the UI specification and the status
   page with the new source and its verification boundary.
5. Static validation: the documented simulator `xcodebuild` build. No tests,
   per workspace preference.

## 6. Verification boundary

The simulator has no WeChat, so every behavioral claim needs the physical
iPhone, which is already behind the simulator build per the status page:

- the WeChat folder is selectable in the picker and its bookmark survives
  relaunch and a WeChat update;
- duplicate filenames from different chats land as distinct files;
- modification dates through the file provider are stable enough for the stat
  fast path, or the fallback triggers;
- clearing WeChat storage leaves node copies intact and reports up to date;
- a large chat video completes over Wi-Fi and is skipped unchanged on the next
  pass; cellular block holds;
- re-linking a file under a new name produces no second copy.

## 7. Sequencing

- **Phase A — today, no code.** A user can select the WeChat folder under
  **Sync selected folders**. It works, with the documented caveat that
  reorganizations re-upload duplicates. Worth stating in the iOS README now.
- **Phase B — the adapter.** Sections 4 and 5 above; this is the actual work.
- **Phase C — device verification and documentation.** Section 6.

Explicitly later, each behind its own decision: background scheduling
(BGTaskScheduler), per-source pause controls, metadata sidecars, a WeChat
chat-backup vault (section 4.7), Android, and the LINE/Messenger adapters the
household design mentions.

## 8. Risks

- The picker may refuse folder-level selection for some On My iPhone
  containers; fallback is a one-shot per-file import action, weaker than sync.
- First sync of a large WeChat library is long and foreground-only; the minute
  loop and drain-before-user-edit rules keep it correct but not fast.
- Exposed names can be sensitive; the consent disclosure says so instead of
  promising anonymity the tree cannot provide.
- Access is platform-authorized and user-selected. Nothing here assumes or
  reaches into WeChat's private storage, which the household design forbids.
- A household node accumulates every member's archive against one repository
  quota. WeChat libraries are among the largest personal stores a member can
  sync, so the operator's limit and each user's expectations need stating
  before whole-household adoption, not after a first exhaustion.
