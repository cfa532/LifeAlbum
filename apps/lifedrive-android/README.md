# LifeDrive for Android

The Google Play brand is **LePan**, localized as **乐盘** in Chinese. See
[store naming and setup](../../docs/LEPAN_STORE_SETUP.md) for the exact locale
mapping and shared release configuration.

Native Kotlin/Jetpack Compose counterpart to `../lifedrive-ios`, using the iOS
source at `56dac67a33f23e80e7e364e2a664d92da0890544` as the reference. It connects
to the same LifeDrive application and household identity service. It does not
embed the web demo or require a different server application.

The app targets Android 16 (API 36), supports Android 10 (API 29) and later, and
compiles with SDK 37. Its application ID is `uk.inoku.lifedrive`. Version 0.1.0
is the first Android development build, independently versioned from the node.

## Media browsing

Files, backups, network drives and shared links show cached or node-generated
previews in lists and grids. An unavailable preview leaves the file icon;
browsing never downloads an original to generate a cover. Copies already on the
phone may still supply covers without a network download. Opening a file starts
its original download or media stream. Neighboring gallery pages may reuse
existing local originals, but do not download unopened files.

Full-screen photos keep their preview visible with a bottom progress bar while
the original downloads. The indicator changes to “Rendering…” during decoding
and disappears when the image is ready. Streaming media uses an activity bar
while preparing or buffering. Closing the viewer or a failure ends the indicator.

### WMV, AVI and FLV playback

Android's own player has no demuxer for these containers, so libVLC
(`org.videolan.android:libvlc-all`, `VlcVideoPlayer`) plays them, as MobileVLCKit
does on iOS; every other format keeps Android's player. Files, network drives and
shared links stream through the same range readers and disk cache, presented to
libVLC as a seekable proxy file descriptor. Chat archives play the cached
original attachment. Before raising the libVLC version, confirm its arm64
libraries' `PT_LOAD` alignment is 16 KB, which Google Play requires; 3.7.8's are.

A WMV, AVI or FLV video in Files also has Convert to MP4 in its actions: the
node's FFmpeg saves an MP4 beside the original (`video.convert`,
`apps/lifedrive-identity/video_convert.go`), for browsers and other players.
The app only places the order. A refusal is shown at once; a conversion that
fails later is kept by the node (`video.convert_failures`) and shown with the
next refresh until it is dismissed (`video.convert_dismiss`).
Network drives are read-only, so their videos only play.

## Creating shared links

The share composer uses a native Material 3 form with a left-aligned app bar,
selected-item summary, outlined expiry and download-limit fields, and a password
switch. The form omits section headings, the password-switch explanation, and
the link-access note above the button. The expiry and download-limit hints remain.
A full-width **Create link** button follows the form controls with the same
horizontal alignment and scrolls with them. Zero still means no expiry or no
download limit. Password protection reveals an editable password with a Generate
password icon; upload links require a password and also offer a destination
picker, file-size limit and automatic approval switch.

Creating a link disables editing and shows a spinner in the Create link button until
the node confirms publication or reports an inline error. Both pages use compact
app-bar and item titles. The confirmation shows a small success indicator,
selectable link and password fields, and Copy link and Share buttons side by side
directly below the content, scrolling with it. Its app bar has a Close icon;
protected links include their password in the copied or shared text.
The form uses the app's existing blue palette in light and dark
mode and is localized in all four supported languages.

Files and Synced submit `share_create` with `async=1` and poll the owner-only
`share_status` receipt by token. Older nodes ignore that option: if their
60-second bridge expires while the snapshot is still publishing, Android looks
for the same token in `share_list` instead of publishing it again. Waiting is
bounded to 15 minutes. Closing the app does not cancel node-side publication;
completed links remain in Share & receive. Network-drive and upload links keep
their existing creation operations.

## Opening chats

The reader first shows a small, separately encrypted cache of up to 30 messages
around the saved reading position. It restores the complete cached history in the
background. On an uncached open, it resolves the newest month directly, decodes
only its last 30 messages for the first screen, then decodes the rest off the UI
thread. Index, deletion and avatar revalidation follow the opening screen.

Message keys and the visible-row anchor keep the reading position when background
history arrives. Earlier months still load on demand. Refresh checks month content
IDs and reuses unchanged parsed months instead of repeatedly decrypting, decoding
and rewriting the same history. A partial opening snapshot never replaces the
complete history cache.

The existing archive encrypts an entire month as one authenticated AES-GCM file.
The first uncached open must download and authenticate that file before showing
messages; smaller network reads need a separately encrypted page format from the
backup writer. No plaintext chat content or keys are sent to the node for paging.

