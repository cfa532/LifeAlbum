# LifeDrive household identity service

This compiled service implements mobile-led household enrollment and per-user storage authority. It runs beside Leither, outside the distributed MApp. The existing single-owner mode remains available when `lifeDrive.households.json` is absent.

See [current implementation and staging status](../../docs/LIFEDRIVE_STATUS.md)
for deployment boundaries and open acceptance. This guide describes the service
contract; dated deployment and failure history lives in the session records.

## Implemented

- One-time node claims and household-member invitations, bound to an independently generated mobile key.
- Separate Leither authority, private drive File MiMei, and identity File MiMei per person.
- Signed, replay-protected device requests; no user-authority SID or Leither upload handle reaches a client.
- User identity invitation files, approval codes, device lists, renaming, management permission, and revocation.
- Browser sessions persist across restarts and expire after seven days without successful authenticated use; native keys remain in iOS Keychain. See [browser session storage and expiry](../../docs/LIFEDRIVE_QR_LOGIN.md#household-pairing-current-source).
- Device-scoped uploads and expiring download tickets, checked again after every bounded file chunk.
- Per-drive staging reconstructed from committed state, serialized mutations, and no fallback to a new empty drive when an existing drive cannot be read.
- Older encrypted recovery APIs and formats remain for compatibility. Recovery export and secret entry are removed from the app; a dedicated node-operator repair command remains future work.
- Fresh household setup with an empty personal drive; no legacy-file migration or old owner credential is required.

Session renewal is serialized per user across Files, backups and previews.
Concurrent requests reuse the newly opened session instead of overwriting or
removing one another's `authority.ca` and `login.ppt` files. This fixes a login
race that can produce `Leither user login failed` when an app opens after the
cached session expires. The fix requires an updated identity-service binary;
the published MApp alone does not change this behavior.

On 2026-10-10, MiniPC received a direct binary hotfix built with Go 1.23.0 from
its previously running source revision `c95bf246a253792516cd89e2d6202614d2fc6b0b`,
with only `runtime.go` changed for this login lock. The running executable's
SHA-256 is `800f870ad04b8fb6cf2405179139a69bf098fc2d62a60b5934b0a2eb2ed5ef3f`.
Restart initially exposed a stale `upstream` port: the service still pointed
at loopback 8080 while Leither listened on 8088. Both old and new binaries
failed the startup compatibility check until that configuration value was
corrected, after verifying the node identity and protocol on 8088.

The service then started successfully at 23:19 Asia/Taipei; its health endpoint,
running executable hash and zero automatic restarts were verified. Leither's
process was preserved. The previous binary and a private configuration backup
are retained under
`/mnt/tweet/tweet/lifedrive-identity/login-renewal-20261010.KaW3Us/`.
The published application remains 0.7.64; this is not an npm release or an
application publish. The login protocol and storage format are unchanged and
remain compatible with submitted iOS build 81. No tests were run; reproduction
of the intermittent login error remains unverified. A later installer upgrade
can replace this direct binary, so include the source fix in that release.

## Node discovery and setup

The service reads `ServicePort` from the node root's `SystemVars.json` (or
`systemvars.json`) before every outbound request. This applies to ordinary RPC,
long-running publication RPC, probes, message pulls, IPFS content reads and web
assets. Port changes take effect on the next request without restarting the
identity service or rewriting `identity.json`. The stored `upstream` address is
only a compatibility fallback when neither Leither configuration file exists;
an invalid or incomplete configuration is rejected instead of using a stale
address. New setup requires a discovered port rather than assuming port 4800.

A changed endpoint must answer the anonymous native `GetVar("", "hostid")`
probe with the configured node identity before receiving authenticated traffic.
Successful identity checks are shared for up to 30 seconds; failures are shared
for one second, and transport failures invalidate the check. The endpoint stays
on loopback, bypasses proxies and refuses redirects. Routing never retries an
interrupted mutation, because it may already have committed. If Leither is
temporarily unavailable while its listener moves, that request may fail; the
next request re-reads the port. The companion's own inbound loopback port 4811
remains part of the existing household transport contract.

The dynamic-port update was deployed to MiniPC on 2026-10-10, retaining its
existing service baseline plus the login and endpoint fixes. The Linux binary
was built with Go 1.23.0; its running SHA-256 is
`d3fad7775164063ef9a632d7184317eff81840ef963d904e1c7b9de6257a39b7`.
Startup compatibility and node-identity verification passed, service health
returned successfully, and its proxied `lifedrive.js` returned HTTP 200. The
service had zero automatic restarts and Leither's original process remained
running. The previous binary is retained in
`/mnt/tweet/tweet/lifedrive-identity/dynamic-port-20261010.xWpKoT/previous`.
macOS, Linux and Windows compilation/static checks passed. No tests or forced
live port changes were run. There was no npm publication, iPhone reinstall or
App Store submission; the wire protocol and stored data remain unchanged.

The default transport follows `docs/LIFEDRIVE_REACHING_A_NODE.md`: the browser opens `http://drive.lepan.org/?n=<node-id>` and the phone resolves the node through `NodeEndpoint`, preferring LAN addresses. The identity service listens only on `127.0.0.1:4811`. Public clients call the fixed `household_request` MApp entry through the node's existing Leither endpoint. The MApp uses `lapi.InitStubByUrl` to call the service directly over Hprose WebSocket at `ws://127.0.0.1:4811/ws3/`. The two data operations are `HouseholdRequest` and `HouseholdFile`; the former carries the existing encrypted envelope and the latter checks the temporary file ticket on every bounded chunk. Calls have a 60-second client timeout, requests and connections are bounded, and `HouseholdClose` releases the connection when the MApp finishes. Abandoned connections close after 90 seconds. No temporary request files or polling are used. No additional public port, household DNS name, certificate, or Tailscale membership is needed.

## The service never calls back into the MApp

This is the rule the whole request path depends on, and breaking it is not a
slow path but a deadlock.

Leither runs a published application's Go code in one `ixgo` interpreter. A
public request arrives as the `household_request` MApp entry, which occupies
that interpreter for as long as it waits on this service. If the service then
asks Leither to run another MApp entry, that entry cannot start until the
request waiting for it has finished, and neither ever does. It breaks only when
the 60-second client timeout fires, and for that whole minute no other entry can
run either -- so one stalled operation makes every unrelated screen look broken.

Measured on MiniPC on 2026-09-09: three nested calls resolved at 10:12:19,
10:12:33 and 10:12:50 and none of them began until 10:13:04.

Every allowlisted operation is therefore served here, against Leither's native
MiMei RPC, which does not enter the interpreter:

