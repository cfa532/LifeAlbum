# Separate Files and Backups storage

> Storage update (2026-09-19): [Hybrid Storage](LIFEDRIVE_HYBRID_STORAGE.md) is authoritative for household storage: the database catalog, per-request transactions with batched backups, migration and client reconciliation. Conflicting file-tree and roll descriptions below are historical.

Implemented on 2026-09-10 following the user's clarification that Files is a
standalone storage area and approval to discard old testing data without a
migration.

## Storage contract

Each household account has three distinct private File-type MiMeis:

| Container | Contents |
| --- | --- |
| `drive_mid` | Regular user files, manual uploads and Files trash |
| `backup_mid` | Automatic Photos/iOS Files copies, grouped by device/source, and backup trash |
| `identity_mid` | Profile, enrollment and authorization records |

The new backup container has mark `backups:<user_id>` and extension
`lifedrive.user-backups/v1`. It is created under the user's existing authority,
with verified private rights and a readable committed root. The account journal
and identity MiMei retain its ID. Existing users receive it before the identity
service accepts requests; new users receive it during enrollment.

Every storage request selects `storage_area=files|backups`; absence means Files.
The service resolves the actual MID from its own account record. Unknown areas
fail. Client-supplied MIDs cannot override routing. Upload sessions, upload
status, abort cleanup and file tickets carry the area. Every download chunk
continues to check enrollment and expiry.

Each container has an independent staging root, committed tree, history and
trash. Mutations share an account gate so revocation drains writes to either
area and copying between areas cannot race another mutation. The copy operation
reads committed Backups, writes Files, refuses existing destinations and checks
the committed content hash. It never moves or deletes the source backup.

This separates storage containers, not disks. Leither may deduplicate identical
content blocks. Node-wide capacity limits remain unchanged; separate per-area
quotas, retention controls and disk-failure protection are not implemented.

## Clients

- iPhone **Files** and the iOS Files extension use ordinary storage only.
- **Synced → Photos / iOS Files → device** uses Backups, with scoped browsing,
  search and Backup Trash. Manual import controls remain in Files.
- **Copy to Files** creates an ordinary copy without changing the backup.
- The web browser has Files, Backups, Trash and Backup trash navigation.
- Object identity, preview/download caches, media URLs and file-size caches carry
  the area, preventing equal paths from selecting the other area's content.
- Old combined listing caches are not reused. Auto sync retains source consent
  and selected-folder bookmarks but resets prior completion receipts once.
- Updated clients reject a node that does not confirm separate storage routing.
  Older clients must be upgraded before they can send backups to the new area.

## Data and deployment

There is no automatic migration or general-purpose data wipe in the upgrade.
On MiniPC only, maintenance explicitly removed one old top-level `Phone sync`
test backup folder from ordinary Files and purged its trash entry. Identities,
keys, device enrollments and other files were retained. Prior MiMei versions
may retain the old content; this cleanup is not secure erasure.

The Linux identity binary was installed directly on MiniPC. Only
`lifedrive-identity.service` was restarted; Leither was not restarted. The
signed app and embedded File Provider were installed on cPhone. The web bundle
was updated through the node's existing publisher. This was a development-node
update, not an npm installer release; the official version was not changed.

## Validation and limits

- Native Linux build, signed iPhone app/extension build and production Vue build
  succeeded; whitespace/static review completed.
- MiniPC service health passed and the active account has distinct Files and
  Backups container IDs.
- The committed backup root was read back under the account authority; anonymous
  MiMei reads and directory access were denied.
- The live node served the exact built web bundle; the installed service binary
  also matched its build hash. The final iPhone app was installed at 19:53 Taipei.
- The earlier storage-area build launched successfully. Automatic launch after
  the final installation lost its CoreDevice connection; final launch is not
  confirmed. Open LifeDrive manually. Full interactive backup, restore and
  cross-container copy flows have not been revalidated for this change.
- No automated test suite was run, following the project workflow preference.