The Mate30 ANR on November 20, 2026 at 14:06 was an input-dispatch timeout
(5,004 ms), not a recorded out-of-memory exit. Its main-thread stack was
`ChatScreen.refreshChat → ChatDeletions.allows → ContentReset.generation →
Credential.scope → hex → String.format → Android ICU`. The reader now snapshots
the deletion cutoff once and filters bulk messages off the UI thread. Hex encoding
uses direct ASCII digit lookup, and identity scopes reuse the hash while their
input IDs are unchanged (pairing can still change those IDs). Opening a chat also
reuses archive discovery instead of rescanning the backup listing on every
recomposition.

## Build and install

Open this directory in Android Studio, select the `app` configuration, and use
an Android SDK 37 installation and JDK 17 or newer. Gradle 9.5.0 and the plugin
versions are pinned. Android Studio's bundled JDK was used for the initial build.

The project has separate distribution flavors. `googlePlay` relies exclusively
on Play for updates. Like Tweet Android's non-Play build, `direct` checks the
paired server's release flag, resolves the advertised immutable package MiMei,
and uses Android `DownloadManager` so a download survives backgrounding or
process termination. It verifies size, SHA-256, package name and version code
before opening Android's installer.

```sh
./gradlew :app:assembleGooglePlayDebug :app:lintGooglePlayDebug
./gradlew :app:assembleDirectDebug :app:lintDirectDebug
```

This compiles and runs static analysis, not tests. The installable development
APKs are written below `app/build/outputs/apk/googlePlay/debug/` and
`app/build/outputs/apk/direct/debug/`.

```sh
adb install -r app/build/outputs/apk/direct/debug/app-direct-debug.apk
```

No credentials, device invitations, signing keys, node configuration, or
developer-specific SDK paths belong in the project. Use Android Studio's local
SDK configuration or `ANDROID_HOME`. Release signing and store publication are
not configured; development-device APKs use Android's local development signing identity.
For the mate30 installation, `:app:assembleDirectRelease` builds the non-debuggable
Release variant. Its unsigned APK is aligned and signed outside the repository
with the same existing local development certificate as the installed app,
then installed with `adb install -r`. This is a device release build, not a
store-signed distribution. Android version 0.1.1 (3) contains the localization
and backup-continuation fix; its version is independent of the node release.

## Settings and sync UI parity (2026-10-17)

The Android UI now follows the iOS updates through source commit `649183a`:
Auto sync and Sharing are in This phone; Files integration is below Storage;
Clear cache shares the Support group without a heading or info button. The
node and app versions appear as fine print at the bottom without a build
number. Settings explanations open from info buttons, and Request links uses
the approved upload-and-approval wording. Links you shared has no info button.
Auto sync labels its network section Auto sync on without an info button;
Android has no backup-reminder section. Photos and Files in Synced offer
Turn on while disabled, using the same explicit consent and Android permission
flow as Auto sync. Android-specific access and error messages remain visible.

Direct Release **0.1.24 (27)** was installed in place on **Mate30** on
2026-10-17. The APK signature matched the installed app, and device inventory
confirmed version 27, a non-debuggable app, and the original installation date.
The direct release build and lint completed with no lint errors (warnings
remain). No tests or live permission/backup exercises were run. Local device
signing was supplied through a temporary build configuration; no signing
configuration or credentials were added to the source tree.

## Mapping to iOS

Phone setup prefills the display name with English **Owner** in every interface
language and the device name with
Android's reported model (for example, **Pixel 10a**). Both remain editable.
An invitation that creates another user (a household invitation) sends **user** plus three
random digits (for example, **user482**) instead of the untouched **Owner** default,
so the new user is not a second Owner.
The owner name is required before pairing, and a blank device name uses the model
default. QR scanning uses the bundled ML Kit model,
with a 1920×1080 capture preference, tap-to-focus, pinch-to-zoom, automatic zoom
suggestions, and optional torch. The scanner receives rotation-aware camera
frames and releases each frame after decoding, including cancellation. The model
ships in the APK rather than requiring a Google Play model download.

The required-owner-name update was installed in place on **Mate30** on
2026-10-13 as direct Release **0.1.23 (26)**. The existing development signing
certificate matched; device inventory retained the original installation date
and confirmed a non-debuggable app. The installed APK matched SHA-256
`73aa0a158f668a886c6e23d38b70e957b76a53f43c15ead6db9c9180e8c27a48`.
No tests or live pairing checks were run.

A subsequent same-version direct refresh on 2026-10-13 keeps the default
**Owner** in English in all interface languages. Mate30's installed APK matched
SHA-256 `71cce375b6e79ac30ccf26626eae3a5755ef6b548bb0d92cab5468c8af372475`;
its original installation date was preserved. Build and signature checks passed;
no tests or live pairing checks were run.