| Served natively | Notes |
|---|---|
| `health` | Answered before the session and drive are resolved; needs neither |
| `access_check`, `drive_open`, `drive_list`, `file_get_info`, `file_read`, `trash_list` | Reads |
| `folder_create`, `object_move`, `object_copy`, `object_trash`, `trash_restore`, `object_purge` | Staged under `/lifedrive-work/<drive mid>`, committed with `FilesFlush` then `MFSetCid` |
| `video_poster` | Authenticated cache lookup and bounded background generation; see [shared video posters](#shared-video-posters) |
| `upload_begin`, `upload_write`, `upload_complete`, `upload_abort` | Staged in a scratch MiMei the user's authority creates |
| `storage_get`, `storage_set_limit` | Reads or atomically updates Leither's datastore configuration; usage is the block store's `ds/blocks/diskUsage.cache` |

`storage_set_limit` retains the household-administrator check, positive whole-GB
and overflow validation, rejection below reported usage, and the restart-required
response. It preserves unrelated configuration fields and never restarts Leither.
The iOS client shows the restart instruction in its success toast and Settings footer.

Storage usage is the running total Leither's flatfs block store keeps in
`ds/blocks/diskUsage.cache`, for every application on the node. It is what
Leither compares with `StorageMax` before collecting unpinned data. A missing
or malformed file makes usage unavailable rather than zero. It also drives the
below-usage quota guard. `RepoStat` is not used: it is Leither-internal and
counts every object, which took 45 s on gen8 and held the node's one LifeDrive
call slot. `restart_required` is therefore reported only by `storage_set_limit`,
since the limit Leither is running with came only from `RepoStat`.

The request dispatcher rejects entries without a native handler instead of
falling back to `RunMApp`. The only remaining `RunMApp` call is the startup
compatibility probe, before the service accepts requests; it is not nested
inside a waiting `household_request`.

`MMBackup` follows the scratch MiMei's commit, because `MFSetData` writes `cur`
and only a backup makes `last` resolve. It must **not** follow the drive's
commit: `MFSetCid` backs up internally, and a second backup snapshots the
MiMei's own `cur` and overwrites the tree just set.

The MApp keeps its own copies of these entries, which the browser still calls.
The two implementations must agree on paths, limits, reserved names, rollback
and error codes; the service's versions are deliberate ports rather than
rewrites for that reason. Nothing enforces the agreement automatically.

The Hprose service and MApp must be upgraded together from 0.7.19: the new service requires `household_rpc: 1` in application health and refuses an older cached MApp. An already running identity process must be restarted to load its new binary; Leither itself does not need a restart. The 0.7.19 installer uses the previous mailbox implementation; 0.7.20 replaces it with Hprose.

The invitation carries an X25519 node public key. Every request uses a fresh ephemeral key, HKDF-SHA256 and AES-256-GCM; request and response keys are distinct and bound to the node ID and both public keys. The encrypted payload contains the existing Ed25519 device proof and nonce. Native users pin the key from their invitation. Addresses may change without changing this identity. Never put `transport.key` in the MApp or a public archive.

The HTTP web client retains the trust limitations described in the reaching-a-node document: active replacement of the delivered JavaScript is not prevented by an encrypted API. Browser download tickets currently stream through HTTP; do not describe those downloads as encrypted transport. In Leither transport mode, native video ranges also use authenticated, short-lived file tickets over HTTP. The ticket request is encrypted, but the media body is not. Shared poster JPEGs travel inside the encrypted household response. The existing optional TLS mode is a separate transport.

Direct mode depends on native Leither MiMei rights. It requires creation policy `0`, reads the stored default rights back, and requires anonymous byte reads and directory listings to return Leither’s explicit permission-denied error. `MMOpen` may return a handle without granting either operation. Committed drive and identity data must also be readable through the user authority’s session. The application-asset HTTP route is not a permission API and is not used to gate enrollment. This does not claim encryption at rest or protection against the node administrator or a separately configured raw CID/file export. Existing optional TLS mode retains its explicit upstream-isolation requirement.

## Installation and enrollment

For the last verified installer baseline and the separate MiniPC development
build, see [staging status](../../docs/LIFEDRIVE_STATUS.md#deployment-boundary).
Use the [installer release runbook](../../docs/LIFEDRIVE_NPM_INSTALLER_RELEASE.md)
for publishing; a direct service-binary update does not publish an npm upgrade.

The helper discovers the running node's ID and local port, preserves the published app MID, creates private configuration under `<Leither root>/.lifedrive-household/`, and prints a ten-minute setup invitation. On Linux it installs and starts **only** `lifedrive-identity.service` through sudo, under the invoking account. On macOS it installs `/Library/LaunchDaemons/uk.inoku.lifedrive-identity.plist` through sudo, also running as the invoking account. On Windows, `setup-node.ps1` registers the `LifeDrive Identity` SYSTEM Scheduled Task with the Leither root as its working directory and confirms its loopback health response before displaying the invitation. Each managed process starts at boot and survives logout; it requires Leither to be available separately. Setup never restarts Leither. The advanced `install.sh <config>` path continues to print a manual command for custom configurations.

On macOS, inspect the daemon with `sudo launchctl print system/uk.inoku.lifedrive-identity`. After an npm upgrade, load the new executable with `sudo launchctl kickstart -k system/uk.inoku.lifedrive-identity`. To stop it for an unused invitation refresh, use `sudo launchctl bootout system/uk.inoku.lifedrive-identity` before rerunning household setup. A previously started foreground identity process must be stopped before switching to launchd. Setup refuses to replace a daemon belonging to another account or node.

On iPhone, open **Settings → Set up users**, paste the invitation and enter the names. Claiming creates an empty personal drive. Existing legacy files are not imported. **My devices → Pair another device** creates a binding invitation and immediately opens the system share sheet. Send it through AirDrop or a compatible messaging/social app; **Save to Files** is one optional destination, not a prerequisite. Import the attachment on the new device and approve the matching code on the existing manager. **Invite another user** uses the same share sheet. Recovery export and recovery-secret entry are removed from the app; users without a working paired device are directed to the node operator. The ordinary browser URL detects household mode through node health after setup.

The share sheet uses a temporary attachment that is removed when sharing is completed or dismissed; it does not require a persistent copy in iCloud Drive or the user's Files folders. This source change requires an updated iOS app. **Pair a browser** is a separate screen: copy/share the node-hosted HTTP browser URL, open it on the computer, scan the browser QR in LifeDrive, and approve. The browser opens the personal drive automatically. The node-hosted URL loads the published MApp bundle; it does not depend on the separately hosted static browser copy being updated. A LAN address requires the computer to be on the same network.

If an unused invitation expires before a claim is reserved, stop only the identity service and rerun setup. Once a claim is reserved, retry with the original invitation on the same phone: the pending device key and claim can resume after the ten-minute expiry. Do not clear the phone's pending identity or generate a replacement invitation to recover that claim. A completed claim must not be reset; add further devices through My devices. An ordinary npm upgrade preserves configured users; restart only the identity service when its binary changes.

The optional private `app_version` configuration is for staging an explicit published version; normal installations leave it unset and follow `last`. The MApp advertises `household_transport=1` as well as the existing household protocol. Setup refuses an older app and attempts synchronization once. Publishing the same app MID remains the application update mechanism.

## Future iOS, Android, and social-app sync

The [household sync compatibility contract](../../docs/LIFEDRIVE_SYNC_COMPATIBILITY.md)
records shared identity and transfer requirements for iOS foreground backup.
Its historical WeChat implementation targets are retired; large-library,
migration and device-verification work for Photos/Files remains applicable.

Sync belongs to the persistent native device identity, never the temporary browser credential. Scope its queue/checkpoints to `(node_id, user_id, drive_mid, device_id)` so changing accounts cannot upload to the previous person's drive. Native credentials have no browser-style expiry; revocation remains effective on every request. Household Keychain items use `AfterFirstUnlockThisDeviceOnly` so future background sync can sign while the phone is locked after its first unlock following a reboot; they do not migrate through an iCloud Keychain backup.

The existing opaque upload records survive identity-service restarts. `upload_status` returns the owning device's acknowledged offset, size and expiry without exposing Leither handles. Successful chunks renew the thirty-minute inactivity window. A client that loses a response should query status before deciding which chunk to resend. The current foreground uploader still aborts on failure: the persistent background queue and resume behavior are future iOS work.

Before implementing automatic sync, add stable source identifiers (Photos asset/resource IDs or file-provider IDs), idempotent begin/commit reconciliation, source modification versions, conflict policy, and a paginated change cursor. An upload record alone cannot reconcile a successful commit whose reply was lost. Preserve originals and Live Photo components explicitly; deletion propagation must be an explicit sync policy. Background scheduling, device-keystore access and source permissions remain platform-specific client concerns on both iOS and Android. No sync engine is implemented in this change.

The same server contract applies to Android: an independent persistent device key, the same personal drive, resumable uploads, revocation, and account-scoped checkpoints. Android should keep its native credential in its platform keystore and implement its own background scheduling and permission handling; it must not reuse the browser session or copy another phone's key.

Treat photo libraries, selected files/folders, LINE, Messenger, and future integrations as separate **sync sources** feeding this shared transfer contract. A source adapter discovers authorized content, supplies stable item identifiers and versions, and describes its available operations. The server should not depend on a particular mobile OS or social app.

- Extend queue/checkpoint scope with `(source_type, source_account_id, source_instance_id)`. Keep two accounts in the same app and two phones' copies distinct until an explicit reconciliation rule matches them. Local app identifiers are not assumed to be globally unique.
- Record origin, original name/path, source item ID, modification version, capture/message timestamps where available, content checksum, and relationships between an item and its attachments. Preserve original exports with enough metadata to interpret them; do not flatten conversation context into an unlabeled media folder.
- Model capabilities per adapter: one-time import, repeated export ingestion, incremental backup, or bidirectional sync. Initially prefer additive backup/import with explicit deletion and conflict policies. An export disappearing or a source permission being revoked must not automatically erase the archived copy.
- Use platform-authorized access, user-selected files, supported exports, share actions, or supported APIs. Do not assume LifeDrive can read another app's private storage. Identify supported content and omissions for each integration before implementing it, including whether messages, attachments, edits, and deletions are available.
- Deduplicate retransmissions through scoped item/version identities and checksums. Content deduplication must preserve separate source records and attachment relationships, and must not grant another household user access to the content.
- Surface status and controls per device and per source: enabled/paused, last successful sync, pending items, permission required, and recoverable errors. Pausing one source should leave other sources running; revoking a device stops all of its sources.

The archive is not automatically a restorable backup of the originating social app. Restoration and bidirectional updates require explicit support from that app and a separately defined adapter contract. These are design requirements, not claims that Android sync or any social-app integration is implemented.

## State and failure handling

`state.json` is the protected local authorization journal, including monotonically advancing user revisions, revoked-device records, used nonces, and recovery-secret digests. `authorities/<user-id>/` holds Leither keys and certificates. `uploads.json` keeps device ownership of resource handles across identity-service restarts. The process takes an exclusive OS file lock, fsyncs atomic replacements, and stops serving mutations after a local persistence failure. Back up this protected directory together with the MiMeis; never copy it into an application or public release.

The identity MiMei mirrors each user's identity/device state. Authorization is taken from the current protected journal, not from a user-selected historical MiMei snapshot. A failed mirror does not restore revoked access. Device-manager/profile changes retry synchronization on later management operations. A global lock protects journal and upload bookkeeping; per-drive queues protect staged-tree mutations and uploads while releasing the global lock across runtime calls. Revocation, suspension and recovery use the affected drive's queue and queued mutations recheck authorization. This is a single service, not a multi-process write coordinator. These queue changes require deploying the updated identity-service binary; they have only been compile-checked.

An upload retains an opaque service ID; clients cannot supply a Leither handle, scratch MID, or target belonging to another device. Unfinished uploads expire after thirty minutes; the next upload admission cleans expired scratch objects. A restarted Leither may invalidate its old handles, in which case the transfer must restart. Revocation removes tickets and attempts scratch cleanup. Revocation acknowledgments follow prior serialized operations; subsequent requests cannot commit under that device.

Downloaded local copies cannot be recalled. iOS caches are scoped by user and drive, and browser household mode does not reuse legacy drive caches. A ticket lasts five minutes; a preview kept open longer may need reopening to obtain a new ticket. File transfer and media behavior against the installed runtime still require live validation.

## Fresh setup and recovery

Household setup creates a new empty personal drive and profile. Preserving previous uploaded files is not a requirement. The service does not read or adopt the legacy drive pointer, request a legacy owner passport, or copy old profiles, shares, or device identities. Existing files on the node are left untouched and are not attached to the new household. This does not change the preservation of data during upgrades of an already configured household.

On a paired legacy phone, **Settings → Set up users** accepts the new node invitation. Other devices enroll again using a new user invitation. Public share links, anonymous delivery, avatar uploads, and QR-login v1 remain refused by the household service until they have a scoped private-service adapter. The legacy installation path retains its existing behavior. The household browser uses QR approval by a mobile device manager; other native devices retain invitation-file approval.

Recovery is an operator-assisted task on the node when no existing device manager can enroll a replacement. The app no longer exports a recovery file or asks for a recovery secret. Existing recovery endpoints and formats remain for compatibility, but a dedicated local repair command is not added by this UI change. Any future repair command must explicitly identify the user, bind a fresh device key, preserve the existing personal-drive MID, and revoke lost device access.

## Validation and deployment records

- [Current status](../../docs/LIFEDRIVE_STATUS.md): latest verified build,
  installation boundaries and remaining acceptance.
- [September 8](../../docs/LIFEDRIVE_SESSION_2026-09-08.md): initial enrollment,
  private-rights checks, the initial failed activation and successful 0.7.21 release.
- [September 9](../../docs/LIFEDRIVE_SESSION_2026-09-09.md): interpreter deadlock,
  native operations, quota/usage corrections and device-name synchronization.
- [Video posters](../../docs/LIFEDRIVE_VIDEO_POSTERS_2026-09-09.md): real-video
  results, cached readbacks and temporary format fixtures.

The compiled identity service is a system component. Its running process must
be restarted to load a replaced binary. Leither activates published MApp updates
without a normal restart, and each mobile app must be installed separately.

## Device naming

Any active enrolled device may use `devices.rename` to rename
itself. Renaming other devices, promotion, revocation and approval still require
device-manager permission. A rename changes the label only. Settings calls this
field **Device name** and keeps the local saved credential label synchronized
with the node and My devices.

## Thumbnails (photos, videos and shared drives)

One engine (`thumbnails.go`) makes the small cover for personal files and for
network drives, photos and videos alike, only when a file is first viewed (nothing
is generated at upload). It has one format table, one FFmpeg pipeline, one disk
cache and one reply shape (`status`, JPEG `bytes`, `media_type`), so both native
apps decode a single answer. `video_poster` keeps its historical name and now also
serves photos (JPEG, PNG, WebP, GIF, TIFF; a still is decoded whole, up to 256 MiB,
with its EXIF orientation applied by the service). `network.preview` returns the
same shape for a share's files. HEIC and HEIF covers come from the small thumbnail
inside the file (found with `ffprobe`), not from decoding the tiled picture. A format
the node cannot decode answers `unsupported`/`unavailable`, and the file keeps its icon;
no client downloads an original to make a cover. A shared
drive's thumbnail is keyed by connection, path and file version, survives restarts,
needs no SMB session once stored, and is discarded when the connection is removed.
Foreground SMB operations (`network.read`, `network.browse`, `network.stat` and the
public live-share equivalents) share one mounted session per drive
(`network_smb_pool.go`): each request opens its own file handle and version-checks
it, but no longer pays a full SMB dial, sign-in and mount per 4 MiB chunk. A session
the server closed (NAS restart, idle disconnect) fails once and is retried on a fresh
connection; removal of a connection evicts its sessions, and idle sessions are closed
after two minutes. Up to `networkSMBPerDrive` sessions are kept per drive: an idle one
is handed out first, so parallel reads and the cover workers each keep their own
connection's credits, and a worker's next cover reuses the session its last one warmed
instead of signing in again. Cover workers also yield to foreground SMB work: any
operation holds them for a second, and a read of file bytes holds them for three —
a fullscreen original arrives as a sequence of chunks whose gaps are shorter than
that, so one cover cannot slot between chunks and halve the stream on a share that
serializes reads. Opening a folder or streaming an original fullscreen is therefore
never queued behind the folder's cover generation.
A share-link download stream keeps its own session, outside this pool, and does not
hold the covers: a download reads without pause for hours, and from 0.7.96 until
2026-11-25 its chunks counted as foreground reads, so every shared-drive cover waited
for as long as a large download ran.
Each queued cover records every reason it is still wanted, and a worker picks the most
urgent live one only when it may start a cover (`nextNetworkCover`). A later, more urgent
ask moves a cover already queued forward; it never just finds it queued behind the folder
listing, which is what kept a screen waiting in listing order in 0.7.89. The screen reason
comes from a client's explicit `network.previews` batch — the only order the node can
trust, since clients page and sort their own way — up to 128 items (`thumbnailBatchMax`),
re-answered after one second while pending so covers appear one by one as they finish. It
holds while the tile keeps re-asking and, for a client that names its page with `page_id`
(folder, sort, page number), while that page is shown. A screen ask lapses once the same
device has gone on asking for 5 s without repeating it (`coverScreenTTL`), so covers for
tiles flicked past stop holding the queue; the device's own asks are the clock, because a
phone's re-ask waits on its round trip, measured at 6-16 s while the node was busy, and
wall-time aging dropped the screen's covers while the phone was still waiting.
Any screen ask lapses after two minutes unrepeated (`coverScreenMax`). Screen covers are made in the order first
asked. The ahead reason comes from a `warm=1` batch: the viewport or page after the one
on screen, sent by the native apps once scrolling settles and by the web for its next
page. Each warm batch replaces the requester's previous window; covers both windows name
keep their place, so the node works ahead of where the reader is, not where they were.
The listing reason is `network.browse`'s own warm of the folder's photos in listing
order, at most 256 queued (`coverListingMax`), behind everything a client named; a
device's next folder open, on any drive, withdraws its previous listing: listing
order matches no client's sort, so it is a slow guess of last resort. One answer carries at most 8 MiB of ready covers (`thumbnailReplyBudget`);
the rest of a batch answers pending and one retry picks them up. Video posters stay on
request: a warmed folder of clips would otherwise hold the cover workers for minutes.
Two cover workers (`networkCoverWorkers`) drain the queue -- measured on gen8, one worker
ran RAW jobs in 1.1 s, four in 2.8 s each and six in 4.5 s each while fullscreen reads
slowed alongside: the share serializes reads, so extra workers crowd the foreground
without adding throughput. Cover starts are paced to one every half second
(`coverStartPace`), and clients re-ask pending covers after one second, so covers appear
as a steady stream rather than several together every few seconds.
Shared-drive file reads (`network.read`) carry up to `maxNetworkRead` bytes (4 MiB), announced to
clients as `max_read` in `network.list` and `network.browse`; change the constant here to tune it,
no app release needed. Every request from a phone passes through Leither's interpreter one at a
time, so covers asked for within a few milliseconds travel together as one request — up to 128
(`thumbnailBatchMax`) — for one drive, in the order asked: `thumbnails` for personal files, and
`network.previews` for a share. Cached network covers return without an SMB connection; missing covers return
`pending` and enter a bounded background queue. Two network cover workers draw pooled
per-drive sessions (foreground reads never wait for them), separate
from foreground reads and the personal-file thumbnail worker, so generation never holds
the application's interpreter invocation. Connection removal is rechecked before saving.
Each batch answer is in the order asked, and one file that fails never fails the rest; a node without these
operations is asked one file at a time with `video_poster` and `network.preview`.
A camera JPEG's own embedded preview is used when it is small enough, so only the first 64 KiB
of the original is read; other photos are decoded whole, by FFmpeg or, if it is missing or
fails, by the built-in decoder. A RAW photo (DNG, ARW, NEF, CR2, CR3, RAF, RW2, PEF and the other
TIFF-based formats) never goes to FFmpeg: the built-in decoder scales the camera's embedded JPEG
preview, reading the container's first 1 MiB and that preview only. CRW and X3F, and a RAW file
without a usable preview, answer `unavailable`. Each thumbnail logs `source`, `ready`, bytes read and `ms`.
The rest of this section describes the video case, which is queued the same way for
photos of personal files.

## Shared video posters

FFmpeg is optional: the service uses `ffmpeg` on its PATH for video posters and for photo
formats the built-in decoder lacks. Without it, JPEG, PNG and GIF photos still get
thumbnails from the built-in decoder (up to 64 MiB and 50 megapixels), and videos, WebP,
TIFF and HEIC answer `unavailable`, so those files keep an icon.

Personal and shared-drive covers share one queue and two workers. A cover on screen stays
wanted while its client keeps asking and is made in the order first asked; one nobody is
asking for any more is dropped and made again if asked. A shared-drive cover also waits for
foreground SMB work; a personal cover does not, because it reads IPFS, not the share.
A failed cover backs off for five minutes and logs `key=` (the end of its cover key) and
`reason=` (`timeout`, `read`, `budget`, `no_thumbnail`, `decode`, `other`). A refused format
is logged once per run as `thumbnail unsupported`.
The native `video_poster` entry returns `pending`, `ready` (JPEG `bytes` and
`content_id`), or `unavailable`/`unsupported`, with `retry_after` for backoff.
Requests use the existing authenticated household transport. The entry opens
the caller's current drive path and validates its content ID before serving
anything from the cache; a supplied CID never grants access to another drive.

Generation is queued on the first poster request for a video, not after upload. One background worker uses native `MFGetData` reads through a
private loopback range endpoint. It never calls `RunMApp` and never holds the
household request open while decoding. All authorized devices for the same drive
reuse the result. A move or rename retains the cache key; changing the content
produces a new key. Revocation continues to be checked at the household boundary.

Supported containers are MOV, MP4, M4V, MKV, WebM and AVI, subject to the installed
FFmpeg decoders. The worker explicitly selects a container, disables MOV external
data references, and restricts input protocols. It prefers a frame at one second,
falling back to the first frame for short clips. See the official
[FFmpeg options](https://ffmpeg.org/ffmpeg.html) and
[protocol controls](https://ffmpeg.org/ffmpeg-protocols.html).

Limits: one decoder, 32 queued jobs, 30 seconds and 32 MiB of node-local source
reads per job, 5 seconds per native read, and a 320-pixel JPEG of at most 128 KiB.
Failed jobs back off for five minutes. The phone receives only the JPEG and
keeps a local copy; no video download or playback is needed for a poster.

Posters and shared-drive covers are disposable derivatives: plain JPEG files under
the service user's cache directory (`$XDG_CACHE_HOME` or `~/.cache`, then
`lifedrive-identity/<node_id>/covers-v1`), keyed by drive MID and video CID, with
private directory/file permissions. They stay off the state directory, which can sit
on a slow data disk (gen8's is FUSE NTFS); a service with no home directory keeps
them in `<state_dir>/video-posters-v1` as older releases did. A content reset removes
both locations. The cache counts its bytes as it saves and lists its directory only
once per start and when the count passes the budget. This cache
survives service restarts and prunes oldest entries above 256 MiB. It is local to
the node, not a new MiMei revision or a user-visible drive folder. Copying a drive
to another node regenerates its posters there. Missing FFmpeg, unsupported codecs
or exhausted budgets leave an icon; iOS can still use a fully cached local video
as a fallback. Consult the current-status page for release availability.

WeChat-specific integration was removed after device verification. See the
[closed discovery record](../../docs/LIFEDRIVE_WECHAT_SYNC.md); the generic
transfer API and iOS Files provider remain supported.

## Separate storage areas

Authenticated storage operations accept `storage_area=files|backups`, defaulting
to ordinary Files. The service derives `drive_mid` or `backup_mid` from the user
journal; client-provided IDs cannot change this authority. New and existing
accounts receive distinct private backup containers. Provisioning verifies both
rights and committed-root readability before serving the area.

Upload handles and download tickets retain their area, including revocation
cleanup. Both areas share the account's write gate, with separate staging roots
and commits. `backup_copy_to_files` performs an explicit copy from committed
Backups into Files, checks collisions and verifies the copied content hash.
The source is retained. No automatic data migration is included; node-wide
storage limits are unchanged. See [storage record](../../docs/LIFEDRIVE_STORAGE_AREAS.md).

Upload staging cleanup removes canonical paths under the selected user's
`/lifedrive-work/<mid>` tree with the household session itself; the service
rejects any other path, and underlying RPC errors are never returned or logged.
Leither V0.24.23 had refused `FilesRm` for every session but the node
administrator's, which forced cleanup through a borrowed one-minute passport
from the loopback `/getvar` endpoint; V0.24.27 restored the right to the
session that created the tree (verified on minipc, 2026-09-19), and the
passport path was removed. Reading the committed root, copying content and
committing its CID continue to use the household session, so the user's
permissions and the committed-data boundary are unchanged.

## Durable backup ingress

All new Backups transfers use node staging on `upload_begin`; clients can still
send `node_staging=1`. The service
writes each chunk to a mode-0600 file below its private `state_dir/incoming`,
fsyncs it, then persists the acknowledged offset in `uploads.json`. Completion
acknowledges `storage_state=staged` only after all declared bytes and the accepted
receipt are durable. The journal remains bound to the account, device and storage
area. Unfinished transfers expire after seven idle days; accepted originals do
not expire while IPFS conversion is pending.

A single worker resumes accepted jobs after service startup and retries conversion
without client polling. It uses the existing per-drive mutation gate, verifies
imported size, records the immutable CID before publication, and reconciles a
lost commit reply against `last`. The local original is deleted only after the
committed copy is verified and the completed receipt is saved. Completed receipts
remain for seven days to recover a lost client reply. Incomplete transfers retain
the existing 64-transfer admission limit; accepted conversions have a separate
10,000-item backlog bound. Node storage exhaustion pauses ingestion without
acknowledging missing bytes.

Listings and authorized range reads include accepted local files during
conversion. Moving, copying or deleting their source path (or an enclosing
folder) waits until conversion has finished. Revocation/recovery use the drive
gate and remove the corresponding private ingress files. Existing scratch uploads can finish through their previous path; all new
Backups uploads use durable staging. Publishing these changes requires an
updated identity-service binary as well as the iOS app.

Ingress has priority over conversion. `drive_list` advertises `node_staging=1`;
accepted receipts supply virtual ancestor folders before IPFS publication. The
final `upload_write` can set `finish_upload=1` to atomically persist its offset
and acceptance, returning the same object receipt as `upload_complete` without
another round trip. Conversion waits for 15 seconds without ingress before
starting and checks again between import chunks and before finalization. An
already running Leither finalization is allowed to finish; disk ingestion never
waits for its drive gate. The phone does not create folders or decode thumbnails
in the upload loop.

New clients generate covers from their local media or bounded `file_read`
requests while browsing. Upload completion no longer eagerly starts video poster
decoding on the node. The existing `video_poster` API remains available on demand
for older clients.

## Managed file and folder sharing

The iOS context menu uses the web client's managed `/share/<token>?n=<node-ID>`
flow, with a date/time expiry (default seven days) or **Never expires**, an
opening limit (default 10, range 0–10000, where 0 means no limit), and an
optional case-sensitive password (4–64 characters). Web and Android offer the
same choices. On the node, a file or folder share stores an empty `expires_at`
for no expiry and `max_viewers` 0 for no limit (`shareTerms`); an unlimited
share records no viewer receipts, so `viewers_used` stays 0 and its state does
not grow with every browser. Upload links, a write path, still require both an
expiry and a limit of at least 1. The legacy (non-household) MApp share path
still gives every share an expiry and a limit.
The confirmation screen offers copy/share actions and preserves errors without
dismissing the settings. Direct `/ipfs/<CID>` links remain readable for backward
compatibility but are no longer the iOS Share composer's output.

Signed household `share_create`, `share_list`, and `share_revoke` operations are
served natively. Each share publishes only the selected committed file/folder
into its own File MiMei; Files and Backups keep their separate source authority.
Pending backups must finish before they can be shared. The private identity
journal persists ownership, the token-salted password digest, and distinct
viewer receipts. Public `share_open` delegates to `HouseholdShareOpen` without
re-entering the interpreter, checks password/expiry/opening limits, and returns
only the isolated share locator and CID. As in the existing viewer-token
protocol, repeated opens by the same viewer do not consume another slot; the
limit is not a count of transferred file bytes or individual people.

Clients can send `share_create` with `async=1` for files and folders. It returns
`status: creating` immediately, and the existing publisher runs outside the
MApp request. Authenticated `share_status` requests with the same token return
`creating`, `complete` (with the saved share), or `failed` (with its error).
Status checks only the owner's journal and never waits for the drive gate.
There is at most one active creation per user and eight per node. Device
authority is checked again by the worker; publication keeps its normal drive
gate, validation and cleanup. Completed shares survive restarts; an interrupted
job is reported without replaying publication. Clients without `async=1` keep
the synchronous behavior. Android also recovers a timed-out synchronous call
on older nodes by finding its original token in `share_list`.

Expiry stops token resolution immediately. A cleanup worker removes expired,
revoked, or interrupted published copies and retries failed deletions every
minute. Revocation is persisted before deleting the published version. These
controls cannot recall previously downloaded or pinned copies, and a resolved
CID or content locator does not require re-entering the share password.

This change requires the updated iOS app, identity service, and LifeDrive MApp
together. The browser recipient uses the existing shared-link page. Household
upload/request-files links are still separate, unsupported operations and are
not exposed by the household Sharing screen. No deployment or live-node
verification is implied by a local build.


## Hybrid catalog storage (2026-09-19)

The current household storage contract is [Hybrid Storage](../../docs/LIFEDRIVE_HYBRID_STORAGE.md).
Each user has one private database MiMei, the catalog, with one compact row per
file or folder. File bytes are IPFS content that the catalog references with
`MMAddRef`. This service is the only writer: directory, search, trash and
reference indexes are rebuilt from the rows in memory and never stored twice.

Writes commit a database transaction in their request. The catalog worker backs
catalogs up in batches, when writes pause or at most 30 s after they start,
because `MMBackup` time grows with the row count. File bytes are read through
Leither's loopback `/ipfs/` gateway, since household sessions may not open
`ipfs/<cid>` over RPC. The legacy `backup_commit_mode` key is ignored.

The first content request for a legacy drive migrates it in the background: the
Files tree and the union of the legacy backup containers, resumable, with one
backup at the end. Requests meanwhile fail with `lifedrive.catalog.migrating`.
The state file moves to version 2 first, so do not downgrade to a binary that
cannot read version 2. Legacy containers stay intact.

`measure_catalog_test.go` (build tag `measure`) holds the live Leither probes
behind these choices; they use a throwaway identity and scratch MiMeis.

Every signed mutation fsyncs the nonce journal ahead of its side effect, about 50 ms
on an ordinary disk, so the upload journal is rewritten only when it has actually
changed and clients hold one file ticket per file rather than one per range.
Read-only requests (media chunks, listings, previews) coalesce that write to at most
one fsync per 5 seconds with a trailing flush (`saveReadState`): a replay after a
crash inside that window re-reads still-authorized, idempotent bytes, the same
class of exposure `upload_write` nonces already accept in memory. Measured on
minipc: reads from the loopback gateway cost 3-6 ms per 512 KB at any offset,
while the ticketed path through the application entry carried about 2.4 MB/s.

### Operator content reset

`-config <private-config> -inspect-drive-content` reports content counts and
version counts without printing names, paths, credentials or file contents.

For an explicitly authorized reset, stop only `lifedrive-identity.service` and
run the installed hybrid-aware binary with
`-config <private-config> -reset-drive-content <exact-node-id>`. This removes
Files/Backups history, trash, published shares, queued uploads, held deliveries
and cached posters. It preserves users, device pairings, identity/authority
material, routes and application files. A fsynced reset marker blocks service
startup until the same command completes; do not remove it to bypass a failed
reset. The command verifies empty committed roots, one remaining empty
version per legacy container, and an empty backed-up catalog. It does not force repository-wide garbage
collection or erase other devices' local originals. Use `-reset-mode rebuild` (the default) to let enabled backups rebuild,
or `-reset-mode empty` to pause them until explicit client resume.
The reset advances the content generation and releases every catalog reference.

On Leither with Files permissions (V0.24.74), `FilesRm` and creating
`/lifedrive-work/<drive>` are administrator-only ("5006: Run as administrator"
for a household session). The reset therefore removes each drive's staging tree
with the node's local CLI and recreates it with the same CLI create-and-grant
step first setup uses (`initializeProvisioningStage`). A share container that
Leither no longer has ("No MiMei") counts as already removed. Both were found
resetting minipc on 2026-11-17, where the 0.7.92 reset stopped at those points.


## Photos background upload listener

**Resumed after App Store approval (2026-09-25).** Each phone discovers its own
node's upload origin over the existing authenticated connection. No fixed
hostname receives every household's photos. The newly embedded extension still
requires a new signed iOS build; approval of the previous app does not install it.
See the [rollout status](../../docs/LIFEDRIVE_PHOTO_UPLOAD_FOLLOWUP.md).

The iOS Photos extension requires a direct, publicly trusted HTTPS destination.
It sends original asset bodies, so this optional listener accepts TLS only. The
ordinary encrypted RPC path remains available without this listener and also
continues if the optional listener fails to start. The phone enables Photos jobs
only after the node advertises its address and an authenticated HTTPS request
succeeds.

### Configure an owner's node

**Bring your own domain:** point a DNS-only A record at the node, forward public
TCP 443 to the identity service's photo listener (private port 8443 by default),
then run the helper in the installed `lifedrive-identity` directory as the
Leither account:

```bash
bash setup-photo-https.sh --domain photos.example.com --agree-acme-terms
```

The identity service obtains and renews a publicly trusted certificate itself
with ACME TLS-ALPN-01. The validation and photo traffic share public port 443,
so port 80, nginx and Certbot are not needed. The router can map public 443 to
private 8443; the advertised URL remains the normal `https://` origin. The ACME
account and certificates are stored with the identity state under
`photo-acme/`. The helper restarts only LifeDrive identity and rolls the private
configuration back if issuance or the local HTTPS check fails.

See [the owner setup guide](../../docs/LIFEDRIVE_OWN_DOMAIN_PHOTO_BACKUP.md) for
network requirements, certificate renewal, domain changes and release status.
The new helper options are source-only until the next installer release.

Do this only after at least one iPhone has been paired with the node and its
owner intends to enable photo sync. Installing a node does not need a photo DNS
record. Pairing also does not enable the iOS PhotoKit extension; the app enables
it only after explicit Photos consent and successful HTTPS readiness checks.

The accepted managed naming scheme is `<node-id>.nodes.lepan.org`. The label is
an unpadded lowercase base32 encoding of the exact node ID to preserve its case
and any underscores. Print a node's stable hostname without modifying anything:

```bash
./lifedrive-identity-linux-amd64 -config /absolute/path/identity.json -photo-upload-hostname
```

Use `-configure-photo-upload auto` in the configuration command below to select
that hostname when using existing certificate files. For the built-in automatic
mode, use `-configure-photo-acme auto`. These options derive the address only;
DNS registration and router configuration remain operator tasks.

The helper is optional. The equivalent service configuration is:

```bash
./lifedrive-identity-linux-amd64 \
  -config /absolute/leither-root/.lifedrive-household/identity.json \
  -configure-photo-acme https://photos.owner.example \
  -photo-upload-listen 0.0.0.0:8443 \
  -agree-acme-terms
```

`--agree-acme-terms` explicitly accepts Let's Encrypt's subscriber agreement.
The ACME host policy permits only the configured hostname, and the persistent
cache prevents account/certificate reissuance on restart. Renewal happens
automatically while the identity service is running. Keep public TCP 443 routed
to the photo listener for both renewal and uploads. After success, reopen each
paired iPhone app to discover the address; queued work for an old hostname may
need to retry.

The same ACME implementation is operating-system independent. Linux and macOS
use the Bash helper above. On an installed Windows node, open Administrator
PowerShell in `lifedrive-identity` and run:

```powershell
.\setup-photo-https.ps1 -Domain photos.example.com -AgreeAcmeTerms
```

The helper restarts only the `LifeDrive Identity` Scheduled Task and adds a
Windows Firewall rule for its private listener (8443 by default). The router
still forwards public TCP 443 to that port. Port 80 and identity control port
4811 are not opened.

Existing nodes using nginx or another certificate manager remain supported. To
keep using operator-managed PEM files:

1. Choose a hostname for that node, such as `photos.owner.example`. Point it
   directly at the owner's node (**DNS only** when using Cloudflare), and make
   the advertised TCP port reachable. Do not reuse the deep-link hostname for
   all users. A high public port is allowed, for example
   `https://photos.owner.example:8443`; map it to the dedicated listener.
2. Obtain a public certificate and full chain for that hostname using an external
   certificate manager. Keep its private key on the node, readable only by the
   identity-service account. Self-signed and Cloudflare Origin CA certificates
   are insufficient for direct iOS clients.
3. With the updated identity binary, run the following as the service account.
   Replace the example paths and hostname with that node's actual values:

```bash
./lifedrive-identity-linux-amd64 \
  -config /absolute/leither-root/.lifedrive-household/identity.json \
  -configure-photo-upload https://photos.owner.example \
  -photo-upload-listen 0.0.0.0:8443 \
  -photo-upload-cert /node-local/path/fullchain.pem \
  -photo-upload-key /node-local/path/privkey.pem
```

The command validates the origin, listener address, matching key, certificate
hostname, validity and local system trust before atomically saving the four
`photo_upload_*` fields. Existing fields and account data are preserved. No
private configuration or key is printed. This command does not obtain a
certificate or change DNS/router settings.

4. Restart **only LifeDrive identity** to load the binary/configuration. On
   Linux: `sudo systemctl restart lifedrive-identity`. On macOS:
   `sudo launchctl kickstart -k system/uk.inoku.lifedrive-identity`.
   Do not restart Leither. After later certificate renewals, keep the renewed
   full chain/key at the same paths: new TLS handshakes load the current pair
   automatically. No service restart is needed for certificate renewal.
5. In a signed app build containing `LifeDrivePhotos`, enable photo sync with
   Full Access. The app discovers this origin automatically; users do not enter
   a second server address. Confirm the photo-change status says enabled.

For restrictive NAT, a reachable TCP pass-through tunnel is still needed.
Automatic tunnel enrollment is not implemented. A layer-4 router may share
public 443 by hostname; a reverse proxy terminating TLS can read the originals
and must be within the owner's trust boundary. The Photos listener serves only
`/v1/photo-control` and `/v1/photo-upload/`; it is not a website or deep-link server.

`BackgroundUploadURLBase` uses the existing `https://lepan.org` website solely
for PhotoKit's connectivity check. It receives no originals or signed device
requests. Actual uploads use the per-node address above. cPhone build 42 on
iOS 26.6.2 completed a system-managed upload to MiniPC on September 26 with
these differing hosts. See the rollout record for the evidence and remaining
device-validation scope.

The containing app enables the device's photo consent epoch through the existing
signed node connection. `/v1/photo-control` accepts only signed `photos.status`,
`photos.prepare`, and `photos.receipt` requests, reusing normal device, replay and
content-generation validation. Upload permits are HMAC authenticated, expire
in 24 hours, and bind one resource, device, user, generation, root and consent
epoch. `/v1/photo-upload/<id>` accepts POST under TLS 1.2 or later, streams and
hashes up to 64 GiB with a 30-minute request deadline, and checks current authority again
before accepting the original. There is no request-body buffering in memory.
Durably staged originals enter the existing catalog commit queue. Deterministic
IDs and receipt lookup make uncertain retries idempotent. Existing failed journal
entries are never overwritten by a retry. No upload key/certificate belongs in
source control, distribution archives, logs or public configuration.

The current endpoint implements full-body uploads, returning 501 to PhotoKit's
resumable OPTIONS probe. Disconnected uploads may restart from the beginning.
The extension retries expired permits through signed control requests. A complete
setup requires installing the updated iOS app (including its provisioned Photos
extension), updating this native binary, configuring this listener and then
enabling photo sync with Full Access. Compilation alone does not verify PhotoKit
scheduling on a physical device.

### First-phone setup and local reconnect

First enrollment prepares the catalog before reporting success. The service adds no
guide file; the phone app does (`LePan Guide.md`). Provisioning on Leither versions with Files ACLs uses
the local CLI to create and grant write access to `/lifedrive-work/<drive-mid>`
only for that drive's account authority. It never grants the shared parent or
exports node-administrator credentials to a phone. Explicit permission failures
are retried after the scoped grant; other failures retain the pending claim.

The node-only `-issue-device-recovery <user ID or unique name>` maintenance action
requires the service's exclusive state lock. The installer exposes it as
`--recover-device USER`, stopping and restoring only the managed identity service.
It creates a single-use, ten-minute device invitation backed by a protected journal
flag. Ordinary remote invitations cannot set this flag. A new phone key is enrolled
as a device manager of the existing account; old devices and data remain intact.
Remove access for forgotten devices from My devices after reconnecting.

### Importing a network-drive file into Files

`network.import` prepares a private Files ingress record for the authenticated
user and device. It binds the network connection, source path, source version,
destination folder ID, and content generation. `network.import_step` reads at
most `maxNetworkRead` bytes from SMB directly into durable node ingress and
returns progress metadata only. No file bytes pass through the browser, and the
source share remains read-only. Each read verifies the regular file's version
before and after reading; changed sources are not accepted.

Once all bytes are durable, the existing catalog worker imports the original
with `IpfsAdd` and records its CID in the user's private Files catalog. Clients
report completion only after that catalog commit returns a content ID. A node
restart retains incomplete ingress in the existing upload journal; accepted
originals remain queued until conversion succeeds and a verified catalog backup
allows retirement. Import steps retain upload ownership, device revocation, and
content-reset checks. A disconnected or reconfigured network source cannot be
substituted between steps.

`network.list` advertises `import_to_files: true`. A web client must require that
capability before beginning a network paste; older identity services need an
upgrade and must not silently fall back to downloading and uploading the file.
Folder copying uses the same file-import path for each regular file while
preserving the selected directory structure.

### Live read-only network-drive links (backend and web)

An authenticated owner can create a file or folder link with
`network.share_create` (`id`, `path`, `kind`, `token`, `expires_at`,
`max_viewers`, optional token-salted `password_hash`). The normal `share_list`
and `share_revoke` operations include these links. `network.list` advertises
`live_shares: true`; older services therefore keep the new web action hidden.

A live link holds a private reference to the connection and selected path in
`state.json`; it does not publish a MiMei snapshot, copy NAS data, or reveal an
SMB host, username or credential to visitors. Connection fingerprints bind the
link to its original connection. Removing a connection durably revokes its
links, and adding another with the same ID cannot restore them. Renaming its
alias does not invalidate links. Content reset revokes live links without
trying to delete a published share container.

The public MApp entry `network_share` forwards only `stat`, `browse`, or `read`
to the loopback `HouseholdNetworkShare` RPC. Each call carries the token, stable
viewer token and optional password digest. Expiry, owner status, password,
viewer limit, revocation and connection binding are checked before and after
SMB I/O. Paths are relative to the shared root; file links accept only `/`.
Listings rebase child paths, and responses never expose the original NAS path.
The local SMB dependency's `OpenReadNoFollow` rejects reparse points and holds
parent directory handles while opening the leaf, instead of following redirects
after a separate path check. Reads are version-pinned and at most 4 MiB; at most
four public SMB operations run concurrently within the existing eight-operation
network-drive budget. SMB credentials stay encrypted in node state.

The web file/folder menu uses the existing share dialog with a live-read-only
notice. Visitors can navigate subfolders, download individual files or recursively save folders, and
preview images/audio and supported MP4 media. MP4 playback reuses the bounded
range reader without a paired device session. Existing snapshot links keep
their existing behavior. The Sharing page identifies live links and their
connection alias; its incoming-link form opens them for browsing rather than
trying to pin a nonexistent IPFS snapshot.

File and folder ZIP downloads are normal attachment responses, not browser Blobs.
An authorized share operation issues a path-scoped download ticket, valid for five
minutes to start and then for 24 hours after its last request, so a download that
broke off can continue; there is no total file-size or transfer-duration limit, and
every request and chunk rechecks the share. At most 16 tickets are kept: issuing another
evicts the idle ticket used longest ago, and a download is refused as busy only when all 16
are streaming. Tickets live in memory, so restarting the
service (a node upgrade) ends them. Tickets carry no SMB
credentials or share password in their URL.

Download streams hold a drive session for as long as they run, so they have their own
pool of 8 sessions (`maxNetworkDownloadSessions`), divided among the visitors
downloading, a visitor being one viewer token (`admitDownloadStream`). One visitor
alone may use all 8. When all 8 are in use, a visitor below an equal share (8 divided
by the visitors downloading, at least one each) takes a session from the visitor
furthest above it: that stream is cut, logged as `download stream cut to share
sessions`, and resumes where it stopped when there is room again. A visitor at or above
an equal share waits, with HTTP 503 and `Retry-After`. A new download is refused with
`lifedrive.share.busy` only when 8 other visitors already hold one stream each, and the
share page then says the drive is busy rather than unavailable. Browsing, stat and
bounded reads keep their own four live-share slots and eight drive operations; until
2026-11-25 download streams took those same slots, so one visitor's four streams made
every other share of the drive answer busy, which the page showed as "The network drive
is unavailable".

The stream leaves the node through this service's own **HTTPS download relay**
(`download_relay.go`), a second listener that serves only `GET`/`HEAD
/lifedrive/download/<ticket>` over TLS on TCP 8443, or on `download_https_port` from the
config when the owner sets one (8443 may be taken, for example by the photo listener's
default, or may not be forwardable on their router). It never exposes the identity/RPC
routes. It opens that port at start, even
before a certificate exists, so LePan's registrar can test that the port is
reachable from the internet. The certificate is chosen on every handshake from
the first source present: `download_https_cert`/`download_https_key` from the
config, then the node's own lepan.org certificate (`node_domain.go`,
[LePan node domains](../../docs/LEPAN_NODE_DOMAINS.md)), then the legacy
`/etc/lifedrive-download-https/tls` pair. A pair is reloaded when its files
change, so renewal needs no restart and running downloads continue. Download
tickets are issued, and `health` reports `drive_downloads`, only while the port
is open and a certificate loads (rechecked every 20 seconds); otherwise clients
use bounded reads over the Leither port. Network-drive shares do not depend on
the relay.
`storage_get` reports `https_download_port` and `https_downloads` (true only while
the relay has a certificate and the node advertises its HTTPS origin), so the share
screens can tell an administrator that a network-drive folder is limited to a 4 GB
ZIP and which port to forward to lift that.

The certificate's name is a DNS-only record that resolves to the node itself; for a
lepan.org name it is `<label>.drive.lepan.org` (gen8: `ensojervtabjyxlx.drive.lepan.org`).
The node advertises it as `{"remote": "https://<name>:<port>", "lan": []}` in
`lifeDrive.download-https.json` in its Leither directory, which the MApp's `node_ips`
returns as `download_https`; `node_domain.go` writes it while that port is reachable and
empties `remote` otherwise. A node with its own domain writes the file itself and may
list a LAN name in `lan`, which the web client uses while it reaches the node at a LAN
address.

Until 2026-11-16 the stream went through the companion tus-server's
`/lifedrive/download/<ticket>` route (`TweetWeb/tus-server/lifedriveRoutes.js`, TCP 8010,
dTweet's port), which forwarded to a loopback route of this service, with a separate
`lifedrive-download-https` listener on 8443 in front of it from 2026-11-15. Both are
retired; that tus-server route now answers every ticket with an error.


The web client sends the owner's Files and Synced devices downloads and network-share
downloads through the relay whenever the node advertises an HTTPS origin. Otherwise
they read over the Leither port, with folder ZIPs built in the browser (up to 4 GiB).

Files stream in 512 KiB chunks over one
SMB session, with version checks and authorization checks on each chunk. Attachment,
no-sniff, no-store and no-referrer headers protect downloads. Progress and cancellation
belong to the download manager.

**Resuming.** Both the file and the folder ZIP answer `Range` requests (`206`, `416`,
`Accept-Ranges`, `ETag`, `If-Range`) and carry an exact `Content-Length`, so a browser
continues an interrupted download from where it stopped. A file is read from the drive at
the offset asked for. A folder's ZIP is built to be reproducible (`network_zip.go`): the
tree is listed once and its sizes and times fixed, files are stored rather than
compressed, and every record has a fixed layout (ZIP64, data descriptors), so each byte
sits at a known offset and the same archive is regenerated every time. The only value
not known in advance is each file's CRC-32; it is kept as files are read, with
checkpoints inside large files, so continuing late in an archive does not read the
beginning again (after a service restart the ticket is gone and a new download starts
over). If a file changed after the listing the stream is cut rather than served wrong. At
most three requests per ticket run at once.

Folder ZIPs stream from the node using ZIP64 and batched directory reads,
without buffering full files or imposing a total archive-size limit. Directory
metadata grows with entry count. On secure
origins in browsers with the directory-picker API, **Save folder** recursively
writes each file in bounded chunks, one at a time, preserving subfolders in a
new local root without silently overwriting existing items. The current public
HTTP page cannot use that browser API; it instead offers **Download ZIP**,
which preserves the complete folder hierarchy. Individual files stream normally.
Image/audio Blob previews retain a 32 MiB preview-only guard; supported MP4
media use bounded range reads. Revocation cannot erase bytes already downloaded
or buffered by a visitor.

Deploy the identity-service binary and the MApp/web bundle together. This
source change has not been deployed; native Share actions are not included.
