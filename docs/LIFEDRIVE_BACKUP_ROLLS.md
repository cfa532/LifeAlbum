# LifeDrive Backup Rolls

> Superseded (2026-09-19): the roll implementation has been removed in favour of the household catalog in [Hybrid Storage](LIFEDRIVE_HYBRID_STORAGE.md). Rolls were never committed to the repository and never provisioned: minipc's state is still version 1 with no rolls. This document is kept as the design record and for the §9 reset receipt.

**Status:** Historical design. Briefly installed on minipc (§9); removed from source on 2026-09-19.
**Leither version observed:** V0.24.27 (minipc, 2026-09-19)
**Scope:** Time-scoped backup containers ("rolls") that bound every backup
commit's pin to the current month of one device, instead of the device's whole
history. Identity service only; iOS, Android, web and the MApp are unchanged.
**Depends on:** [Backup storage plan](LIFEDRIVE_BACKUP_STORAGE_PLAN.md)
phases 1–3 — batched commits, per-device containers and merged listings,
implemented; [Leither and MiMei](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md) sections 5.6–5.7 —
pin behavior, verified.

## 1. The cost being removed

Every `MFSetCid` pins the MiMei's whole new root recursively; only a root CID
that is already recursively pinned is skipped (Leither and MiMei, section 5.7).
The commit policy bounds how *often* a container commits, not how *large* each
commit's pin is. The Mate 30 container held 2,143 photos (19,756 blocks) by
2026-09-18 and every overnight batch re-pinned all of it:

| Commit on V0.24.27 | Cost |
|---|---|
| Changed root of the 19,756-block container (empty-directory edit, not a 64-file batch) | 3m44.5s, then 2m26.4s |
| Same tree, unchanged root (skip path) | 3 ms |
| ~1,000-block tree, warm | 128–164 ms |
| ~1,000-block tree, first after idle | ~7 s |

The per-device containers of phase 3 stopped devices from blocking one
another, but each container still grows without bound while it keeps
receiving commits.

## 2. Why rolls, not nesting

The pin boundary is the MiMei root, not a directory branch. Rearranging one
big tree into deeper directories does not help: the recursive pin still
visits every block (Leither and MiMei, section 5.6). What does help is the
one boundary Leither does not charge for: a MiMei reference. A reference is a
MiMei ID, not part of the parent's DAG — committing a child costs the parent
nothing, `MMAddRef` is cheap and synchronous, and a references-only commit of
the parent is cheap (maintainer-confirmed). Leither synchronizes one level of
references, which is exactly the user-root → container shape LifeDrive
already runs.

A roll therefore makes the "small branch" the commit root: the branch is its
own MiMei, referenced from the user MiMei.

## 3. Design

### 3.1 Roll identity

- Mark: `device-backups:<device-id>:<YYYY-MM>` (node local time), with an
  optional sequence suffix from the size guard (3.6). Extension, MiMei type,
  rights and gates are identical to today's device containers.
- A durable local allocation is made on acceptance. The worker provisions the
  MiMei and its parent reference later, under per-roll backoff; accepting an
  upload makes no Leither calls.
- A roll freezes for newly accepted paths. Previously allocated backlog,
  receipt reconciliation, explicit moves/copies, trash, restore and purge can
  still commit to an older roll. Freezing is a routing rule, not immutability.

### 3.2 Ownership chosen at accept time

The upload record stores a reserved `RollKey` when accepted. Node local time
chooses its month; a clock rollback cannot reopen an earlier month. Reservation
state is fsynced before the accepted upload journal is fsynced and acknowledged.
A crash between these saves may waste capacity, but cannot overallocate it.

The worker checks existing paths across all containers, defers on an unavailable
container, provisions the allocated roll only for a genuinely new path, and
persists `ContainerMID` before importing any bytes. Existing paths keep their
owner, including receipt reuse and lost commit replies. The existing conflict
policy remains: identical content reconciles; different bytes at an occupied
path are retained locally as a failed upload, never silently overwritten.
Batches target one physical MID, including backlog across month boundaries.

Each user's durable `backup_rolls` registry records device, month, sequence,
MID, reserved file/byte counts and retained versions. It survives forgetting a
device. State becomes version 2 when the first roll or multi-container edit is
saved; old binaries reject it rather than silently dropping the new metadata.
Old accepted uploads are allocated before processing; a missing acceptance
timestamp uses node time. Existing bytes are not relocated by an upgrade.

