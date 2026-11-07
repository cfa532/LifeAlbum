# LifeDrive implementation and staging status

## Shared-drive media performance — 2026-11-07

LePan **0.7.89** is published as `@inoku/lepan`; npm `latest` pointed to it at
verification. It pools per-drive SMB sessions, runs shared-drive cover
generation in paced screen/ahead/listing lanes, holds covers off during
foreground reads, and ships the matching iOS/Android/web preview clients.
Both minipc and gen8 run the release identity binary; the full evidence is in
the [November 7 deployment record](LEPAN_DEPLOYMENT_2026-11-07.md).

## Pairing and installer release — 2026-10-07

LePan **0.7.69** is published as `@inoku/lepan`; npm `latest` pointed to it at
verification. The user confirmed successful pairing on the connected **Pixel 10a**
after reconnecting the existing account. The phone has the updated Android
`direct` development build; this work did not publish a new direct APK or submit
a mobile store update.

- The installer prints the QR code last when terminal width permits and opens
  the full-size image automatically when the whole code cannot fit on screen.
  Compact invitations reduce QR density while retaining the claim secret and
  transport pinning. Remote sessions retain private image/file fallbacks.
- Android setup defaults the display name to **Owner** and the device name to
  the phone model. The scanner supports autozoom, pinch zoom, focus and a torch.
- First-account provisioning handles Leither's explicit Files permission error
  (`5006`) with a write grant limited to that account's staging directory.
  Catalog initialization finishes before setup succeeds; an interrupted import
  remains retryable instead of saving an incomplete catalog as ready.