Identity binary SHA-256:
`90f155e56bf867e1293a2fc74b9d569c45e363df5304f9f027a230393ae80c4e`

Web bundle SHA-256:
`a382ba57c738ac7afdc5820f8b2d1c69ce1ceae06b1f8c8c21502f7387d96b9f`

The earlier WeChat experiment remains closed: that backup flow requires
physically attached external storage and rejects the LifeDrive File Provider.
See [WeChat discovery](LIFEDRIVE_WECHAT_SYNC.md).

## Photos listing correction (2026-09-10)

After enabling Photos, the user reported an empty backup view while the app
said it was copying. Read-only node inspection found nine photo resources
(1,798,137 bytes) in the correct Backups/Phone sync/Photos tree and zero photo
resources under a Photos backup path in ordinary Files. This established that
copies had arrived in the separate container.

The worker previously notified the browser only at the end of a complete sync
pass. A large library or cancellation could leave the in-memory backup listing
empty even after successful commits. Auto sync now publishes its initial
committed listing and each confirmed folder/file addition directly to the
backup browser. Pending older reads are invalidated so they cannot erase new
rows. Opening a source's backup list also refreshes existing copies. No backup
data is deleted or recopied by this display fix. No automated suite was run.

The signed app/extension build passed and the fix was installed on cPhone at
20:14 Taipei on 2026-09-10. Interactive confirmation of the refreshed Photos
view remains pending. No node update was needed for this display correction.

## Empty Trash (2026-09-10)

Files Trash and Backup Trash now each offer **Empty Trash** on iPhone and web.
The action is disabled when empty or while a mutation is running. Confirmation
names the selected trash area and explains that folder contents are included
and the deleted items cannot be restored from Trash. Cancelling makes no writes.

The confirmed list is deleted sequentially through the existing area-scoped
purge operation. Successful deletions disappear immediately; partial failure
reports the completed count and leaves unconfirmed items visible. The iPhone
pauses its sync worker during the operation and binds deletion to the original
account and selected area. New unrelated entries are not added to the batch.
This adds a user action; deployment does not itself empty either trash.

No new server endpoint is needed. No automated tests or actual trash-clearing
operation were run while implementing this feature.

Validation: signed iPhone app/extension and production Vue builds passed. The
app was installed on cPhone at 21:42 Taipei on 2026-09-10. The web update was
published and its live SHA-256 matched the build:
`5651892bc589a4a5f0eab072432274f3b62ec66ce9165a09cf72861264552b04`.
Neither trash was cleared during deployment.

## Oldest-first backups and source-date progress (2026-09-10)

Photos are processed by capture/creation date ascending, falling back to asset
modification date when needed. Stable asset IDs break equal-date ties. All
resources belonging to an asset, including the video in a Live Photo, must be
confirmed before its source date advances the displayed progress.

iOS Files inventories all selected folders before uploading and sorts their
combined file list by modification date ascending, falling back to creation
date. Folder IDs and paths break ties; folder-selection order no longer controls
upload order. Undated items are processed first but do not invent a date. If a
folder cannot be inventoried, the source pauses rather than silently skipping
possibly older files. A failed file stops that source's pass. If the source date
changes between inventory and the coordinated snapshot, the next pass rebuilds
the order before uploading it.

Auto sync and each source's backup browser show the newest source date confirmed
in the current/latest scan, distinct from the wall-clock **Last completed** time.
The progress is rebuilt oldest-first each pass and persisted between launches.
Existing copies count only after their saved revision and node presence are
checked; no receipt or date advances on a failed upload. The date describes
confirmed items, not a promise that every item on that calendar day completed.

This is an iPhone-worker and UI change. Storage areas, backup paths, existing
receipts and node data are preserved. No node or web update is required. The
signed app/extension build and static whitespace checks passed; no automated
tests were run. Interactive validation of ordering is still pending.

Installed on cPhone at 21:47 Taipei on 2026-09-10.

## Interrupted backup uploads (2026-09-10)

