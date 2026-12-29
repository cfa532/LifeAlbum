# LifeDrive Backup Storage Plan

> Storage update (2026-09-19): [Hybrid Storage](LIFEDRIVE_HYBRID_STORAGE.md) is authoritative for household storage: the database catalog, per-request transactions with batched backups, migration and client reconciliation. Conflicting file-tree and roll descriptions below are historical.

**Status:** Implemented (identity service, Android, iOS); deployed on minipc and verified overnight 2026-09-16/17
**Date:** 2026-09-17
**Leither version observed:** V0.24.23 (minipc)
**Scope:** How accepted phone backups become committed MiMei data, how drives are
partitioned into MiMei, and when commits happen. Applies to the identity service,
the iOS/Android/web Synced screens, and the node's backup queue.

## 1. Why the current design stalls

Each household user has one Files MiMei and one backup MiMei. Every device's
backup folder lives inside that one backup MiMei, and every accepted upload was
committed as its own version:

```text
per photo: stage bytes -> copy into /lifedrive-work/<drive> -> FilesFlush -> MFSetCid
```

`MFSetCid` commits by adding a reference to the new root CID, and that reference
pins the root recursively. On 2026-09-16 the backup drive had 12,210 blocks:

```text
18:22:30 [mm][D] MFSetCid ps=QmU6D2sG8mkipvdeRyfNj6eL2ebcJFY6tzVtte19VfUFiK
18:23:21 [p2p][I] pin add OK cid=QmU6D2sG… blocks=12210
18:23:21 [p2p][I] IpfsPinAdd done: 1/1 CIDs pinned OK dur=51.037s
```

The same commit on a 13-block tree took 31 ms. Commit cost is proportional to the
whole MiMei and grows with every file. A phone backing up hundreds of photos paid
one full-tree pin per photo, exceeded the 45-second RPC deadline, and retried
forever. The node log showed 111, then 216, then 360 Mate 30 uploads accepted but
never committed, while other household requests queued behind the commits.