### 3.3 User-root references

Creating a roll follows today's container-creation sequence: write the new
reference into the user MiMei's `containers` key and commit the parent with
`MMBackup` — a references-only commit. The user MiMei then references Files,
Identity, the legacy container, every frozen device container and every roll.
Reference count grows by about twelve per device per year; freezing means old
references never change again.

### 3.4 Commit policy

The batch key extends from (user, area, device) to (user, area, device,
roll). Until the Leither commit bug is fixed, the default `scheduled` policy
keeps quiet hours 02:00–05:00 node time, commit-now, 500 files or 2 GiB queued,
24 h oldest age, 64-file / 512 MiB batches and the 3-minute commit deadline.
Backoff is per physical roll; allocation/provisioning has its own roll-key backoff.

Scheduling is a temporary workaround, not a requirement of the storage model.
After the upstream fix is verified on the deployed Leither build, set the private
identity configuration's `backup_commit_mode` to `continuous` and restart only
the identity service. Durable acceptance wakes the worker directly; it skips
quiet-hour, queue-age/size and ingress-idle deferral. Batching, durable receipts,
readback and failure backoff remain. The recovery timer only retries interrupted
or failed work; no scheduled commit job is needed. Do not enable this based only
on a version number or assume the upstream fix has already landed.

### 3.5 Retention, trash, revocation, listings

Everything that already treats containers as a union keeps working, because a
roll is a container:

- `mmversions` supplies actual numbered history, including initialization and
  commits whose replies were lost. After successful mutations, `MMDelVers`
  prunes all but the newest 10 numbered versions. Failed pruning preserves
  history and retries on a later mutation.
- Moves, copies, trash, restore and purge apply to every container holding the
  source. A durable edit plan records source CIDs and completed partitions;
  retrying the same operation reconciles lost replies and resumes unfinished
  work. Conflicting edits and backup uploads wait until it finishes. Leither
  provides no cross-container transaction, so readers can observe an incomplete
  edit after a failure; the request never reports success for a partial edit.
- Copy to Files and sharing assemble a complete immutable folder union before
  copying/publishing. Conflicting same-path content fails explicitly. Temporary
  union assembly is limited to 100,000 inspected entries and 64 merge levels;
  exceeding either fails rather than publishing a partial folder.
- `drive_list` and `trash_list` merge all containers; a listing below the
  root asks only the containers holding that folder; read lookups stay cached
  30 seconds, invalidated after mutations. Failed reads are never cached as empty.
- Revocation takes the Files gate, the parent-reference gate and every roll gate.
- Forgetting a device keeps its rolls in the backups area, exactly as its
  container is kept today (`retired_backup_mids`).
- Logical purge does not promise immediate physical reclamation: older retained
  versions may still reference bytes, and Leither garbage collection is separate.

### 3.6 Guard rail: roll size cap

The month boundary is the primary rule. Each roll accepts at most 1,000
reservations or 2 GiB of declared incoming bytes before the next allocation
opens `-2`, `-3`, and so on. Pending files count before any commit, so a stalled
queue cannot overfill a roll. Retries of an existing accepted transfer reuse its
reservation. Failed/reconciled transfers and interrupted saves may leave unused
reservations; they are not subtracted or reused. Explicit folder edits may
change an old roll's size; these are not new automatic-backup allocations.

A single file over 2 GiB gets an otherwise empty roll, and the next file opens a
new roll. This bounds ordinary intake, not the pin time of one huge video. File
count and bytes are proxies for DAG size, not a guaranteed latency budget.

## 4. What deliberately does not change

- **The Files drive stays one MiMei.** Its renames, moves and uploads must
  reach every device promptly, Leither has no cross-MiMei transaction for a
  move between partitions, and shares, read tickets, trash and the listing
  cache would all become multi-container lookups. Bulk data belongs in
  backups, not Files; if Files ever grows to thousands of objects, the same
  roll/reference pattern can be applied to top-level folders then.
- **The client contract.** Targets, receipts and `backups.commit` are unchanged.
  All new Backups uploads use durable node staging; older scratch transfers can
  finish through their existing path. Files uploads retain their existing path.
