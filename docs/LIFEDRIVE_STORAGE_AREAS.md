# Separate Files and Backups storage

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