During the slow-backup investigation, cPhone had Photos enabled and iOS Files
disabled. Its cached endpoint was the node's public address, not a gateway.
The phone prepares an original locally (downloading from its source provider
when necessary), hashes it, then sends encrypted chunks directly to the node.
Bootstrap entry pages discover addresses; they do not carry backup payloads.
The native identity service writes to Leither on that same node.

The node was not CPU-, disk-space-, or I/O-bound in the observation. A 132,097,872
byte video reached an offset of 35,651,584 bytes, then its upload disappeared
without a committed file. The user confirmed that screen locking caused apparent
restarts. Static review established why: scene inactivity cancelled the worker,
and `DriveClient.upload` unconditionally aborted its staged upload on cancellation.
The generic "Copying" message hid the acknowledged byte count.

Backups now persist one interrupted-upload checkpoint per source in the existing
account/app/device-scoped preferences. A target filename includes the content
digest; only the same target and size can resume. The worker reacquires source
access and prepares/hashes the source again, then queries the node's authenticated
`upload_status` for the actual offset, including bytes whose reply was lost.
Suspension or transport errors retain the handle; successful completion clears
it. A committed file discovered after a lost completion reply also clears its
matching checkpoint. Manual uploads keep their existing abort behavior.

The existing node binds handles to user, enrolled device, and storage area and
expires them after 30 minutes without successful writes. Expired handles start
afresh; resumption is not indefinite. Changed source content starts a separate
upload rather than combining revisions. At most two checkpoints are retained
locally; abandoned node handles remain subject to the existing expiry cleanup.

Foreground backup now prevents automatic screen locking. Manual locking or
leaving LifeDrive still pauses work. Status distinguishes source preparation,
connecting, confirmed upload percentage/bytes, and final node commit. No
background-execution guarantee or throughput increase is claimed. Photos still
precede iOS Files within a pass, and files are sent sequentially. No node update
is needed. Signed iPhone build and static checks passed; no tests were run.
Interactive lock/resume verification remains pending.

Installed the signed app and File Provider extension on cPhone at 22:11 Taipei
on 2026-09-10. Existing settings and backup receipts were preserved.

## Continuing a backup in the background (2026-09-10)