- **The large-library boundary.** The complete recursive listing still caps at
  10,000 objects. Mobile backup workers refuse a truncated inventory. Rolls
  reduce pin cost, but do not solve that separate reconciliation limit;
  pagination/source-scoped inventory requires client work.
- **No migration.** Existing per-device containers and the legacy container
  remain referenced and readable; they simply stop receiving new paths and
  become the first frozen rolls, as the legacy container already did for
  phase 3.

## 5. Expected commit cost

A heavy month on the observed phone is a few hundred photos, roughly 2,000–
3,000 blocks. Committing the current roll then costs ~130–500 ms warm (the
measured ~130 ms per 1,000 blocks) and at most tens of seconds cold at the
worst observed ~11 ms/block rate — versus 3m44.5s today. These are estimates, not measured roll-performance guarantees. Ordinary intake
stops growing a roll at its month or reservation boundary, while explicit edits,
large individual files and cold-node behavior can still produce slow commits.

## 6. Failure modes

| Case | Behavior |
|---|---|
| Month boundary during a backlog drain | Two batches, one per roll (3.2) |
| Replacement into a frozen roll | Commits there once; pins that roll once |
| Roll creation fails | Existing creation backoff applies; uploads stay queued on disk (node disk is the queue) |
| Clock skew on a phone | Roll chosen by node local time at accept; the capture-date folder path (phase 2) is independent |
| Many rolls per device | Listing fan-out bounded by per-folder container selection; user-root references grow with months and size-cap splits; cold lookups still fan out |

## 7. Staging verification plan (minipc)

1. Deploy the candidate service; upload from one device; confirm the first
   roll is created with the expected mark and a references-only user-root
   commit.
2. Measure per-batch `MFSetCid` durations in `Leither.log` across an overnight
   drain; compare with the 19,756-block baseline.
3. Force a month boundary (or size-cap rollover): confirm the new roll opens,
   the old roll freezes, and both appear in merged `drive_list`/trash.
4. Re-upload a receipted path from the old roll; confirm it commits in the
   owning roll and not the current one.
5. Commit-now; confirm another node receives both rolls through the user-root
   references.
6. Re-check union-listing latency with 15–25 rolls.

## 8. If Leither ships incremental or asynchronous pinning

Rolls remain valid. Once the commit bug is fixed and verified, remove the
scheduled-commit workaround by switching to continuous mode (§3.4). Accepted
uploads then trigger commits directly. No data migration, roll redesign or
phone update is required for that policy change. Durable staging and retries
remain useful for ordinary node/network failures.


## 9. Implementation and MiniPC deployment receipt (2026-09-19)

Implemented and installed directly on MiniPC from the current `main` working
tree. This is an identity-service development deployment, not an npm release;
the published LifeDrive application/version metadata was not changed.

- Linux/amd64 binary SHA-256:
  `e42062e14187f0b8adbf1a856e14946d5f95677b02d9c2fac32ec984bd4e544c`.
- At the user's explicit request, the reset cleared all six household Files and
  Backups containers, their historical versions and trash, four share records
  and their published copies, and 2,263 upload-journal records plus local staged
  content. One account and 12 device pairings were preserved. No app files,
  authority keys or identity containers were deleted.
- After startup, every content container reported zero root entries and one
  empty committed version; shares, upload links and held deliveries were zero.
  The reset marker was absent and the service health endpoint succeeded.
- Only the identity service was restarted. Leither's process remained PID
  `343391` throughout. Its pinning bug was not changed by this work.
- Commit mode remains `scheduled` on this node until the upstream fix is
  verified. Continuous mode is implemented but was not enabled speculatively.
- Validation: Go compilation, static inspection, whitespace checks, binary
  checksum equality, actual reset readback and service health. No tests or
  synthetic uploads were run, following the project's instruction. The rollover,
  failure-injection, multi-roll folder and multi-node performance scenarios in
  §7 remain unexecuted; there were zero provisioned rolls immediately after the
  empty-state reset, because creation is lazy.

An ordinary software upgrade does not reset content. This was an explicit,
one-time operator action. Automatic backups may refill the drive from devices'
local originals after restart. Physical block reclamation follows Leither's own
reference tracking and garbage collection; no node-wide collection was forced.