Related Leither behavior is recorded in
[Leither and MiMei, section 5.6](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md#56-commit-cost-and-node-files-behavior-verified-on-v02423).

## 2. Target structure

```text
User MiMei (references only; committed when devices are added or removed)
├── Files MiMei            shared by all of the user's devices; commits on each change
├── Identity MiMei
├── Device backup MiMei A  written only by device A; commits on a policy
├── Device backup MiMei B  written only by device B; commits on a policy
└── Legacy backup MiMei    today's shared backup MiMei; read-only archive
```

A reference is a MiMei ID, which never changes when the child commits a new
version. Editing a child therefore costs the parent nothing. `MMAddRef` is cheap
and synchronous for local content, and a references-only commit of the parent is
cheap (confirmed by the Leither maintainers). Leither synchronizes one level of
references, which matches this two-level structure.

**Files stays one shared MiMei.** Every device of the user renames, moves,
deletes and uploads there, and changes must reach the other devices promptly, so
its commits cannot be deferred or split by device. This plan keeps the bulk of the
data (photo backups) out of Files; it does not remove Files' own growing pin cost.
That requires Leither to pin only new blocks (section 7).

## 3. Design rules

1. **Node disk is the queue.** An accepted upload's original stays in
   `state/incoming/` until a committed version is read back containing it.
   Leither garbage collection removes only orphan IPFS blocks, never files on
   disk, so no IPFS or Files failure can lose an accepted upload.
2. **Rebuild at commit time.** Each commit resets the working tree from `last`,
   adds the queued files, flushes, commits once, and reads back. No uncommitted
   working tree is kept between commits, so the design does not depend on the node
   Files tree staying healthy for hours.
3. **Commit timing is policy.** Commit when the node is idle (for example
   02:00–05:00 node time), when the user requests it, or when the queue exceeds a
   size limit. If Leither later pins incrementally, the policy tightens; the
   structure does not change.
4. **Back off from an unresponsive Leither.** After a failed commit, probe
   Leither cheaply before the next attempt and back off exponentially. Today every
   batch call hangs 45–90 seconds and abandons a waiting call inside Leither.
5. **No migration.** Existing backups stay readable in the legacy MiMei.
6. **Replaceable import.** Adding one received file is one function. The
   current choice is `IpfsAdd(sid, localPath)` followed by
   `FilesCopy("ipfs/<cid>", workPath)`. The source has no leading slash:
   Leither resolves `/ipfs/<cid>` inside the node's own Files tree and answers
   "file does not exist". The add returns once the content is stored. While a
   batch imports, the service drains the session's messages with `PullMsg`;
   see section 6. Earlier choices were a per-file staging MiMei (chunked
   `MFSetData` over RPC, about 10 s per file) and `MFTemp2Files` (needs the
   `mimei` service grant).

Already-visible data: the node lists accepted-but-uncommitted uploads
(`storage_state: "staged"`) and serves their bytes from `incoming/`, so other
devices of the same user on the same node see new backups before any commit.
Other nodes see them only after a commit, because synchronization carries the
committed `last` version only.

## 4. Phases

Each phase is useful on its own if later assumptions prove wrong.

| Phase | Change | Benefit regardless of other phases |
|---|---|---|
| 1. Commit policy (identity service) | Batched commits, rules 1–4, capped ingress wait, permanent-failure state | Bounded number of full-tree pins, no retry storms, no data loss; no client or Leither change |
| 2. Date subfolders | New backups go to `…/Photos/YYYY/MM/` (Android and iOS target paths) | Directory blocks stay small at any library size, under any pin behavior or MiMei partition |
| 3. MiMei per device | User MiMei with `MMAddRef` to Files, Identity and each device backup MiMei; Synced lists devices from references plus the legacy archive | Each device's commit pins only its own tree; devices do not block one another |
| 4. Commit now and retention | "Commit now" control; retain only the last N versions of each device MiMei | Other nodes receive new data on request; deleted backups release space |

### Phase 1 detail

Implemented in `apps/lifedrive-identity` (`staged_uploads.go`, `commit_policy.go`):

- Batches group accepted uploads by user, storage area and device, up to 64 files
  or 512 MiB. Batches are taken round-robin across devices, so one phone's
  backlog does not starve another's.
- Per batch, under the drive gate: rebuild the work tree once; for each file,
  `IpfsAdd` the received original and `FilesCopy ipfs/<cid>` into place; record
  the CID; one `FilesFlush`; one `MFSetCid`; read each file back. Nothing is
  pinned per file; the commit keeps the files.
- A commit whose reply was lost is recognized next pass: the recorded CID is found
  at the target in `last`, and the upload is marked committed without rewriting.
- A target that already holds the same content is marked committed. A target that
  holds different content is marked `failed` (`lifedrive.file.already_exists`),
  logged once, kept on disk and never retried. Listings report
  `storage_state: "failed"` with `storage_error`.
- A batch waits for 15 seconds without incoming bytes, but at most 2 minutes, and
  holds no lock while waiting.
- `MFSetCid` and `MMBackup` use a 3-minute RPC deadline, except a catalog's own backup,
  which has 10 minutes; `IpfsAdd` has none; other calls keep 45 s.
- Existence checks list the parent directory instead of calling `FilesStat`, which
  walks a whole directory subtree.
- Commit failures log the step (`add`, `copy`, `flush`, `set_cid`, `read_back`)
  with paths and identifiers redacted.

- A backups queue (per user and device) is committed when any of these holds:
  node local time is 02:00–05:00; the user requested it (`backups.commit`); 500
  files or 2 GiB are waiting; or the oldest accepted file is 24 hours old
  (uploads accepted before `AcceptedAt` existed count as old).
- Each batch first lists `/lifedrive-work` with a 15-second deadline. A failed
  attempt that commits nothing backs off per container: 1 minute, doubling to
  30 minutes. Device-container creation backs off the same way.
- `backups.commit` returns `queued_files` and `queued_bytes`; the request clears
  once the user has nothing left to commit.

Client note: iOS accepts only `staged` or `committed` when an upload completes.
A `failed` state can occur only when a content-addressed backup name already holds
different content, which is not expected in practice.

### Phase 2 detail

Android (`BackupWorker.kt`) and iOS (`AutoSync.swift`) send new photos to
`…/Photos/YYYY/MM/` by capture date in the phone's time zone. Files-source
backups keep the user's folder structure. A photo already saved under the flat
layout stays there: Android reuses a receipt's target when the content digest
and saved size match; iOS keeps receipted photos' recorded paths.

### Phase 3 detail

Implemented in `apps/lifedrive-identity/backup_containers.go`. Clients are
unchanged, because the `backups` storage area became the union of containers:

- A device's container (`lifedrive.device-backups/v1`, deterministic mark
  `device-backups:<device-id>`) is created on its first commit, together with
  the user MiMei (`lifedrive.user-root/v1`, database type, mark
  `user-root:<user-id>`), which references Files, Identity, the legacy container
  and every device container, and is committed with `MMBackup`. A database MiMei
  with nothing written has no `cur` to back up, so the service first writes the
  reference list to the `containers` key.
