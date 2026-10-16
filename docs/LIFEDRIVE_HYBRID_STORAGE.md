# LifeDrive hybrid storage

Status: implemented and tested in the working tree, 2026-09-19. Not deployed; no
household drive has been migrated. This supersedes the household storage parts of
the file-tree design and [Backup Rolls](LIFEDRIVE_BACKUP_ROLLS.md), whose
implementation has been removed.

Leither behaviour this design depends on was measured on minipc (V0.24.27) and is
recorded in [Leither and MiMei §5.8](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md#58-database-mimei-behaviour-verified-on-v02427).

## Structure

Each household user has one private type-2 (database) MiMei, the catalog. It holds
Files and Backups. File bytes are immutable IPFS content; the catalog MiMei
references each CID once per object with `MMAddRef`, so Leither itself keeps the
count and the pin. Folders and files are rows with stable IDs and parent IDs, so a
move or rename rewrites one row and nothing else.

This service is the catalog's only writer. Another node must forward writes to it.

| Database hash | Holds | Lifetime |
| --- | --- | --- |
| `objects` | One row per file or folder | Permanent |
| `deliveries` | Upload-link files awaiting acceptance | Until accepted or discarded |
| `ops` | Operation receipts for retries | 14 days |
| `meta` | `revision`, next object ID, `migrated` | Permanent |

Nothing else is stored. Directory listings, sibling-name uniqueness, filename
search, trash and per-CID reference counts are built in memory from the rows when
a catalog is first used, and are updated as each transaction commits.

## One row per object

An object row is keyed by a base-36 ID (`n1`, `n2`, …, allocated in the same
transaction and never reused, even after a reset). Its value is slash-separated:

```text
area / parent / name / kind / cid / size / revision / created / modified / trash / original
```

Numbers are base 36. `kind` is stored only when the name's extension does not
already imply it (`d` for a folder). `modified` is stored only when it differs
from `created`. `trash` and `original` exist only on trash roots, and trailing
empty fields are dropped. Names cannot contain `/`, and the original path is last.

| Example name (3.5 MB backup file) | Row size |
| --- | ---: |
| `IMG_20260919_120000.jpg` | 97 bytes |
| `note_0000.txt` | 87 bytes |
| `IMG_4821--3f9a1c2b7d4e-8c1f5a0b2e9d7c3a.HEIC` (phone backup naming) | 118 bytes |

These are the actual encoded sizes (`TestCatalogEntrySize`) with a four-character
ID and a 46-character CID. The superseded catalog design wrote about 8–10 rows per
file (object, child entry, shared name postings, change log, reference count,
receipt, receipt head), estimated at 480–640 bytes.

The row count matters more than the bytes: a backup takes time proportional to the
number of rows (§5.8), about 1.5 s at 20,000 rows whether values are 60 or 600
bytes. One permanent row per file therefore cuts both storage and commit time by
roughly an order of magnitude against the superseded design. Each operation also
writes one receipt row, removed after 14 days.

## Writes, batching and publication

A write runs under the user's catalog write lock:

1. Build the change set against the in-memory catalog: rows, sibling checks,
   object IDs and the per-CID reference change.
2. Journal the CIDs whose references change (fsynced, per user), then
   `MMAddRef` newly referenced content.
3. Commit the rows, the receipt and the new `revision` in one database
   transaction.
4. Apply the change to memory, then `MMDelRef` content no row references any more.

The request is answered as soon as step 3 commits. The database, not a backup,
is what this node reads.

If any step fails, the in-memory catalog is dropped. The next use reloads the
committed rows and resets each journaled CID's Leither count to the number of
rows that reference it. A lost commit reply therefore neither loses nor leaks a
reference. Retries carry the same operation ID and are answered from the receipt;
reusing an ID with different input is refused.

Backups (`MMBackup`) are batched by the catalog worker:

- A catalog is backed up once its writes pause for 2 s, or 30 s after the first
  unpublished write while writes continue.
- It is never backed up more often than twice the previous backup's duration.
- The backup runs without the write lock. Leither's backup is a point-in-time
  snapshot, so writes continue. The published revision is read back from `last`,
  and later writes stay pending for the next backup.
- `backups.commit` ("commit now") asks for the next backup without waiting.
- Failures retry with backoff from 5 s to 5 min.

Nothing runs on a schedule. The worker sleeps until a backup falls due or new
work arrives. A database MiMei keeps one numbered version, so there is no version
history to prune.

## Uploads

Every upload goes to the node's private durable staging. `upload_begin` binds an
existing destination folder by its stable ID, so a rename or move during the
transfer follows the folder. A Backups folder that does not exist yet is created
at commit.

On completion the file is imported with `IpfsAdd` (outside the catalog lock) and
committed in the same request. The upload's journal entry and staged bytes are
kept until a verified backup contains its revision, then removed. If the commit
fails for a transient reason, the reply is `storage_state=staged`, the file stays
listed and readable from staging, and the worker commits it later. A name
conflict is reported and the bytes are kept.

Backup clients can opt into `defer_conversion=1` on the final `upload_write`
or `upload_complete`. After the original and its acceptance journal are fsynced,
the node replies with `storage_state=staged` immediately. The catalog worker
imports these accepted originals independently of the phone's transfers, oldest
accepted first. It yields to catalog publication and staged-file retirement
after at most 16 files or two seconds between imports; a single running import
is allowed to finish. Conversion stays serial to bound node load, while durable
ingress continues without waiting for the drive mutation gate. Files uploads and
clients that omit the flag retain completion in the request. Older nodes ignore
the optional flag and remain compatible, but still make the phone wait for import.

iOS auto sync uses a rolling window of two items per source (up to four across
Photos and Files), including local preparation. Each transfer has a separate
persisted checkpoint; old per-source checkpoints migrate by target path. Live
Photo components remain sequential within their asset. Progress combines all
active items, and the backed-up-through date advances only across consecutive
confirmed items in source order. A failure stops new admissions for that source
while its other in-flight item drains. Each worker cleans up its own local
snapshot; security-scoped folder access stays open until all workers drain,
including on cancellation.

These upload-pipeline changes require a rebuilt iOS app and identity service to
remove the conversion wait end to end; they do not require a Leither restart.

A client that retries a completed upload after its journal entry was retired is
answered from the catalog receipt (14 days). After that, the content-derived
backup paths the phones use still recognise the file as present.

## Reads

Listings, search, trash and file information are answered from memory, with no
database calls. Listings and search are paginated with cursors bound to the
catalog revision; a changed revision fails the read (`catalog_cursor_changed`)
instead of mixing pages. Filename search is a case-insensitive substring match
over the in-memory names.

Household sessions may not open `ipfs/<cid>` over RPC. File bytes, ranged reads
and video-poster input therefore come from Leither's HTTP gateway on the
configured loopback upstream (`/ipfs/<cid>`), after the path has been resolved to
a CID in the user's own catalog. This is the same public-by-CID read the gateway
already allows; the service adds no access to it.

Shares still publish an isolated copy. A folder share copies the selected
subtree's CIDs into a temporary directory, taken from the in-memory catalog.

## Migration

The first content request for a drive without a catalog starts a background
migration and returns `lifedrive.catalog.migrating`, which is retryable. The
migration:

- raises the state file to version 2 before any catalog row exists;
- imports the Files tree and the union of the legacy backup containers in
  1,000-row transactions;
- imports trash after every live tree;
- backs the catalog up once, adds its reference to the user root, and only then
  records the catalog as authoritative.

An interrupted migration resumes by walking the sources again:

- Objects already imported are recognised by path, and trash roots by their
  original path.
- The same path in two backup containers with identical content is one file;
  different content stops the migration for resolution.
- A trash root rejoins its original folder when that folder exists. Otherwise it
  is kept detached and restores only to a chosen folder, as the legacy drive
  required. Migration never recreates a deleted folder.
- Legacy containers are not modified. Held link-upload deliveries stay in the
  legacy tree and are accepted from there.

Migration does not change the content generation. Paths and content are
unchanged, so clients keep their caches and backup receipts; only pagination is
new. The migration is bounded at one million objects.

## Generations and resets

The content generation changes only on an explicit operator reset
(`-reset-drive-content`). Signed mutations must carry the current generation; a
client that sends none is accepted while the generation is 0. Responses carry the
generation once the device is identified. Clients treat a reply without one (a
revoked device, a replayed request) as an ordinary error, not a drive change.

The reset removes catalog rows in bounded transactions, releasing each reference,
backs up the empty catalog and empties the legacy containers. It keeps users,
device pairings, authority material and the object-ID sequence. `rebuild` lets
backups refill; `empty` pauses them until a device resumes.

## Limits and open items

- The whole catalog is held in memory: roughly 200–300 bytes per object, so about
  30 MB for 100,000 objects.
- A backup of 100,000 rows takes about 28 s. Batching bounds how often that
  happens, not how long one takes.
- Recursive copy, purge and folder share are bounded to 100,000 objects.
- `MMAddRef` refuses CIDv1 (`bafy…`). Saving a shared CIDv1 file fails explicitly.
- Transactions that committed to the database but were never backed up are
  unverified across a Leither crash. Staged upload bytes are kept until a backup
  contains them. If the database revision is ever found below an upload's
  committed revision, the record and bytes are left in place for the operator;
  nothing is replayed automatically.

## Verification

Run for this working tree:

- **Go unit tests (`go test -race`)** against an in-memory Leither model of the
  measured behaviour: row encoding and sizes, receipts and retry, reference
  counts through copy, trash and purge, move, trash and restore with search and
  paging, gateway range reads, reconciliation after a failed commit and after a
  lost commit reply, batched backups, a resumed migration with detached trash,
  and the full request path from first-request migration through upload,
  backup and staged-file retirement.
- **The same catalog code live on minipc**, with a throwaway identity and scratch
  catalog: two attaches, reference count 2 then 1 after purge, reload from the
  database with `Hscan` only, a batched backup, a gateway tail read, search, and a
  read after the ingress file was deleted.
- **Builds:** Linux/amd64 identity service (vet clean), iOS simulator, Android
  debug and the production Vue bundle.

The pre-existing `TestStagingCleanupBoundary` failure is unchanged from `HEAD`.
Nothing has been deployed: no identity-service restart, no migration and no
client release. Minipc's state is still version 1 with no catalog and no rolls.