The user subsequently requested continued transfer while LifeDrive is in the
background. cPhone reports iOS 26.6.1, which supports Apple's
[`BGContinuedProcessingTask`](https://developer.apple.com/documentation/BackgroundTasks/performing-long-running-tasks-on-ios-and-ipados)
for foreground user-initiated work that continues with background CPU and network
access. This supersedes the foreground-only lifecycle described above.

Enabling a source, selecting backup folders or tapping **Sync now** submits a
uniquely registered, queued continuous task. Ordinary periodic scans never
submit one. The app requests the `processing` background mode and allowlists its
task identifier prefix; it requests no GPU or unrelated background capability.
Until iOS grants the request, backgrounding still saves and pauses the worker.
The launch handler resumes a waiting worker or adopts the running pass. Once
granted, scene inactivity no longer cancels it. The same encrypted direct-node
protocol and storage-area authorization remain in use.

Each grant ends after one scan of the enabled sources, rather than keeping the
one-minute polling loop running in the background. Checked items and acknowledged
upload bytes advance system progress; the remaining fraction of each item is
reserved for its node commit. Progress is monotonic within a grant and no fake
heartbeat is reported while waiting on a source or network. Expiration or system
UI cancellation cancels the worker, preserves its upload checkpoint, and requires
another user action to restart. Sign-out, identity changes and disabling all
sources cancel the grant and any queued request. Completion and failure release
the grant. The app reports request rejection instead of claiming background
support was granted.

This does not promise unlimited or scheduled unattended execution. iOS can delay
or terminate the job, and force-quitting ends it. Providers can still refuse
locked-device reads. The node's 30-minute unfinished-upload expiry is unchanged.
On iOS below 26, the app keeps the foreground/resumable behavior and explains that
limit. Static plist validation, whitespace checks and the signed app/extension
build passed. No tests were run; actual background/lock continuation still needs
on-device verification. No server update or installer release is required.

Installed the signed update and File Provider extension on cPhone at 22:33
Taipei on 2026-09-10. Tap **Sync now** in Auto sync to request the first
background pass with this build; app launch alone does not submit a user-started
continuous task.

## Immediate backup edits and shared Trash presentation (2026-09-10)

The iPhone now uses storage-area-scoped optimistic changes for both ordinary
Files and backup folders. Rename/move updates the selected subtree immediately;
Copy to Files adds its preview in Files while preserving the backup source.
Deletion removes the subtree immediately and adds a matching Trash entry.
Restore and permanent deletion update their rows immediately. Each selected
root settles independently, with failure restoring only its own rows. Source
locks prevent changes to a copy still in progress. Refreshes and incremental
backup listings apply pending changes and invalidate older reads, so a stale
response cannot undo the visible edit. Batch results are checked against the
enrollment that started them.

Files Trash and Backup Trash now share the regular folder card/row label and
FileCover implementation, including grid/list preference, cover dimensions,
thumbnails, typography, names and file sizes. Original paths remain secondary
context; Restore, Delete for good and Empty Trash retain their existing scope.
Pending entries reuse cached covers but defer uncached reads until the mutation
settles, avoiding a premature missing-file failure cached as a missing preview.

The native Trash listing now returns content IDs. File reads, metadata, video
posters and read tickets accept a validated canonical Trash item in the caller's
own Files or Backups container. The iPhone reads `trash_path`, never the original
path, so reusing the original name cannot show the replacement file's contents.
Private staging/pending roots remain denied, and mutation path validation is
unchanged. This is read access to trashed objects, not public sharing.

The signed app/extension and Linux identity-service builds passed, together with
static whitespace checks. No tests were run and no user files were deleted or
restored for verification. MiniPC's updated identity service is active and its
health endpoint responds; Leither was not restarted. Native binary SHA-256:
`5cd2d99fe117342fc50a3c12d707fbfea798053c333112f05ff4bfaf3c4ac2c5`.
Rollback binary: `lifedrive-identity/trash-preview-rollback.pbiqg9` on MiniPC.
Interactive appearance and refusal/rollback verification remain pending.

Installed the signed app and File Provider extension on cPhone at 22:46 Taipei
on 2026-09-10, preserving pairing and backup preferences.

## Lightweight backup browsing (2026-09-10)

Backup folders and Backup Trash on iPhone now load listing metadata, cached
small thumbnails and bounded node video posters (JPEG payload at most 128 KB).
Items without a preview show their file-type icon. Previously, image covers
could download an original of up to 20 MB to downsample it on the phone. Backup
cover URLs now resolve only to an existing local copy, and the thumbnail store
independently refuses remote original-image URLs for backup objects. Local
images are downsampled directly with ImageIO. Backup text cards use icons.

Backup searches use filenames only; the content-search option is hidden and
the model refuses content searches for backup objects, so an ordinary Files
search preference cannot cause backup originals to download. Explicit open,
play and download remain available. Previously opened originals retain the
existing preview-cache policy; this change does not delete them or change the
complete backup data stored on the node. Ordinary Files behavior is preserved.

Signed app and File Provider build and static whitespace checks passed. No tests
were run. Interactive network/download verification remains pending. This is
an iPhone change; no node update or public installer release is needed.

Installed the signed app and File Provider extension on cPhone at 22:53 Taipei
on 2026-09-10, preserving pairing and backup preferences.

## Background completion lifecycle correction (2026-09-11)

The user reported an intermittent system backup-failure warning immediately
after switching apps. Static review found that `finish(success:)` cancelled
the scheduler request even for an already granted task before reporting its
result. It now completes granted tasks directly and cancels only queued
requests. A request-local completion result also survives delayed handler
delivery: a foreground pass that already succeeded is no longer reported as
failed by that stale callback. Actual failures and expiration still report
failure; unfinished backups are never marked successful to hide a warning.

Network path notifications now preserve a running worker when the new path
still meets the network preference, avoiding unnecessary cancellation and
rescanning. Loss of connectivity or a disallowed network still pauses work.
These are confirmed code defects, but the specific warning's cause has not
been established from device diagnostics. On-device background transition
verification remains pending; no tests were run.

Signed app/extension build and static whitespace checks passed. Installed on
cPhone at 09:41 Taipei on 2026-09-11. No node change was needed.

## Overnight upload retention and independent sources (2026-09-11)

The user reported an overnight interruption at 80%, a morning restart at 0%,
and Files never starting. Read-only inspection found 142 photo resources
(321,608,180 bytes) in Backups and 142 matching successful-copy receipts on
cPhone. Both sources were enabled with one selected Files folder, but there
were no Files receipts. An unfinished Photos video was 490,401,158 bytes, with
233,832,448 bytes acknowledged at observation. Completed backups had not vanished.
The exact overnight interruption and which progress indicator showed 80% were
not captured; the UI's upload percentage described the current file.

Two implementation limits were confirmed: all Photos ran before any Files, and
unfinished uploads expired after 30 minutes without writes. The native service
now retains backup uploads for seven days without successful writes. Ordinary
Files uploads retain 30 minutes. Device/user/storage-area binding, the global
64-upload admission cap, expiry cleanup and successful-completion cleanup stay
in force. New backup uploads and their subsequent writes receive the longer
expiry; already-expired staging is not recovered or revived by this update.
This is retained upload state, not a promise that iOS will run all night or that
staging survives a Leither data loss/restart.

Each enabled source now has one independent worker, with sequential oldest-first
processing inside it. They share a prepared device root but keep separate
listing snapshots, upload checkpoints and progress ranges. Source errors do not
cancel the other source. Structured cancellation drains both workers before
configuration changes or user file mutations proceed. The background grant ends
after both sources settle; it is successful only if both enabled sources finish.

The source UI retains successful-copy receipt counts and the latest confirmed
date across scans. Upload percentages explicitly say Current file. Listing and
receipt checks skip completed Photos; Files still snapshots/hashes to detect
changes. Aggregate system progress combines the independent source ranges and
can restart for a new pass; it is not a durable percentage of the whole library.

Signed iPhone/extension and Linux native-service builds passed; static whitespace
checks passed. No tests were run. Installed on cPhone at 09:53 Taipei and updated
MiniPC's native service without restarting Leither. Binary SHA-256:
`fca5806bf4ae0f0c1fc13b70f09418697a72f20b855110a92d2b37c9c182d693`.
Rollback: `lifedrive-identity/overnight-rollback.BuU5it`. Actual overnight
continuation and simultaneous source progress still need on-device observation.

Post-install read-only node observation found 145 backup files, still 142 photo
resources: three Files backups had now committed. Another pending backup upload
had a seven-day expiry, confirming the new retention policy was active. cPhone
was locked and refused an explicit foreground launch; foreground UI verification
remains pending. This observation does not verify an overnight background run.

### Final-save retry blocker

The user's screenshot then showed `lifedrive.upload.complete_failed`. Further
read-only diagnostics confirmed the large video's journal had all 490,401,158
bytes acknowledged, but `MFGetSize` on its recorded handle failed. The native
completion path closes that handle before `MMBackup` and tree publication; a
failure after closing left retries permanently reusing the invalid handle.

Completion now reopens only the journal-authorized scratch MiMei's `cur` when
the old handle cannot be read, then validates its actual size against the
declared size before committing. It does not bypass identity/area validation,
accept short files, delete staged bytes or overwrite an existing target. The
`MMBackup` RPC alone now has a three-minute deadline instead of the ordinary
45-second RPC deadline, within the service's five-minute HTTP response window.
The initial save failure's precise cause is unknown; the invalid retry handle
was directly observed. The larger deadline addresses another potential failure
point for large videos rather than proving that the first attempt timed out.

The Linux build/static checks passed and the corrected native service was
installed, with health and matching SHA-256 verified:
`e474e45137219e3846ffc4cac2723f6a48dcff41646f8219974fb1d32fd6914f`.
Rollback: `lifedrive-identity/commit-retry-rollback.9AIZfd`. No tests were run.

After the user retried, the node showed 143 photo resources and 11 Files backups,
844,255,375 bytes total: the previously stuck 490,401,158-byte video had committed.
The user confirmed Files was Up to date. The phone nevertheless showed a
transport timeout for Photos and still had 142 receipts; its 60-second household
request deadline had elapsed before the final-save reply. The next scan can
recover that committed path without uploading it again.

### Short finalization requests, Settings and visible controls

Updated iOS uploads opt into `defer_finalize=1`. The native service starts one
scratch-finalization job and returns `state=finalizing`; the phone checks every
three seconds, preserving its checkpoint until an actual committed object is
returned. Pending checks bypass storage opens and staging resets, so they do not
wait on the job's storage lock or hold Leither's interpreter entry open. Only
MMBackup runs outside the drive gate; publication still reconstructs the latest
working tree under that gate and rechecks request authority. Scratch jobs are
removed on completion or abort, and abort defers scratch deletion until a running
job ends. Job failures surface instead of silently restarting forever. Older
clients that do not opt in retain the synchronous response contract.

The user also reported Settings sticking and recovering after reopening.
Settings loads now belong to AppModel rather than a cancellable view task;
profile, storage and device-name reads run independently and publish only for
the requesting identity. A paired app shows its tabs immediately even when its
listing cache is empty, rather than blocking all screens behind drive_open.
This removes confirmed UI dependencies; the exact timing of the reported
Settings stall was not captured. Sync now is now in the top bar of Auto sync
and the Photos/Files source screens after the user reported that the existing
button below the fold was not available on the Photos screen.

The combined signed app/extension and Linux service builds passed static checks.
Installed on cPhone and MiniPC at 10:11–10:12 Taipei. Native binary SHA-256:
`1ccbc2cb3cb3bce1403686e212cd8e73e38b894d39aecaa7d7e1910d1c73c7c4`.
Rollback: `lifedrive-identity/async-finalize-rollback.yC1fMu`. No tests were run;
interactive Settings, the new controls and another overnight run remain to be
observed. Leither was not restarted; no public installer release was published.

## Small-photo latency (2026-09-11)

The user reported slow syncing of photos only a few megabytes in size. The node
already had all 3,762,926 bytes of the current photo at observation, so its
remaining wait was after upload. Slow-phase diagnostics (phase names and elapsed
milliseconds only, without filenames, handles, identities or content) recorded
scratch finalization at 568 ms and 3,492 ms, and completion requests at 682 ms,
1,010 ms and 4,683 ms. These are live observations, not a controlled benchmark
or a measurement of the phone's preparation/network time.

The app now sends a file that fits the advertised maximum chunk size in one
request (currently up to 4 MiB), instead of starting it at 1 MiB. Large uploads
retain their adaptive chunks and acknowledged-offset resume. Finalization
polling starts after 250 ms and backs off to at most two seconds, replacing the
fixed three-second sleep. Neither change bypasses the node's request-size limits
or treats an unfinished save as complete.

The service now starts deferred scratch finalization before rebuilding the
drive's working tree. That tree is rebuilt only once finalization is ready and
publication can proceed, under the existing drive gate. The early phase checks
the actual staged byte count and server-owned scratch identity; final publication
still revalidates size and preserves conflict/commit checks. Pending checks
continue to avoid storage operations entirely.

Signed iPhone/extension and Linux service builds plus static whitespace checks
passed. Installed on cPhone and MiniPC at 10:21–10:22 Taipei; native SHA-256:
`3d8a2753ddce8f6269148b1fd593975e25e029cd5e404bfa24df7e8065f79dd1`.
Rollback: `lifedrive-identity/small-photo-rollback.a5qHia`. No tests were run;
end-to-end speed improvement has not yet been quantified.