- After a Leither restart the cached session is dead; a failed container
  creation forgets the session and reports the underlying error.
- A device's folder keeps its path (`/Phone sync <id>/…`) inside its own
  container, so a path means the same object in any container.
- `drive_list` and `trash_list` merge all containers; a listing below the root
  asks only the containers holding that folder, and a container that fails marks
  the result `truncated`.
- Reads, moves, copies, folder creation, shares, file tickets and
  copy-to-Files go to the first container holding the path; a new path under a
  device's sync folder belongs to that device, otherwise to the legacy container.
  Read lookups are cached for 30 seconds so a ranged read does not list a large
  folder on every chunk.
- Trash, restore and purge apply to every container holding the path, because a
  device folder can exist both in its own container and in the legacy one.
- Revocation takes the Files gate and every backup-container gate.
- Forgetting a device keeps its container in the backups area
  (`retired_backup_mids`).
- Uploads committed to the legacy container by earlier builds are recognised
  there and not committed again.

### Phase 4 detail

- "Commit now" is on the Synced source page on Android and iOS, with the footer
  "Your node commits new backups overnight. Your other nodes receive them after
  that, or right away when you commit now." The web client has no button yet.
- The service records each version it commits to a device container and deletes
  versions beyond the last 10 with `MMDelVers`, so deleted backups release
  space. The legacy container is not pruned.

## 5. Assumptions and fallbacks

| Assumption | If it proves wrong |
|---|---|
| `MFSetCid` keeps pinning the whole tree | If Leither pins incrementally, commit more often; phases 2–4 still help |
| Node Files tree is dependable | Only commit time uses it (rule 2); backoff prevents pile-up (rule 4) |
| `IpfsAdd` plus `FilesCopy ipfs/<cid>` stays the fastest working import | Replace the import function (rule 6) |
| Only its own device writes a device MiMei | All writes already serialize through the per-MiMei gate |
| Synchronization carries `last` only (confirmed) | "Commit now" and the queue-size trigger bound the delay |
| Content referenced from a remote node arrives lazily (confirmed) | Readers on another node show "not yet available" and retry |

## 6. Verification results (2026-09-16/17, minipc)

| Check | Result |
|---|---|
| `IpfsAdd` then `FilesCopy` | `/ipfs/<cid>` fails with "file does not exist"; `ipfs/<cid>` works at once, 80 MB copied in 0.47 s after its add |
| Batch commit from the Mate 30 | 21 batches overnight, 0 failures; 64 files take 680–860 s |
| Batch commit from the Android emulator | Batches of 3 in 35–40 s |
| Device container and user MiMei created on first commit | Yes, for four devices |
| Version retention | Mate 30 container holds exactly 10 versions after 30 commits |
| Commit policy | Backlog drained by 04:30; 160 files queued after 05:00 wait for the next trigger |
| New photos in year/month folders | Yes (`…/Photos/2021/06/…`) |
| Photos already backed up under the flat layout | Not uploaded again |
| Merged listing and trash across containers | Yes; a legacy file trashed and restored into a device folder |
| Commit now | Toast shown; the queued batch committed |

With the staging-MiMei import (2026-09-16 night), throughput was about 10 s per
file, almost all in `MFSetData` over RPC, and each commit's pin took
milliseconds.

With `IpfsAdd` (2026-09-17 morning), a 104 KB add first took 9 s: `IpfsAdd`
sends progress messages to the calling session, the session's queue holds ten,
and once it was full every send waited 3 s (`sendmsg-timeout`). Draining the
queue with `PullMsg` during a batch brought adds to several per second. The
commit then became the cost: `MFSetCid` on the Mate 30 container pinned
19,616 blocks in 3 m 02 s to 3 m 31 s per 64-file batch, beyond the 3-minute
deadline, with load average up to 31. The next pass found each timed-out batch
in `last` and marked it committed. Files added through a staging MiMei were
already pinned by its version, which likely kept those pins fast; unpinned
added blocks make the recursive pin do the work. The queue was stopped by
restarting the service and left for the commit policy.

