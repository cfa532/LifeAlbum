# LifeDrive Backup Storage Plan

**Status:** Approved direction, not implemented beyond Phase 1 groundwork
**Date:** 2026-09-16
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
[Leither and MiMei, section 5.6](LEITHER_AND_MIMEI.md#56-commit-cost-and-node-files-behavior-verified-on-v02423).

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
   `FilesCopy("/ipfs/<cid>", workPath)`. Fallbacks: `MFTemp2Files` (needs the
   `mimei` service grant) or per-file staging MiMei (the previous design).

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

### Phase 1 detail (partly built, not committed)

Built in `apps/lifedrive-identity` and deployed to minipc for testing:

- Batches group accepted uploads by user and storage area, up to 64 files or
  512 MiB.
- Per batch, under the drive gate: rebuild the work tree once; for each file,
  `IpfsAdd` the received original and `FilesCopy /ipfs/<cid>` into place; record
  the CID; one `FilesFlush`; one `MFSetCid`; read each file back.
- A commit whose reply was lost is recognized next pass: the recorded CID is found
  at the target in `last`, and the upload is marked committed without rewriting.
- A target that already holds the same content is marked committed. A target that
  holds different content is marked `failed` (`lifedrive.file.already_exists`),
  logged once, kept on disk and never retried. Listings report
  `storage_state: "failed"` with `storage_error`.
- A batch waits for 15 seconds without incoming bytes, but at most 2 minutes, and
  holds no lock while waiting.
- `MFSetCid` and `IpfsAdd` use a 3-minute RPC deadline; other calls keep 45 s.
- Existence checks list the parent directory instead of calling `FilesStat`, which
  walks a whole directory subtree.
- Commit failures log the step (`add`, `copy`, `flush`, `set_cid`, `read_back`)
  with paths and identifiers redacted.

Remaining for Phase 1: the commit trigger policy (idle window, manual request,
queue size) and the Leither responsiveness probe with backoff.

Client note: iOS accepts only `staged` or `committed` when an upload completes.
A `failed` state can occur only when a content-addressed backup name already holds
different content, which is not expected in practice.

### Phase 3 detail

- Provisioning a paired device creates its backup MiMei and adds a reference from
  the user MiMei, then commits the user MiMei.
- Uploads from a device are staged and committed to that device's MiMei.
- Another device may browse a device MiMei through the node. Deleting another
  device's backups (Synced → Delete) goes through the same per-MiMei gate.
- Removing a device keeps its backup MiMei unless the user deletes the backups.
- Synced on iOS, Android and web enumerates the user MiMei's device references
  and the legacy archive.

### Phase 4 detail

- "Commit now" explains its purpose: making new backups available on the user's
  other nodes immediately.
- Old versions keep their roots pinned until deleted. Each device MiMei keeps
  the last N versions (N to be decided) so that deleted backups release space.

## 5. Assumptions and fallbacks

| Assumption | If it proves wrong |
|---|---|
| `MFSetCid` keeps pinning the whole tree | If Leither pins incrementally, commit more often; phases 2–4 still help |
| Node Files tree is dependable | Only commit time uses it (rule 2); backoff prevents pile-up (rule 4) |
| `IpfsAdd` of a local path, then `FilesCopy /ipfs/<cid>`, works for the owner session | Replace the import function (rule 6) |
| Only its own device writes a device MiMei | All writes already serialize through the per-MiMei gate |
| Synchronization carries `last` only (confirmed) | "Commit now" and the queue-size trigger bound the delay |
| Content referenced from a remote node arrives lazily (confirmed) | Readers on another node show "not yet available" and retry |

## 6. Verification when Leither is responsive

1. `IpfsAdd(sid, localPath)` succeeds with the owner's session, and whether it
   pins the added file.
2. `FilesCopy("/ipfs/<cid>", workPath)` succeeds immediately after the add.
3. One batch commits end to end from the Android emulator, and a second
   "Sync now" skips unchanged photos without re-reading them.
4. `MMAddRef(user, childMid)` and a references-only commit of the user MiMei are
   fast, and synchronizing to another node brings each child's `last`.
5. Phase 1 backoff holds while Leither is unresponsive.

## 7. Requests to the Leither team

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
4. **Log volume.** `Leither.log` rotated a 270 MB file every 2–3 minutes.
5. **`MFOpenByPath` panic** with create flags on a type-1 MiMei
   (`mmfs.(*MTreeFS).OpenFileForFind`, `MTreeNode2WebDav.go:281`).

## 8. Current state (2026-09-16)

- minipc runs the Phase 1 groundwork build; its previous binary is kept under
  `lifedrive-identity-linux-amd64.backup-<timestamp>`.
- Testing stopped because the node Files tree was unresponsive.
- Accepted uploads from the Mate 30 and the emulator are safe in `incoming/`.
- Leftover test MiMei in the owner's space: `x3FEpPLzM-x5AH8hgezg-AKvqMG`,
  `JvN-DM5tu-rt8Xukt1EqFlZB6Um`, `hXniOvHPiVMJfhsXnV7S5emTaYa`.
- About ten uploads still record staging MiMei from the previous design; release
  them after Leither is healthy.
- Identity-service changes are not committed to Git.