- The phone app adds **LePan Guide.md** (and a copy in the phone's language) to Files
  when it pairs. A guide already there is not duplicated; a deleted one returns at the
  next pairing. The node no longer adds its own guide file.
- `--recover-device Owner` issues a new invitation for the existing account after
  **Forget identity**. It preserves Files, Backups and other devices. Old device
  access is removed separately in **My devices**. `--household` renews an unclaimed
  first-account invitation; it does not replace an existing account.

Run on the computer hosting Leither:

```bash
# Upgrade an existing installation.
npx --yes @inoku/lepan@0.7.69 --upgrade
# Reconnect a phone; replace Owner with the existing account name.
npx --yes @inoku/lepan@0.7.69 --recover-device Owner
# Explain installer arguments.
npx --yes @inoku/lepan@0.7.69 --help
```

Release evidence:

- Source commit `de9f4441294f338774b1d09446d7d3ffe8a26664`, annotated tag
  `lifedrive-v0.7.69`.
- [Private release workflow](https://github.com/cfa532/LifeAlbum/actions/runs/37637418050)
  and [trusted npm workflow](https://github.com/cfa532/lifedrive-installer/actions/runs/37638153257)
  succeeded. The [public release](https://github.com/cfa532/lifedrive-installer/releases/tag/lifedrive-v0.7.69)
  has all six expected assets and is neither a draft nor a prerelease.
- Actual npm archive download, integrity, bundled checksum, launcher comparison
  and archive contents were verified. Metadata alone was insufficient during
  0.7.66 propagation, when users encountered a tarball 404.
- Static checks, Go builds and the production web build passed. Read-only node
  diagnostics listed one Files item (the guide) and zero Backups items without
  errors. The user then confirmed pairing works. No automated tests were run;
  this does not establish runtime verification on every supported platform.
- The 0.7.68 candidate workflow was cancelled before publication after a catalog
  retry issue was found. Its source tag remains reserved; 0.7.69 contains the fix.

See the [user manual](LIFEDRIVE_USER_MANUAL.md#53-you-lost-every-device) for
recovery and the [service guide](../apps/lifedrive-identity/README.md#first-phone-setup-and-local-reconnect)
for permission and enrollment details. The dated records below describe earlier
verification boundaries.

> Local development update (2026-10-06): iOS shared-drive access through the household node is confirmed by the user over 5G on cPhone (iPhone 13). The signed LePan 0.7.26 (74) update is installed; it clears stale routes on network changes, races public addresses after a short LAN head start, and rediscovers failed routes before read-only retries. Simulator/device builds, signature verification and static checks passed; no automated tests were run. Read-only access requires a reachable node; uninterrupted network handoff and throughput remain unverified. See the [design and installation record](LIFEDRIVE_REACHING_A_NODE.md#remote-shared-drives-through-the-node-ios-2026-10-06). No node or store release was published for this update.

> Local development update (2026-09-26): Following App Store approval, the Photos upload extension is integrated and discovers each paired node’s HTTPS destination. MiniPC’s DNS, public TLS, renewal timer and complete photo-upload route are verified. Signed build 42 is installed on cPhone, its enabled status is confirmed, and MiniPC recorded a successful iOS background upload at 08:59:24 Taipei. Owner-domain Linux HTTPS setup is implemented in source; installer publication, broader reliability and automatic multi-node enrollment remain open. See the [rollout status](LIFEDRIVE_PHOTO_UPLOAD_FOLLOWUP.md). The App Store version has not been updated.

> Local development update (2026-09-19): [Hybrid Storage](LIFEDRIVE_HYBRID_STORAGE.md) is implemented and tested in the working tree, and its catalog code was exercised live on minipc with a throwaway identity. It has not been deployed and no drive has been migrated; the published/staging evidence below predates it.

Baseline below last verified: 2026-09-12; dated updates above record later work.
This page separates the current development build from
the published installer and older session snapshots. See the
[documentation index](README.md) for architecture, runbooks and historical evidence.

## Deployment boundary

| Component | Last verified state |
|---|---|
| Published installer baseline | `@inoku/lifedrive` 0.7.24; npm `latest`, assets and both workflows verified; see [September 12 deployment](LIFEDRIVE_RELEASE_2026-09-12.md) |
| Shared-file deployment | `lepan.org` routes and browser fallback deployed September 11; retained in 0.7.24. See [September 11 record](LIFEDRIVE_RELEASE_2026-09-11.md). |
| MiniPC MApp | Published version `184`; explicit health and static assets report 0.7.24; interpreted `last` health displays cached 0.7.23 |
| MiniPC identity service | Matching 0.7.24 public-release binary installed and service health verified |
| iOS development app | Signed app and Files extension installed on cPhone; builds and signature verification passed |
| Preview correction | Simulator reproduced blank/partial thumbnails and the 2 MiB image cutoff; fixed and installed on cPhone at 10:31 Taipei. 21 media checks, eight pixel comparisons, malformed-EXIF checks and temporary cleanup passed. Old diagnostic folders absent from Files. See [verification](LIFEDRIVE_PREVIEW_FIX_2026-09-12.md). |
| Durable backup ingress and previews | Installed on MiniPC/cPhone: private node upload queue, independent IPFS conversion, quiet retries, local preview generation and bounded remote reads with nearby prefetch. Runtime backup, speed and cross-device preview observation remain pending. See [release record](LIFEDRIVE_RELEASE_2026-09-12.md). |
| Storage areas | Separate private Files and Backups containers implemented; installed on MiniPC and cPhone, including File Provider; web update published and live bundle hash verified; node privacy/readback verified; no automated suite run. See [record](LIFEDRIVE_STORAGE_AREAS.md). |
| Empty Trash | Added independently to Files Trash and Backup Trash on iPhone and web, with confirmation and partial-failure reporting. Installed on cPhone at 21:42 Taipei on 2026-09-10; live web bundle verified. No trash was cleared during deployment. |
| Backup chronology | Photos by oldest capture date; Files by oldest modification date across all selected folders. Latest confirmed source dates shown in Auto sync and Synced. Signed build passed and installed on cPhone at 21:47 Taipei on 2026-09-10; interactive ordering check pending. |
| Background backup | iOS 26 continuous background execution for a user-started backup pass, system progress and resumable upload checkpoints. Signed build/static checks passed; installed on cPhone at 22:33 Taipei on 2026-09-10. Tap Sync now to request background execution; actual lock/background continuation verification pending. See [record](LIFEDRIVE_STORAGE_AREAS.md#continuing-a-backup-in-the-background-2026-09-10). |
| Overnight backup update | September 11 candidate runs Photos and Files independently, retains completed-copy indicators, and keeps unfinished backup uploads for seven days on the node. Signed app and native builds passed; installed on cPhone and MiniPC. Overnight verification pending. See [record](LIFEDRIVE_STORAGE_AREAS.md#overnight-upload-retention-and-independent-sources-2026-09-11). |
| Final saving and Settings | Recovered the stuck 490 MB video: node reached 143 photo resources plus 11 Files backups. Installed short finalization polling, closed-handle recovery, independent Settings reads and visible Sync now controls. Builds/static checks passed; further interactive/overnight observation pending. See [record](LIFEDRIVE_STORAGE_AREAS.md#short-finalization-requests-settings-and-visible-controls). |
| Small-photo latency | Installed one-request uploads up to the node's 4 MiB chunk limit, faster initial status checks and deferred working-tree preparation on cPhone/MiniPC. Builds/static checks passed; overall speed improvement not yet quantified. See [timing observations](LIFEDRIVE_STORAGE_AREAS.md#small-photo-latency-2026-09-11). |
| Backup edits and Trash | Storage-area-scoped optimistic changes and per-item rollback; shared Files/Trash grid/list labels and covers. Native service supports authenticated reads of actual Trash items; MiniPC health and binary verified. Signed iPhone build passed; interactive verification pending. See [record](LIFEDRIVE_STORAGE_AREAS.md#immediate-backup-edits-and-shared-trash-presentation-2026-09-10). |
| Lightweight backup browsing | iPhone backup folders and Backup Trash use metadata, cached/local thumbnails, small video posters or icons. No original downloads for covers, text cards or searches; backup search is filenames only. Signed build and static checks passed; interactive transfer verification pending. See [record](LIFEDRIVE_STORAGE_AREAS.md#lightweight-backup-browsing-2026-09-10). |
| WeChat removal | Dedicated source and UI removed; signed build compiled and installed on cPhone on 2026-09-10 at 17:53 Taipei; [discovery record](LIFEDRIVE_WECHAT_SYNC.md) |
| iOS Files integration candidate | Installed on cPhone and MiniPC; user confirmed Files browsing; synthetic upload, replacement and download verified byte-for-byte; WeChat rejects both folders and the LifeDrive root (`所选位置不正确`); see [implementation boundary](LIFEDRIVE_IOS_FILES_PROVIDER.md) |
| Photos grid scrolling | Removed per-card parent-view invalidations, stabilized card heights, and decoded cached covers off the display path. Signed builds and 21 media checks passed; installed cPhone September 12 at 11:10 Taipei. Physical swipe smoothness remains unverified. See [record](LIFEDRIVE_PREVIEW_FIX_2026-09-12.md#photos-grid-scrolling-correction--september-12-1110-taipei). |
| Physical iPhone | Updated app and Files extension installed on cPhone (iPhone 13), preserving the existing pairing |

The September 12 release includes durable node ingress and client previews.
The [hosted demo](https://inoku-lifedrive-demo.jackbmw.chatgpt.site) is separate
from the installable npm upgrade and was not republished. Only the identity
service was restarted; Leither was left running. Binary hashes, rollback
location, cache caveat, and publication evidence are in the
[release record](LIFEDRIVE_RELEASE_2026-09-12.md).

## Desktop installer follow-up and delivery

- Add a native upgrade-available notice to the installed Windows and macOS
  LePan Setup applications. The browser interface already reports LifeDrive
  application updates, but the installed desktop launchers do not perform a
  background version check or show an operating-system notification.
- Windows and macOS installers use stable `https://lepan.org/download/...` URLs.
  The existing Cloudflare Worker streams and caches the allowlisted latest
  GitHub Release assets, so releases retain one authoritative binary copy and
  require no separate R2 upload.

## Implemented behavior

- All allowlisted identity-service operations avoid nested `RunMApp` calls.
  Only the startup compatibility probe calls the MApp before serving requests.
- Quota changes preserve unrelated configuration and report a required Leither
  restart. Usage comes from Leither's entire repository; missing statistics are
  unavailable rather than zero.
- Folder creation, rename, move, copy and deletion update iOS Files
  optimistically. Failures restore affected items; stale listings cannot overwrite
  pending edits. Copy retains success feedback. Rename, move and deletion are
  silent on success. Folder context menus omit Open.
- Settings groups **Device name**, Node and LifeDrive under **This phone**, and
  **Username**, Used and Limit under **Storage**. Profile and About are absent.
  Editable values use Save/Cancel sheets. Device names persist locally, synchronize
  with My devices and preserve identity keys. Ordinary devices can rename
  themselves; other-device management remains restricted.
- Shared posters are generated on the node and cached by drive/content ID.
  Devices fetch the same small JPEG without opening or downloading the video.
  FFmpeg and cache limits are described in the
  [service guide](../apps/lifedrive-identity/README.md#shared-video-posters).

See the [iOS guide](../apps/lifedrive-ios/README.md) for current UI behavior. The
[UI specification](LIFEDRIVE_UI_SPEC.md) distinguishes the current iOS contract
from broader Phase I targets.

## Evidence and remaining verification

| Area | Recorded verification | Remaining boundary |
|---|---|---|
| Native quota and usage | User confirmed quota updates; production readback reported about 184.47 GB; binary/health matched | Usage is repository-wide, not drive-only |
| Settings editors | Live simulator keyboard, validation, Save/Cancel, quota refusal and restart-toast checks | About/profile checks describe an earlier UI; see the [Settings record](LIFEDRIVE_IOS_SETTINGS_VERIFICATION_2026-09-09.md) |
| Device name | Saved in Settings, reflected in My devices, retained after relaunch, restored through My devices | Failure and non-manager-device interactions were not exercised |
| Video posters | Five real videos, identical cached JPEGs from fresh clients, head/tail-index and short-clip fixtures | No two-physical-device enrollment test; see the [poster record](LIFEDRIVE_VIDEO_POSTERS_2026-09-09.md) |
| Optimistic file operations | Signed build/static review; user accepted the behavior | No dedicated automated regression suite; broader failure/concurrency coverage remains |

Acceptance remains for browser approval, invitation sharing, revocation during
transfers, multi-user isolation and interrupted enrollment/recovery. iOS Photos
and Files have opt-in additive backup and a Synced browser in the development
app. See the [simulator record](LIFEDRIVE_SYNC_BROWSER_SIMULATOR_2026-09-10.md) for
verified scenarios and remaining multi-device acceptance. The WeChat-specific adapter has been removed after its backup flow rejected
LifeDrive and explicitly required storage connected to the phone's charging
port; see the [closed discovery record](LIFEDRIVE_WECHAT_SYNC.md). The general
Files provider remains available for reads, new files/folders and version-checked
updates, with synthetic upload, overwrite and download verified on cPhone. The MApp and native service have no automatic implementation
parity check. Release authentication was repaired on September 10: the dedicated
repository-scoped token is configured and the GitHub Actions credential check
passed. See the [release runbook](LIFEDRIVE_NPM_INSTALLER_RELEASE.md#31-source-repository-token)
for permissions, expiration, and rotation verification.

## 2026-09-11 — Connection races and page caches

The iPhone uses its cached node IP immediately while fresh discovery races IPs
in batches of four. The winner is used for subsequent requests. Settings and My
devices restore identity-scoped display metadata across launches and refresh when
opened. Cached values remain visible if refresh fails. Pending approval codes
and credentials are not written into this cache. Signed build and static review
are the validation scope; network-transition behavior still needs observation on
the phone. No tests were run.

Installed the signed iPhone update on cPhone at 10:36 Taipei. No node-service
update was needed for these client-side changes.