| iOS screen or behavior | Android implementation |
| --- | --- |
| Files / Synced / Settings | Same three tabs, native navigation, grouped settings, light and dark themes; original iOS launcher artwork |
| Dismissible setup sheet | Tabs remain available before pairing; import an invitation file or paste on demand |
| Household enrollment | Setup claim, member invitation, device binding approval, match-code polling, independent Ed25519 key |
| Legacy identity | Sodiumv2 identity import, public-key validation, short signed passports, cached Leither session, browser QR handoff |
| Files | 104 dp adaptive grid or list; folders first; Name/Size/Type sorting; direct photo/file upload buttons; pull to refresh |
| File actions | New folder, rename, move, copy, share, Download, Trash, restore, permanent deletion, multi-selection |
| Search popup | Keywords, persistent content-search checkbox, Cancel/Search; recursive filename search; supported document text search |
| Preview | Zoomable image, PDF pages, bounded text preview; seekable video/audio using authenticated ranges; external application fallback |
| Network drives | Read-only SMB shares read by the node: **New connection**, discovery, share chooser, connection alias, browse, previews, streaming, Download (see [Network drives](#network-drives)) |
| Download | Files, synced files and network drives share a durable queue with Pause, Resume and Cancel; images/videos save to MediaStore and other files to Downloads |
| Upload | Persistent WorkManager jobs, nonblocking picker handoff, progress notifications, automatic retries, server-confirmed offsets, final-save polling and original filenames |
| Synced | Discover source folders across devices, including the existing `iOS/Photos` and `iOS/Files` archive layout; separate Backup Trash |
| Auto sync | Consent per source, Android photo permissions, persistent selected-folder grants, unmetered-network policy, Sync now, cancellation, saved-copy receipts and dates |
| Background backup | Independent WorkManager workers for Photos and Files, progress notifications, new-photo trigger, periodic checks, automatic retries and retained upload checkpoints |
| Device management | Browser QR approval, invitation attachments, own-device invitations, user invitations, approval codes, rename, revoke, promotion, members |
| Sharing | Managed file/folder links, expiry, opening limits, optional passwords, upload-request passwords, incoming delivery approval, link revocation |
| Incoming shared links | `lifedrive://ipfs/...`, `lifedrive://share/...`, and matching HTTPS links; public resolution and pin/import to the user's node |
| Settings | Device name, node/version, username, storage usage/limit, forget identity, transfer retry controls |
| System Files integration | Opt-in Android DocumentsProvider: browse, read, create files/folders, and replace content with expected-version protection |
| Receiving shared files | `ShareReceiverActivity` answers `SEND`, `SEND_MULTIPLE` and `VIEW content:` for any type, so the system share sheet and every "open with" chooser offer LifeDrive. Files are taken while the share grant is open behind a small progress card, then queued as ordinary background uploads into `Shared/<sending app>` — the referrer names the sender, mapped like the iOS bundle identifiers, with `Shared` itself when it does not. An unpaired phone stages the files (`PendingShares`) and drains them into the queue on the next open. Before starting an upload, the client asks the node to create the destination and its parent folders if needed. This also covers retries of already-queued shares. |

Platform labels use “My Android” and “Android Files”; stored backup source
directories remain `Photos` and `Files`, so either phone platform can browse
the other's archives. Android cannot read another application's private files.
Folder access must be granted with the system folder picker.

Synced restores cached backup folders, including a confirmed empty listing,
across navigation and app restarts. Automatic foreground refreshes reuse that
listing. Pull-to-refresh fetches the current backup tree; newly confirmed
backup uploads invalidate the cache so the visible list updates. The saved
invalidation markers also cover uploads completed while the app was closed.
The cache remains scoped to the identity and content-reset generation. Backup
passes trust confirmed receipts for unchanged sources and use `file_get_info`
only for the deterministic target of an item without a matching receipt. They
do not request a complete node listing. Background uploads save an invalidation
marker without refreshing the off-screen backup browser.

In both a Synced source and Auto sync settings, **Sync now** changes to
**Stop sync** while a backup worker is running. Stopping cancels active and
scheduled backup jobs, retaining source consent, folder grants and upload
checkpoints. The pause persists until an explicit sync request; manual Files
uploads continue independently.

Tapping **Synced** from another tab restores its screen. Tapping it again while
already in Synced returns to the main source list, including from nested
folders, Backup Trash and Auto sync settings. Navigation does not stop sync.

## Media reads

Listed photo, video and file CIDs are read directly from the node's `/ipfs/`
gateway with validated HTTP byte ranges. Native media reads no longer request
file tickets or pass file bytes through `household_file`. Pending ingress without
an IPFS CID and non-Leither connections retain signed reads. Directory listings,
mutations and poster-generation requests still use the identity service.

Node discovery refreshes at most once a minute while a saved route exists;
failed CID connections retire that route immediately. Browsing reuses local
covers or requests node-generated previews. Missing previews never trigger an
original download. Full-image viewers reuse downloaded copies, and only the
selected gallery page may start a new original download.

## Network drives

Android has the iOS network-drive module. The node is the SMB client, so browsing,
previews, streaming and downloads use the same signed household requests on Wi-Fi
and mobile data; the phone never connects to the SMB server. No node or service
change was needed: Android calls the existing `network.discover`, `network.shares`,
`network.add`, `network.list`, `network.rename`, `network.remove`, `network.browse`,
`network.preview` and `network.read` operations, which the node already allows for
a native device. A device with device-management permission creates, renames and
deletes connections; any paired phone may browse them. Deleting a connection never
changes the files on the share.

**Files home.** The corner menu has **New connection** below **New folder** (enabled
for a device manager, household nodes only). Linked drives appear first in the Files
grid and list, newest first, before folders and files. Long-press a drive for Rename
and Delete Connection. Opening a drive replaces the Files screen; the title is the
alias, and below the bar a path shows a tappable `/` for the share root followed by
each folder. It scrolls horizontally and is hidden at the root. Back moves up one
folder and leaves the drive from its root. Sorting (Name, Date, Size, Type) is saved
per account, connection and folder, with folders first; Date is the share's own
modification time. Grid or list is Files' own preference.

**New connection.** The sheet searches the node's LAN for SMB servers. Choosing one
fills the address and, when sign-in is ready, finds its shares; a single share is
selected, several open a chooser, and nothing is saved until **Connect**. Guest is the
default; Registered user takes a username, password and optional domain. Manual share
entry is behind its own toggle. Passwords stay in the sheet only until saved, are
cleared when it closes, and are stored by the node as authenticated ciphertext.

**Listings.** A saved listing for each account, connection and folder paints first and
is revalidated in the background; refreshing never clears it, an unchanged result does
not replace it, and a late reply cannot overwrite a different folder. Offline failures
keep the saved contents; a revoked device, removed connection or unavailable path
clears what no longer applies. Listings survive relaunch (at most 128 snapshots and
32 MiB on disk; 24 folders and 40,000 entries in memory). The folder and the New
connection form live in the application model, so rotating the phone keeps both.

**Previews and viewing.** Rows use Files' covers, and personal files, backups,
network drives and shared links request the same node-generated derivatives
(`NodeThumbnail`). The node stores each preview after generating it, including
from embedded RAW JPEGs. The phone never reads original ranges or downloads an
original for a list or grid cover. Pending previews retry after the requested
delay; unavailable previews leave an icon. Existing local originals can supply
covers without a download. Text documents show their opening lines. The gallery
reads only the selected page; neighboring pages reuse local copies only.
A read carries as much as the node announces (`max_read`, 4 MiB by default; 512 KiB until it has), because
every request passes through the node's interpreter one at a time and the number of requests is the cost.
Photos, PDFs and text open from a downloaded copy; video and audio stream through
`MediaDataSource` ranges, seeking included, and each range is kept on disk so replaying
fetches only what was not seen. Long-press offers Share and Copy to Files for
network files and folders, plus Download for files. Network sources remain read-only.
Download uses a notification-backed WorkManager job, leaving browsing and other app
actions available and continuing when the app goes into the background. Images and
videos save to Pictures/LifeDrive and Movies/LifeDrive; other files save to
Download/LifeDrive. Incomplete MediaStore entries remain hidden. Verified byte offsets are saved after
each durable chunk. Interruptions, Pause and failures retain the prefix for Resume;
Cancel removes it. Resumed reads keep their original content ID or network version,
so changed sources cannot be mixed with the retained bytes. Download errors are retained across app restarts and require
an explicit OK in the app; tapping outside or pressing Back does not dismiss them.
The notification provides progress and Cancel. No automated tests or live download
exercises were run for this change.

**Cache.** Ranges, covers, downloaded copies and listings are scoped to the account,
connection, path, version and size, and a changed file reads as a refresh error rather
than mixed ranges. They share one 8 GB (8,000,000,000-byte) budget with every
other disposable cache (opened files, video pieces, chat pages, covers, text
previews) and never expire by age; access renews an entry, and the least recently
used go first when new content needs room. Files prepared by an open gallery and
entries used in the last minute are never evicted; a long pause on a stream can in
principle lose its ranges when the budget is exceeded. Removing a connection or forgetting
the identity discards its content; **Clear cache** clears the content and downloads
but not listings.

**Remote access.** The node is reached over mobile data as it is from Wi-Fi. Node
routes are discarded when the default network changes and any search in progress is
cancelled. LAN addresses get a 250 ms head start before public addresses race on their
own, so stale LAN interfaces cannot delay mobile data. A failed request retires only its
own route before the single read-only retry, and `network.*` reads are retried like
other reads; adding, renaming and removing are never replayed.

Validation so far is compilation and the shared translation check. The module has not
been run against a node on a device, and no throughput or Wi-Fi/mobile handoff
measurement was made. MKV/WebM/AVI playback is whatever the phone's `MediaPlayer`
supports; iOS refuses those formats, Android does not.

## Background transfers

Files restores the account-scoped listing before any network refresh, including
an empty saved listing and cached Trash/Backups. Like iOS, returning to the
foreground schedules a quiet Files refresh after one second. Backups are only
fetched when their cache is missing or a worker has confirmed new files.
Startup does not show a loading spinner; pull-to-refresh
remains immediate and shows its progress indicator. Cached rows stay visible
while revalidating or offline. Completed
upload jobs are remembered so old successes do not trigger a new reload/toast on
every launch. If uploads or backups change the catalog between listing pages,
the client discards the partial listing and retries from the first page, up to
three attempts. Continued changes retain the saved listing with a brief notice.
Covers use bounded memory and disk caches keyed by account, storage
area, path and content ID, so unchanged thumbnails survive process restarts.
Text-file grid cards show up to six opening lines, read from at most 2 KiB and
cached by account and content ID. Plain text, Markdown, CSV, JSON, configuration
and common source files are supported; empty or unreadable content retains its
document icon. Compact list rows retain their icon, as on iOS.

Files has one **Add** button opening Android’s system document picker for photos,
videos and other files, with multiple selection supported.

Files uploads are stored as individual WorkManager jobs, outside the screen's
busy state. Picker read access is retained until a private durable copy is ready.
Jobs survive navigation and app process recreation, wait for connectivity, and
retain confirmed upload offsets. Every queued job restarts when LifeDrive returns to the foreground, including jobs
that exhausted their automatic retries. Failed jobs waiting in retry backoff get
a fresh attempt on return; active transfers and newly queued work are kept.
Saved payloads and upload checkpoints remain available across these retries.
The status banner shows a separate filename and status/percentage line, a
determinate bar while sending, and a direct **Cancel** button for the displayed
file. It has no separate **Uploads** button. Tap the banner's text/progress area
to inspect the queue, cancel another waiting item or retry stopped uploads;
the upload notification also offers **Cancel**. Cancellation is recorded
without waiting for the batch-copy queue and checked before each chunk and the
final save request. The transition to saving and the cancellation marker share
one gate: after saving starts, Cancel is removed from the row and notification.
A stale Cancel action reports that uploading has finished and saving is underway.
The app checks the server's abort response: `aborted` confirms cancellation;
`staged`/`committed` means the server has already accepted the file and it remains
on the drive. An uncertain response keeps the cancellation marker and checkpoint,
shows cancellation pending, and retries the abort on foregrounding. It never
resumes that upload. Other queued uploads continue.

Upload status uses explicit waiting, preparing, sending, saving, automatic-retry,
stopped and cancellation-pending phases. WorkManager can have several running
workers waiting for the transfer lock, so its RUNNING state alone never means
bytes are being sent. The banner follows the active file, names it and shows the
remaining file count; waiting, retrying and stopped jobs do not spin. The Uploads
dialog and active-file notification use the same localized phase wording. Only
the worker holding the transfer lock posts a progress notification.
Submitting files or draining shared files does not also show an initial
"adding", "queued" or "uploading shared files" toast.

Sending percentage measures confirmed bytes. At the end of sending, **Saving on
your node…** replaces the percentage until the node confirms the saved file.
Only a worker that actually saved a file triggers a silent listing refresh;
successful upload and cancellation do not emit a toast. Failed or retrying uploads expose **Retry uploads**, with the last
error in the dialog instead of using it as the banner status. Automatic retry
and retained upload checkpoints are unchanged.

The direct release **0.1.23 (26)** with these status changes was installed in
place on **Mate30** on 2026-10-09. The release build and static release analysis
passed, and its local development signing certificate matched the installed app.
The installed APK SHA-256 was confirmed as
`c4e510573b3c62549a73c1241cc246043c8def7d1d9a8653b5cc9bf517bdf3a7`.
The original installation time was retained and the updated app is non-debuggable.
This is a same-version local refresh, not a published direct-update release.
No tests or live upload checks were run.

A subsequent same-version direct refresh on Mate30 on 2026-10-09 removed the
initial upload toasts for selected and shared files. Its installed APK matched
SHA-256 `2eca1fa629da38b8cd24cdfbe949aa0f9e9055a42ceb2fd2ee14cb4929bfd416`.
The release build and signature verification passed; no tests were run.

The visible-progress/direct-Cancel revision, including silent upload completion,
was installed on Mate30 on 2026-10-09 as direct **0.1.23 (26)**. The installed APK
matched SHA-256 `e7eda0b335e2bce15451f0ad166dbfb5680e5a1ba5d5af735e29496ca3c28eb4`.
The original installation time was retained. The direct release build and
signature verification passed; no tests or live upload checks were run.

The **New Shared Drive** menu-label update was installed on Mate30 on 2026-10-09
as direct **0.1.23 (26)**. The installed APK matched SHA-256
`4ba6d6d7a8c3dcf973396e2f22991f906cb4d5fcf8f53afcc2a7075f0113a32c`.
The direct release build and signature verification passed; no tests were run.

The Android share receiver shows **Preparing…** only while securing access to
the incoming file or copying it from the sending app. Once WorkManager has
accepted the upload, it closes the share screen without a success toast.
Errors and the unpaired-device handoff still explain what needs attention.
Uploads into `Shared/<sending app>` then continue
through the same background worker as uploads selected in Files.
Photos and selected-folder backups are separate jobs with the configured Wi-Fi
policy. Changing or stopping backup jobs does not cancel manual Files uploads.

All three use bounded eight-minute passes rather than relying on permission to
start a foreground service from the background. Backup passes persist a fresh
continuation before returning success at their normal time limit. Continuations
have a ten-second minimum delay while charging and a fifteen-minute minimum on
battery, and all backup work waits while Android reports that the battery is low.
They resume from saved offsets/receipts without increasing failure backoff or
using up failure retries. Backup errors wait five hours between automatic retries
(WorkManager's maximum backoff), up to five retries before requiring attention.
Manual Files upload retry policy is unchanged. Opening the app and Sync now recover waiting
backup retries while leaving running work alone.
Explicitly stopped sync, disabled sources, drive-reset confirmation, and Wi-Fi
preferences remain respected. A new photo or video starts a Photos pass while the app
is closed: a one-shot WorkManager job watches the MediaStore image and video URIs,
waits one minute for changes to settle (ten at most) and runs under the same Wi-Fi and
battery constraints. A content trigger fires once, so each watcher run queues its
successor before it starts, and every other Photos run only makes sure one is waiting.
Files folders have no change signal, so six-hour periodic checks remain their only
background discovery and the recovery path for Photos. Android controls execution
timing and quotas. Force-stopping the app in Android Settings prevents execution until it
is opened again. Notifications are shown when notification permission is granted;
denial does not prevent background work.

The Saved count includes receipts for the active drive-content generation;
receipts from a prior reset do not count as current saved copies. Background
continuations follow [WorkManager chaining](https://developer.android.com/develop/background-work/background-tasks/persistent/how-to/chain-work).

## Incremental photo backup (0.1.18 / 20)

Android now follows the iOS incremental backup approach:

- A private SQLite index is scoped to identity and drive-content generation.
  Each mounted media volume has a MediaStore version and generation checkpoint.
  Android 11+ with full access to the enabled media types queries only rows whose
  `GENERATION_MODIFIED` increased. An unchanged generation needs no media query.
- The cursor and pending photo metadata commit in one transaction before uploads.
  Acknowledgment happens only after a durable receipt and is tied to the queued
  revision. Interrupted/failed items survive process death. Local deletion or
  trashing never deletes a copy on the node; unmounted volumes wait until available.
- Initial setup, media database replacement, permission changes and drive resets
  build a fresh baseline. Existing compatible receipts avoid rereading originals
  on the first upgrade. Edits reported by a generation change are checked even
  when size and modification timestamp are unchanged.
- Android 10 and selected-photo access use a metadata reconciliation fallback:
  Android 10 has no generation API, and selection grants can change without media
  edits. The index enqueues only changed metadata. Same-size edits with unchanged
  timestamps cannot be reliably detected on Android 10. Selected Files folders
  also retain metadata enumeration because document providers lack a common journal.
- Idle passes stop locally without contacting the node or posting a transfer
  notification. Local discovery and node preparation each have a 45-second budget;
  actual transfer work keeps the existing bounded eight-minute passes. These are
  cooperative cancellation budgets, not a measured battery/runtime guarantee.
- Receipts replace automatic remote-tree reconciliation: moving/deleting a backed-up
  copy on the node does not by itself cause reupload. A drive-content reset builds
  a new index; browser pull-to-refresh still fetches the node's current contents.

Background scheduling remains WorkManager-controlled. A new photo starts a pass about
a minute after it appears, once Wi-Fi and battery allow; the index keeps that pass cheap
when media churn leaves nothing new. This is best effort, not an immediate guarantee.
See the [MediaStore generation/version contract](https://developer.android.com/reference/android/provider/MediaStore).

Validation: the direct release build and Android lint were run without tests.
The signed direct release was installed and opened on the Pixel 10a; the device
reported version 0.1.18 (20). Its prior Google Play installation used a different
certificate and was uninstalled by the user before this installation.
Device battery, process-death, permission-transition and change-discovery acceptance
remain unverified for this release. Mate30 was not connected during this update.

## Security and consistency

- Household wire format mirrors the iOS implementation: Ed25519 request proofs,
  ephemeral X25519 agreement, HKDF-SHA256 directional keys and AES-GCM envelopes.
- The HTTPS transport pins the invitation's exact leaf-certificate SHA-256.
  Redirects are refused. Plain HTTP Leither routes carry encrypted envelopes.
- Device secrets are encrypted using a non-exportable Android Keystore AES key.
  Cloud backup and device-to-device extraction are excluded. Raw invitations
  are not saved as preferences; temporary invitation attachments expire locally.
- Public discovery checks `GetVar("", "hostid")` before accepting a route.
  Shared-link resolution does not attach the recipient's credentials.
- Listings, preferences, receipts, upload queues and document IDs are scoped to
  node, account, drive and enrolled device. Network operations reject a changed
  active identity. Forgetting stops scheduled backup and clears account caches.
- A complete listing is required before backup. Receipts only advance after
  the node confirms a saved object; changed files have content-derived names.
- A failed provider save keeps its edited payload in private app storage and
  exposes **Retry Files saves** in Settings. The saved expected content ID is
  preserved on retry; conflicting remote content is not silently overwritten.
- UI mutations and refreshes use revisions so an older listing cannot erase a
  pending edit. Batch failures report how many operations completed.

## Validation and remaining parity boundaries

The Android debug APK was built and Android Lint was run locally. Emulator
checks were explicitly requested: household pairing and the My devices layout
were checked against a live node. Background transfer checks are recorded below.
Physical-device acceptance and the full iOS parity suite remain outstanding.
Compilation and static analysis do not establish exact visual or behavioral
parity with iOS. This is a development implementation, not a verified production
replacement.

Background checks on the Pixel 9 emulator (Android 16), 2026-09-16:

- A selected test file queued offline without blocking Files navigation.
- After Home and process release, connectivity restoration restarted UploadWorker
  without reopening LifeDrive. The source grant and private queued payload survived.
- Modern Android rejected the original foreground-service restart; the final
  implementation uses bounded normal workers and separate progress notifications.
- The node's `lifedrive.drive.staging_unavailable` failure was traced to Leither
  requiring administrator authority for removal of the unpublished working tree.
  A scoped cleanup fix was installed in minipc's identity service. A subsequent
  102,400-byte Files upload completed without reopening LifeDrive; reading the
  committed file back produced the same SHA-256 as the original.
- Photos and selected-folder backup jobs were queued offline using isolated test
  fixtures. After Home and restored connectivity both workers completed, with
  saved-copy receipts for the image and file. The temporary selected folder was
  removed from sync settings afterward, restoring Files sync to off and leaving
  the previously enabled Photos setting intact. The node retried final conversion
  of the folder backup, then marked every test job complete. Reading all committed
  test backups back produced matching SHA-256 checksums; no accepted test job
  remained waiting in the node's incoming queue.
- Debug build and Android Lint passed. Focused identity-service regression checks
  passed for staging authority, path isolation, failed saves and version conflicts.
- Cached startup was checked by closing the process and relaunching with Wi-Fi
  and mobile data disabled. Saved rows and visible thumbnails appeared without a
  loading indicator or a repeated upload-complete toast. The connection failure
  produced the brief saved-files notice, and networking was restored afterward.

Direct-update acceptance on the Huawei Mate30, 2026-09-26:

- The installed direct build detected Android 0.1.17 (19) from LifeDrive 0.7.43
  and downloaded the immutable APK through Android `DownloadManager` from the
  package MiMei `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- The downloaded 6,261,442-byte APK matched CID
  `QmeQphu1BcPwrYfdn7Qdm7Ss8HRa75w1FVkD3VPXQFVB7J` and SHA-256
  `04a2e403c4e6b6094a55a9432ec5324bcaf10ab48ed6a7e818adfe02c3ade992`.
- Huawei's installer required its unverified-app acknowledgement and the
  phone's lock-screen PIN, then replaced Android 0.1.16 (18) with 0.1.17 (19).
  Package inspection retained the original `firstInstallTime` and recorded a
  new `lastUpdateTime`, confirming an in-place upgrade rather than a reinstall.
- The first transfer exposed an unreachable overlay provider being preferred
  over the public node. LifeDrive 0.7.43 corrected provider ordering; the retry
  selected the reachable public IPv4 provider and completed successfully.

Tweet's `TweetFeedViewModel`, `TweetWorker` and `MainFeedCheckWorker` were reviewed
as references for persistent WorkManager jobs, URI grants and independent UI
status. LifeDrive keeps its own encrypted protocol and resumable offsets.

The following require device acceptance before a production release:

- Invitation claim/binding, pinned HTTPS and encrypted Leither transport against
  a real node, IPv4/IPv6 and changing LAN/public routes, revocation and legacy QR.
- Photo permission variants, folder providers, background scheduling, force-stop,
  interrupted transfers, upload finalization and provider-write conflicts.
- Codec support, image rotation, large-file previews, accessibility, rotation,
  multi-window layout and visual comparison against the paired iOS app.
- Stock Android PDF text extraction is available from API 35. Earlier supported
  versions preview PDFs but report them as unsearchable by contents; no OCR is
  performed. Bounded image covers may fall back to a type icon when a format
  needs bytes beyond the preview range. Android media codecs differ from iOS.
- Background scheduling is controlled by Android and the phone manufacturer;
  it does not reproduce Apple's BGContinuedProcessingTask UI or guarantees.
- Verified HTTPS links on `lepan.org` and `ledrive.org` rely on the
  `/.well-known/assetlinks.json` that `deploy/inoku-deeplink/worker.js` serves,
  which lists the Play app-signing and direct-APK certificates. A new signing
  key must be added there. The custom LifeDrive URI routes are declared
  independently.

Android API references: [Storage Access Framework](https://developer.android.com/guide/topics/providers/document-provider),
[background data transfer](https://developer.android.com/develop/background-work/background-tasks/data-transfer-options),
and [built-in Kotlin](https://developer.android.com/build/migrate-to-built-in-kotlin).

## Source layout

```text
app/src/main/java/uk/inoku/lifedrive/
  core/       identity, crypto, Hprose, routing, drive operations, app state, network drives
  platform/   backup workers, system document provider, export and search
  ui/         tabs, pairing, files, previews, scanner, settings and sharing
  ui/theme/   Material 3 color scheme, type scale and shapes mapped from the iOS system palette
```

All changes are confined to this Android project. The iOS application, LifeDrive
server version, installer release metadata and hosted demo are not modified.

## Resumable downloads from all locations (2026-10-23)

Download actions in Files, Synced and network-drive browsers/viewers use the same
background queue. The download banner opens per-file progress and Pause, Resume
and Cancel. Starting the same unfinished download again resumes that job. Ordinary
files use version-bound ranges; network files keep their listed SMB version.
MediaStore files are published only after all bytes are durable. Failure messages
stay until acknowledged, while the unfinished job remains available for Resume or
Cancel. No automated tests or live interruption/cancellation exercises were run.

## Share & receive tab and download activity (2026-10-23)

Share & receive is a main bottom-navigation tab between Synced and Settings.
Settings no longer links to it. Its Downloads section is hidden when no unfinished
downloads remain; completed downloads are not listed. It shows each unfinished file's state,
percentage and transferred bytes, with Pause, Resume and Cancel controls.
Incoming approvals, request links and shared links remain on the same page.
The progress banner on other tabs opens Share & receive; download errors still
require acknowledgement wherever the user is in the app.

## iOS parity: background copies and quiet progress (2026-10-23)

Copy and Copy to Files run in a serialized WorkManager queue after the picker
closes, without the app-wide busy state. Network bytes stay on the node. Ongoing
copies and downloads appear on Share & receive, with no floating progress banner.
Completion produces a filename/destination notice in the app and an Android
notification. Copy and download errors remain until explicitly acknowledged.
Completed activity is hidden from that page. Android's required background-service
notification remains separate from the in-app UI.

Background copy and download error alerts require an explicit OK tap. Back and
outside taps do not dismiss these transfer alerts. General app and viewer error
alerts keep their existing dismissal behavior; completion notices disappear
automatically.

DNG is recognized independently of a generic node MIME type. Image thumbnails
reuse complete local originals, embedded RAW previews and the image decoded by
the full-screen viewer, including after an earlier node-thumbnail failure.

## Download saves to the device (2026-10-23)

Files, Synced and network-drive file menus, including full-screen viewers, offer
one Download action. It saves every file type to the device's Downloads/LifeDrive
folder, including images and videos. The destination is persisted with the background
job and preserved across pause/resume and process restarts. Progress remains on
Share & receive, with a completion notice and errors that require OK. Android
publishes the destination only after all bytes are durable and handles name
collisions without replacing existing files. Existing queued jobs keep their
original destination. New downloads always use Downloads/LifeDrive.

After a copy or download is accepted by the background queue, a short message
says it is running in the background and points to Share & receive for progress.
Resuming a download shows the same message. It appears above full-screen media
viewers as an Android toast and on other pages as the existing snackbar, with no
spinner or blocking dialog. Enqueue failures do not show a start notice;
completion notices and manually acknowledged transfer errors remain unchanged.