Leither logs every
`household_request` packet in full (about 7 MB per upload chunk), which drove
load average to 19 with 31% iowait during uploads.

## 7. Requests to the Leither team

The app-side answer to item 5 is now the household catalog in
[Hybrid Storage](LIFEDRIVE_HYBRID_STORAGE.md): file bytes are referenced by a
database MiMei instead of being committed as a directory tree, so a commit no
longer pins the drive. (The interim design, [Backup Rolls](LIFEDRIVE_BACKUP_ROLLS.md),
was removed.)

1. **Incremental pinning.** When a MiMei's previous version is pinned, pin only
   the new blocks of the next root (as `ipfs pin update <old> <new>` does), or pin
   asynchronously after the version is recorded. The shared Files MiMei cannot be
   partitioned or deferred, so this is required as Files grows.
2. **Recommended commit for a directory tree.** The Leither file-operations
   guide warns against passing a `FilesFlush` CID to `MFSetCid` but offers no
   directory alternative.
3. **Node Files tree hang.** On 2026-09-16 `files ls /` did not return within
   120 s while `mm://` listings answered in 353 ms. A stuck `MFCopy` from a CLI
   `mimei cp mm://<mid>:last …` test (hung 219 s, client killed) may hold the
   lock.
4. **Log volume.** `Leither.log` rotated a 270 MB file every 2–3 minutes. It
   logs each request packet in full, including upload bytes, saturating disk I/O.
5. **Skip or narrow the commit pin for backups.** The Leither team says backup
   files need not be pinned. `MFSetCid` still pins the whole new root: 19,616
   blocks in 3 m 31 s for 64 new files.
6. **Message queue stalls `IpfsAdd`.** When the calling session does not pull
   messages, each progress message waits 3 s for a full queue, turning a
   sub-second add into about 9 s.
7. **`MFOpenByPath` panic** with create flags on a type-1 MiMei
   (`mmfs.(*MTreeFS).OpenFileForFind`, `MTreeNode2WebDav.go:281`).

## 8. Current state (2026-09-17)

- minipc runs this implementation; previous binaries are kept under
  `lifedrive-identity-linux-amd64.backup-<timestamp>`.
- minipc runs the `IpfsAdd` import with the message drain.
- 2,400 uploads are committed; about 320 Mate 30 uploads wait for the commit
  policy. Each commit of that container currently pins its whole tree for over
  3 minutes (section 7, item 5).

Rechecked on Leither V0.24.27 (2026-09-19, minipc; details in
[Leither and MiMei, section 5.7](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md#57-improvements-and-open-costs-rechecked-on-v02427)):

- **FilesRm is no longer administrator-only.** A household session that
  created a tree under `/lifedrive-work` can remove it again (mkdir, recursive
  `FilesRm`, verified gone, 1 ms). The identity-service workaround that
  borrowed a local administrator passport for staging cleanup was removed and
  shipped in LifeDrive 0.7.37.
- **The commit pin is still whole-tree.** Since the 2026-09-18 upgrade the pin
  is skipped only when the exact root CID is already recursively pinned
  (`IpfsPinAdd skipped … already recursive-pinned`). Committing a changed root
  still re-pins everything: a probe copied the Mate 30 container (19,756
  blocks) and committed after adding one empty directory -- `MFSetCid` took
  3m44.5s, and 2m26.4s on the next change. Section 7 items 1 and 5 remain
  open; the commit policy, per-device containers and 3-minute commit deadline
  all remain necessary.


## 9. Backup rolls and scheduling follow-up (2026-09-19)

[Backup Rolls](LIFEDRIVE_BACKUP_ROLLS.md) were briefly installed on minipc, where
the six existing content containers were explicitly reset at the user's request.
The roll code was then removed before being committed, and the quiet-hour
scheduling of this plan no longer applies: the household catalog in
[Hybrid Storage](LIFEDRIVE_HYBRID_STORAGE.md) commits database transactions in
each request and batches catalog backups. That design's measured costs are in
[Leither and MiMei §5.8](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md#58-database-mimei-behaviour-verified-on-v02427).
