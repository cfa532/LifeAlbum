# LifeDrive for iOS

The App Store brand is **LePan**. See [store naming and setup](../../docs/LEPAN_STORE_SETUP.md)
for the exact English and Chinese listing names and shared release configuration.

The phone client, and the sibling of `apps/inoku-web-demo`. It browses and manages
the user's drive, keeps its independent device key in Keychain, and approves
browser pairing by scanning a QR code. Household browsers use their own temporary
keys and HTTP-compatible signing libraries; they do not receive the phone's key.
Household files with IPFS CIDs can be shared through `lepan.org`; recipients pin
them on their paired node and then use the existing Files menu to download to
iPhone. Token-controlled public sharing and anonymous delivery remain legacy-mode
features. See [shared links](../../docs/LIFEDRIVE_SHARED_LINKS.md).

See [current implementation and staging status](../../docs/LIFEDRIVE_STATUS.md)
for deployment and verification boundaries, and [browser pairing](../../docs/LIFEDRIVE_QR_LOGIN.md)
for the household browser flow. The Synced browser build from `05c0a73` is
installed in the paired iPhone 17 simulator; see its
[verification record](../../docs/LIFEDRIVE_SYNC_BROWSER_SIMULATOR_2026-09-10.md).

## Media browsing

Files, backups, network drives and shared links show cached or node-generated
previews in lists and grids. An unavailable preview leaves the file icon;
browsing never downloads an original to generate a cover. Copies already on the
phone and Photos-library thumbnails may still supply covers without a network
download. Opening a file starts its original download or media stream.
Neighboring gallery pages may warm previews or reuse existing local originals,
but do not download unopened files.

Full-screen photos keep their preview visible with a bottom progress bar while
the original downloads. The indicator changes to “Rendering…” during decoding
and disappears when the image is ready. Streaming media uses an activity bar
while preparing or buffering. Closing the viewer or a failure ends the indicator.

### MKV, WebM, AVI, WMV and FLV playback

Debug and Release builds use MobileVLCKit for these formats. Files, network
drives and shared links use LePan's existing authenticated range readers and
disk cache. Chat archives play the cached original attachment.

A WMV, AVI or FLV video in Files also has Convert to MP4 in its actions: the
node's FFmpeg saves an MP4 beside the original (`video.convert`,
`apps/lifedrive-identity/video_convert.go`), for browsers and other players.
The app only places the order. A refusal is shown at once; a conversion that
fails later is kept by the node (`video.convert_failures`) and shown with the
next refresh until it is dismissed (`video.convert_dismiss`).
Network drives are read-only, so their videos only play.

To verify playback on an iPhone, open a large sample from a Leither node,
scrub into a section that hasn't played yet, then reopen and replay a cached
section. Play the entire sample before checking offline replay.

## Chat opening and refresh

Chats first show a separately encrypted opening snapshot of up to 30 messages
around the saved reading position. The remaining cached history restores in the
background. Without that snapshot, the reader resolves the newest month using
the existing chat summary, decodes only its last 30 messages for the first screen,
then decodes the rest at utility priority. Metadata and avatar revalidation follow
the opening screen; earlier months still load on demand.

Refresh compares each month's content ID and reuses unchanged parsed messages.
Bulk filtering, array comparisons, and row-height invalidation run off the main
thread. The UIKit table uses a small revision key to decide whether to reload and
preserves the visible message while background history arrives. Message IDs stay
the same between the opening slice, full month, and search results.

Opening snapshots never replace complete history. Cache decoding and encryption
run outside the cache-file actor so a large history operation cannot hold up a
small opening read. Account/key/cache-reset fences and write revisions discard
cancelled or outdated results; older full-history caches remain readable.

A first uncached open still downloads and authenticates the entire encrypted
month. Smaller downloads require separately encrypted pages from the backup
writer. This source change does not modify the already submitted App Store build.
The signed Debug device build and static diff checks passed on November 20, 2026;
no tests were run.

## Pairing defaults

Setup, including after forgetting a device, prefills the user name with English
**Owner** in every interface language and the device name with the detected
iPhone model (for example, **iPhone 13**). Unknown models and iPads fall back to
the device type. Both are editable.
When the invitation creates another user (a household invitation) and the user
name was left as the prefilled **Owner**, the node receives **user** plus three
random digits (for example, **user482**) instead, so the new user is not a second
Owner. Android does the same.
A nonblank user name is required for scanning, importing or pasting an identity;
a blank device name uses the same detected default.

The pairing-default update was installed in place on **cPhone (iPhone 13)** on
2026-10-13 as signed Release **0.7.26 (83)**, using a build-number override.
The app and all three extensions passed signature verification and share build
83; device inventory confirmed the installed app. No tests or live pairing
checks were run.

The model-detection and English-default correction was installed on cPhone the
same day as signed Release **0.7.26 (84)**. Its reported hardware identifier is
`iPhone14,5`, mapped to **iPhone 13**. The app and all three extensions passed
signature verification; device inventory confirmed build 84. No tests or live
pairing checks were run.

## Startup login recovery

Household reads, including opening the drive, retry once after two seconds when
the account service returns `Leither user login failed`. The retry signs a new
request nonce and respects cancellation. Writes, enrollment and other errors
are not retried by this policy, and a repeated login failure still reaches the
caller. The node remains reachable; this response is not an offline condition.
This helps with older nodes while the per-user session-renewal fix in the
identity service is rolled out. Both changes require their respective updated
app/service builds. Startup recovery behavior still needs observation on a
physical iPhone.

LePan **0.7.26 (82)** was installed in place over build 80 on **cPhone (iPhone
13)** on 2026-10-10. The signed Release build, all three embedded extensions,
signature verification and device inventory passed. Build 82 uses a
`CURRENT_PROJECT_VERSION=82` build override. Compared with the recorded source
hashes for submitted build 81, the only iOS code change is the household-login
retry. Apple's build 81 submission was not changed. No tests were run.

## Files

Submitting files leaves the Files browser unchanged until saved files arrive.
iOS provides the upload progress display; neither grid nor list adds an upload
queue, status text, progress bar, Cancel button or submission toast. Existing
files and the normal empty-folder state remain visible while uploads run.

On iOS 26 or later, selecting Files uploads (including newly imported shares)
requests Apple's `BGContinuedProcessingTask`. Once granted, the complete
chunk-and-finalize loop continues when the screen locks or another app opens.
Files and backups use independent instances of `ContinuedTransferExecution`
and distinct permitted identifier prefixes.
The system progress display advances with node-confirmed bytes and reserves
the final portion for saving the file. Staged files and queue metadata use
protection until first device unlock so locking does not block later chunks.

System Stop or expiration pauses the Files queue, keeps its checkpoints and
persists that pause across reopening. The Files overflow menu has no upload
Cancel or Resume actions. Routine foreground visits never request new system
jobs.
The app shows no successful-upload or successful-cancellation toast; confirmed
files appear in the browser and failures retain their error messages.
Older iOS versions or a refused grant keep the foreground/resume behavior.
Force-quitting stops this worker; it cannot upload indefinitely after the app
process ends, and expired server handles restart from zero. This uses continued
processing for the existing authenticated chunk protocol, not the backup-only
background URLSession transport, and requires no node API change.

Physical-device verification of granting, screen lock, system Stop and resume
is still required; a successful compilation alone does not verify iOS scheduling.
See [Apple's continued-processing documentation](https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtask).

The signed Release build **0.7.26 (75)** was installed in place on **cPhone
(iPhone 13)** on 2026-10-09. Device inventory confirmed build 75 after installation;
the simulator/device builds and signature verification passed. Build 75 was set
with a `CURRENT_PROJECT_VERSION=75` build override. No tests or live background
uploads were run; the physical-device scheduling checks above remain pending.

Build **0.7.26 (76)** was subsequently installed and confirmed on cPhone on
2026-10-09, using the same build override. That build showed **Sending** instead
of an in-app progress bar; the system background progress display remains.
The signed device build and signature verification passed; no tests were run.

Build **0.7.26 (77)** was installed and confirmed on cPhone on 2026-10-09.
It removes the remaining in-app upload rows, status messages and submission
toast, leaving progress to iOS. Recovery for paused/stopped uploads is available
only in the Files overflow menu. The signed device build, signature verification
and static checks passed; no tests or live upload checks were run.

Build **0.7.26 (78)** was installed and confirmed on cPhone on 2026-10-09.
It adds **Cancel uploads** to the Files menu and keeps successful cancellation
silent. The device build and signature verification passed. No tests or live
cancellation checks were run.

Build **0.7.26 (79)** removes the Cancel and Resume upload actions from the Files
overflow menu. The signed device build passed and installation on cPhone
succeeded on 2026-10-09. No tests or live upload checks were run.

Build **0.7.26 (80)** was installed and confirmed on cPhone on 2026-10-09.
It renames the Files corner-menu action to **New Shared Drive**, with translations
in all four languages. The device build and signature verification passed;
no tests were run.

### Network drives (iOS first)

Network drives are read-only connections made by the node, so browsing, previews,
streaming and downloads use the same authenticated household requests on Wi-Fi
and mobile data. The phone never connects to the SMB server directly. The node
must be reachable from the phone and able to reach the share on its own LAN;
this does not add a relay or make a node behind an unreachable NAT accessible.
Network changes discard saved routes and obsolete discovery results. LAN probes
get a 250 ms head start before public addresses race independently, with node-ID
checks on every candidate. A failed household transport retires only its failed
address before the existing single read-only retry. Share enumeration also uses
that retry; connection changes and other writes are not replayed automatically.
The signed update, LePan **0.7.26 (74)**, was installed in place on cPhone
(iPhone 13) on 2026-10-06. The user confirmed remote shared-drive access over
**5G mobile data**. Simulator/device builds, signature verification and static
checks passed; no automated tests were run. Uninterrupted Wi-Fi/mobile handoff
during an active transfer and throughput remain unverified. See the
[remote shared-drive design and verification](../../docs/LIFEDRIVE_REACHING_A_NODE.md#remote-shared-drives-through-the-node-ios-2026-10-06).

In Files, the corner menu has **Add Shared Drive** immediately below **New folder**.
It opens a sheet that automatically searches the node's LAN for reachable SMB
servers. A server shortcut fills the address and immediately finds shares using
the current sign-in option when credentials are ready. A single share is selected
automatically and shown under the server shortcut; multiple shares open a chooser
that selects a folder without saving until Connect is tapped. After choosing Guest
or entering registered-user credentials,
**Find shared folders** offers share-name shortcuts. Manual server and share
entry remains available when discovery or enumeration is unavailable. Guest is the
default sign-in option. Connect is available after selecting a server (and entering
a username for registered-user access). With no share name, Connect finds shares,
connects to a single result, or asks the user to choose among multiple results.
Discovered shares appear as selectable options. The labeled Alias field controls
the display name in Files; manual share entry is behind its own toggle.
Connect reuses already discovered shares. Connection progress stays in the toolbar,
and failures appear in an alert as well as inline. A server advertising a share
does not guarantee that Guest can open it; share-level permissions still apply.
A native device with device-management permission can save a connection with
a label, LAN hostname/IP, share name, and either Guest access or a username,
password and optional domain. Guest connections do not send or store account credentials.
Connections are checked before saving. Touch and hold a connection in the Files
home grid/list or network-drive list for Rename and Delete Connection. Rename
updates only its stored alias and preserves the connection order and credentials;
deletion removes the link after confirmation and never changes the shared files.
Both operations require a native device manager. Linked drives appear first in the Files
home grid and list, newest connection first, before ordinary folders and files.
Open a linked drive to browse folders. The page title always shows the connection
alias. A pinned, left-aligned path below the navigation bar shows a tappable `/`
for the share root, followed by each folder segment; the alias is not repeated.
Tap any segment to jump there. Long paths scroll horizontally. The top-left Back
button moves up one folder and returns to Files from the share root. At the root, the entire path bar is hidden. Network drives use the same
adaptive foreground, background and accent colors as Files and synced folders. There is no path,
Back, or SMB information row in the contents. The browser uses Files' plain list
and adaptive grid dimensions and shares its grid/list preference. The corner menu
provides Name, Date, Size, Type, layout, and Refresh; choosing the active sort again
reverses its direction. Ordering is saved per account, connection, and folder,
with folders first. Date uses the SMB modification timestamp from the entry version.
Successful connection and directory listings are cached per account, node, share,
and path. Opening a cached folder paints that snapshot before revalidating it;
refreshes never clear its contents or disable navigation. Unchanged results do
not replace the listing, and stable row identities retain scroll position. Refresh
on entry, app foregrounding, or explicit Refresh runs independently of file opens.
A request token prevents late responses from overwriting a different folder.
Offline refresh failures retain saved contents; removal/revocation clears affected
metadata. Disconnecting, forgetting an account, and resetting it invalidate the
cache. Metadata survives relaunch in protected Caches storage, bounded to 128
snapshots / 32 MiB on disk and 24 folders / 40,000 entries in memory. Empty folders
are cache hits too. Media bytes still require their normal authorized reads.

Rows show image/video previews using the same cover rendering as Files.
Folders and unsupported items retain their file-type icons. Image and video
covers use the same batched node thumbnail request (`NodeThumbnail`). The node
creates and caches the 320-pixel derivative from bounded source reads, including
embedded RAW previews. No original is downloaded to the phone for a list or grid
cover, even when the node cannot generate one.

Network media uses the same fullscreen gallery, native pager, photo zoom view,
video controls, auto-hiding file information, long-press actions, and swipe-down
dismissal as Files. It snapshots the current folder's sort order and returns to
the last viewed item on dismissal. Only the active network page reads or plays;
leaving a page cancels its work and discards buffered ranges. Network gallery
actions offer Download without exposing personal-file mutations on the share.

Photos open immediately with a cached cover and ImageIO decoding as each read arrives.
A read carries as much as the node announces (`max_read`, 4 MiB by default; 512 KiB until it
has), so a 7 MB photo is two trips, not fifteen: every request passes through the node's
interpreter one at a time, which makes the number of requests the cost, not their size. Native-format video/audio uses AVFoundation's range
loader, with seeking and at most 8 MiB of in-memory source chunks. File versions
and account scope are checked on every range. MKV/WebM/AVI conversion is deferred;
opening these formats explains the limitation instead of downloading the file.
Documents still use Quick Look; hold a file and choose Download to obtain an
original copy. Downloads show progress and can be cancelled. Disconnecting a drive
removes its saved connection without changing the original files.

This first implementation is read-only and requires the updated household
identity service from the same checkout. The node connects to SMB on private
LAN addresses, port 445; it must be able to reach the share even if the phone
is elsewhere. Passwords are encrypted in the node's private state and never
returned to clients or published in a MiMei. SMB 2/3 message signing is required for registered users. Explicit Guest access
allows unsigned sessions because SMB guest sessions cannot be signed; the server
must permit guest access without requiring signing. Account connections never
fall back to Guest. SMB 1 and anonymous null sessions are not supported. Symbolic links are excluded.
Dot-prefixed files and folders are hidden from listings. The limit is 32 links per
person and 10,000 entries per folder. The compiled service carries a scoped SMB
client patch for unsigned interim STATUS_PENDING replies; final replies retain
their normal signature checks (see third_party/go-smb2/LIFEDRIVE_PATCH.md).

Discovery runs in the compiled service, not on the phone. It probes SMB port
445 on directly attached private IPv4 broadcast LANs, at most the node's local
/24 on each interface and 1,024 addresses overall. It excludes point-to-point,
loopback and common container interfaces, uses 32 workers and a 12-second
deadline, and caches results for 15 seconds. A reachable port is a candidate,
not proof that the user's credentials can open its shares. Discovery sends no
credentials; share enumeration uses the supplied credentials only for that
request, excludes hidden/admin shares, and returns at most 256 names. Both
operations require a native device manager and recheck access after network I/O.
IPv6-only and other routed servers can be entered manually. These discovery
operations require the matching updated node service; older nodes retain manual
connection support.

The node API permits the same user's paired browsers to browse and read linked
drives. Android has the same module (see its README); the web interface is deferred. Compiling the app does
not deploy the companion service. Live share browsing and reads were verified on minipc.

### Personal files

Folder creation, rename, move, copy and deletion update the listing immediately.
Pending items show progress and cannot start conflicting operations. Subtree
paths update with a renamed or moved folder. A rejected operation restores only
its own changes; stale refreshes cannot erase pending edits. Copy shows success
feedback because its destination may be off screen. Rename, move and deletion
are silent on success. Failures remain visible. Folder context menus omit Open;
tapping a folder still opens it.

The file context menu includes **Download** in both grid and list views, for
household and legacy users. Photos and videos save directly to Photos using
add-only permission; other files open the system Files save dialog. There is no
destination chooser. Downloads show progress and can be cancelled before Photos
starts committing the save. Success appears only after Photos or Files confirms
it, and failures stay visible with a retry action. Exports preserve filenames and
use a separate temporary copy so preview-cache eviction cannot delete a large
video during saving. Folder downloads are not offered. The Download feature build
was installed in the paired iPhone 17 simulator. On 2026-09-09, its Photos library confirmed that LifeDrive
imported `4041_raw.mov` (11,077,253 bytes) through Download. Photo and regular-file
saves, cancellation and denial paths still need end-to-end verification; no
physical-iPhone validation has been performed.

Search is the first item in the dropdown menu and opens a compact centered popup
with a keyword field, a checkbox, and Cancel / Search buttons, without helper
text or a heading. The input placeholder is "Keywords". Its "Search file contents" checkbox defaults to
off and persists across folders and app launches, even when the dialog is
cancelled. A submitted search snapshots that preference; changing the checkbox
does not change existing results until Search is pressed.

Search includes the current folder and all subfolders, including unopened ones.
Names always match; optional content matching reads complete UTF-8 / BOM-marked
UTF-16 text files (including Markdown, CSV, JSON, logs, and source files) and
PDFs with selectable text, up to 20 MiB per file. It does not perform OCR or
extract Office documents. Uncached documents are downloaded through the existing
file cache, one at a time, and extraction runs away from the UI actor. Progress
and skipped documents are shown; unavailable, oversized, locked, image-only,
and undecodable documents are not silently treated as confirmed misses.

Matches ignore case and accents, retain the selected sort order, and show each
file's relative folder in both grid and list views. Clearing search restores
the current folder and cancels content searching. Changing the search, listing,
or paired identity also cancels stale work. The result summary appears only
while a search is active; there is no permanent search field.
New folder is in the same menu section as Trash; pull down to refresh.

Photo and video covers identify media by MIME type and filename. The client
prefers local originals and Photos-library thumbnails (without iCloud downloads).
Backup snapshots are hard-linked into a temporary, bounded eight-item queue;
one utility-priority decoder generates previews alongside uploads. The uploader
does not wait for decoding. The link is removed after decoding and abandoned
links are cleaned on launch. Only the small JPEG preview is retained. Manual
uploads and previously downloaded files can also supply local previews.

While browsing, the current sorted/search window may warm up to eight nearby
media previews after a 300 ms scroll debounce. Leaving the screen, changing the
window or account, and app backgrounding cancel speculative work. Speculative
previews wait during backup. iOS 18+ uses actual scroll visibility rather than
treating every materialized lazy row as visible.

Remote image and video covers request only the node's small derivative through
`thumbnails` / `video_poster`. Pending results retry after the node's requested
delay; unavailable or failed results retain an icon. There is no remote-range or
whole-original fallback for covers. Existing local files may supply a derivative
without a network download. Full originals are fetched or streamed only after
the user opens the file; adjacent gallery pages do not start original downloads.
The v3 cache namespace still excludes earlier incomplete ImageIO derivatives.

September 12 simulator validation covered 21 media checks, eight comparisons
against complete images, preview requests with the backup flag active, malformed
EXIF inputs, and temporary-file cleanup. See the
[verification record](../../docs/LIFEDRIVE_PREVIEW_FIX_2026-09-12.md).
Cover work never deletes Photos-library originals, selected source files or
explicitly downloaded files.

## Direct media reads

Native previews, full-image downloads, video playback and File Provider reads
use the listed immutable CID at the node's `/ipfs/` gateway. These reads no longer
request file tickets or relay bytes through `household_file`. Accepted uploads
without a CID and non-Leither connections retain signed reads. Listings, writes
and shared-link management keep their existing authorization.

The video loader uses the listed size and media type for CID files instead of
probing the node again before playback. Node discovery is throttled to once a
minute while a saved route exists. A photo original downloaded for a cover is
retained in the bounded file cache so opening it can use the same bytes.

## Node-first backup ingestion

Backup uploads request `node_staging=1`. Updated household nodes durably write
chunks into private local storage and acknowledge completion after both the
whole file and its receipt are saved. A restart-safe node worker imports accepted
files into IPFS and commits them to the backup container without phone polling.
Accepted files appear in backup listings and can be read while conversion is
pending. The node keeps ingress originals until the committed copy is verified.
Backup sync requires a node advertising this ingestion capability; it does not
fall back to waiting for IPFS on older nodes.

The transfer path starts with up to 4 MiB per request, adapts to the connection,
and accepts the file in the final chunk response. Folder creation is deferred
to the node; accepted-file receipts establish browsable parent folders in the
meantime. Photos computes its existing content digest during export, avoiding a
second full-file read before upload. Background completion skips broad metadata
refreshes. The node waits for 15 seconds without ingress before new conversion
work, and yields between import chunks if transfers resume.

Background failures retain diagnostic state and resume checkpoints, but visible
status stays neutral. A user-initiated iOS grant ends after one pass, including a
partial or failed pass, so an unavailable node or unreadable item cannot keep the
app awake by rescanning every minute. The scheduled worker supplies a later retry.
An interrupted worker also releases its granted background session when it can
no longer run, including loss of the permitted network. Photos notifications
signal a read of the persistent change journal; they do not fetch the whole
library. Both the main app and Photos extension share a protected, durable queue
scoped to the account/device and content generation. Photos' change token and
inserted/updated asset IDs are saved atomically before uploads. An asset leaves
the queue only after all its resources have receipts, with per-change markers
preventing an old completion from erasing a newer edit. Deleted/inaccessible
assets leave the local queue without deleting existing node backups.

Build 45 replaces routine library scans with this queue. A single baseline
inventory seeds existing receipts; an expired/unavailable change history,
invalid index, or authorization transition rebuilds it. Other read errors retain
the saved state and fail the check. The extension and main app fetch only queued
IDs thereafter. Empty-queue checks make no photo-node requests. Files sources
still enumerate provider metadata because arbitrary document providers do not
supply Photos' persistent journal.
Signed Release 0.7.26 (45) was installed in place on cPhone on September 30,
and device inventory confirmed build 45. The phone was locked, so launching
the app and observing index initialization were not possible. Release compilation
and signature verification passed; no tests or overnight measurements were run.

Sync no longer lists the backup tree, even for Sync now. A small capability
request precedes real work, and only a pending file's deterministic target is
looked up through the node's existing catalog index to recover lost receipts.
Confirmed receipts update the browser individually. Pull-to-refresh is a separate
user-requested listing. A node reset changes the content generation and rebuilds
the local index; otherwise, routine sync does not repair unrelated remote
renames or deletions by inspecting every saved backup.

Idle startup does not refresh Photos
registration or probe node reachability, and a background connection recovery
does not refresh unrelated UI metadata. Scheduled checks have a 45-second idle
budget, including startup, until pending work is detected. Failed checks wait
six hours instead of retrying every thirty minutes; transfer delivery and user
actions can still request an earlier check. Build 44 includes these changes.
Signed Release 0.7.26 (44) was installed in place on cPhone on September 30;
device inventory confirmed the version. Launch was blocked by the locked phone.
No tests or overnight battery measurements were run for this revision.
Ending a session with saved progress uses a normal system-task completion and a
“LifeDrive progress saved” title; it does not mark unfinished source items backed
up. iOS can still suspend execution or the user can force-quit the app.

These changes have build/static validation only; live node and physical-iPhone
behavior have not been verified for this revision.

## Files and backups are separate

Files is regular user storage, including any photos uploaded manually. Device
backups are shown only in Synced → Photos or iOS Files → device. Ordinary Files
browsing, recursive search, destination pickers and its system Files provider
exclude backup trees. Backup browsing and search remain within the selected
archive, with separate Backup Trash. Copy to Files explicitly exports a backup
copy into regular storage. Upload/import controls appear only in regular Files.

Ordinary Files and backups now use distinct private MiMei containers on the
node. Paths are local to their container; the backup label iOS Files keeps its
`Files/` directory and `files` source identity. Source consent and folder
bookmarks remain, while completion receipts from the former shared container
are cleared once. No contents are migrated. Uploads, previews, downloads and
media caches retain storage-area identity, so equal paths cannot select a file
from the other container. The Files extension always uses ordinary storage.
The node must support `storage_areas=1`; the app refuses incompatible backup
routing rather than silently storing backups in ordinary Files.

## Synced

The bottom navigation is **Files · Synced · Settings**. The middle Synced tab
opens an app list, with Photos and iOS Files always present. Each entry opens its
backup folders across the current user's devices; opening a folder uses the
existing Files browser, including previews, search and Download. Browsing does
not enable sync or request Photos/folder access. A toolbar link opens Auto sync
settings when the user wants to configure copies from this phone.

Tapping **Synced** from another tab opens its current screen. Tapping it again
while already in Synced returns to the main app list, including from nested
backup folders, Backup Trash, or Auto sync settings. This resets navigation
only; cached listings and any running sync stay in place.

While a sync pass is running, the toolbar shows **Stop sync** in both the
backup browser and Auto sync settings. Stopping cancels the current pass and
its background request, preserves upload checkpoints and source settings, and
pauses automatic checks for this session. **Sync now** resumes the saved work.

Entries come from a persistent backup listing scoped to the current account
and node, rather than this phone's consent or local receipts. Reopening Synced
or a source folder, returning to the foreground, and relaunching reuse that
listing without fetching it again. An empty saved listing is also a cache hit.
Pull to refresh requests the node's current listing; sync reads, completed
uploads, and confirmed folder changes update the cache. Resetting the drive or
forgetting the identity clears it. Sync checks individual pending targets before copying; browsing cache entries
do not replace durable upload receipts. The browser recognizes source
folders under `Phone sync <id>` roots plus this phone's saved destination, and
includes older `iOS/Photos` and `iOS/Files` backups. This device appears first;
other device roots retain their folder names because there is no shared device
label registry for these archives. Other existing sibling directories appear automatically as stored archives,
without claiming that their sync adapters are implemented. Empty Photos/Files entries
explain how to begin syncing.

Navigation resets when the sync identity scope changes. The browser uses the
same listing limits as Files; it is not a separate complete archive index.
Manually renamed roots outside the recognized convention can still be browsed
through Files. Simulator verification covered the middle tab, live Photos
backups and photo preview, back navigation, and the empty Files entry. Seven
in-memory discovery checks also passed inside the simulator. Populated Files
and actual multi-device browsing remain unverified; see the
[verification record](../../docs/LIFEDRIVE_SYNC_BROWSER_SIMULATOR_2026-09-10.md).

## Settings

| Section | Rows |
|---|---|
| Navigation | My devices in household mode; Set up users in legacy mode |
| This phone | Device name, Node, LifeDrive |
| Auto sync | Photo and video consent, selected folders, Wi-Fi policy, progress and destination |
| Files integration | Household-only, opt-in LifeDrive location in the system Files picker |
| Storage | Username, Used when available, Limit |
| Local identity | Forget this identity, with confirmation |

Device name, Username and Limit open Save/Cancel sheets. The quota editor permits
direct numeric entry and −/+ adjustments. Saving a quota that needs activation
shows a six-second restart toast and retains the instruction in the footer.
Used is the entire Leither repository, including other applications.

Device name is the device's label, not its signing key or user identity. Renames
update optimistically, save to the node and local metadata, and synchronize with
My devices. Ordinary enrolled devices may rename themselves; other-device
management requires manager permission. Legacy labels are local metadata only.
Profile and About are absent from Settings. Username edits preserve existing
biography data. Historical and later UI checks are distinguished in the
[Settings verification record](../../docs/LIFEDRIVE_IOS_SETTINGS_VERIFICATION_2026-09-09.md).

## Automatic copies to the node

For multiple users and devices, and future social-app adapter integration rules, see
the [shared sync contract](../../docs/LIFEDRIVE_SYNC_COMPATIBILITY.md). The node
hosts a separate private drive per user. That user's devices can browse all
copies in the drive, but each device independently opts in and owns its sync
destination and receipts. New destinations derive from enrollment identity;
existing destinations remain unchanged. Device renames do not move backups.
Settings identifies the current user, device and destination. Changing accounts
drains previous work and invalidates open consent and picker results.

Settings → Auto sync offers separate, initially disabled switches for photos,
selected folders. Each requires **Agree and enable**, with the destination node,
scope and metadata disclosure shown before enabling. Photo sync also requires
iOS Photo Library access; limited access syncs only the allowed assets. Merely
granting system permission or choosing a folder does not enable a disabled sync
source. Folder selection uses the system picker and saved security-scoped
bookmarks. Removing a folder stops future work for that source.

The app checks on returning to the foreground and every minute while open. Wi-Fi
without Low Data Mode is required by default; the user can allow cellular data.
A user-started background grant can continue a pass after leaving the foreground.
Disabling a source, losing the permitted network, or forgetting the identity
cancels current client work, including Photo Library downloads and chunked
uploads. Files already accepted by the node can finish processing independently. Manual drive changes drain
auto sync first, so the automatic worker does not race a user's tree mutations.

New copies go into separate `Phone sync <id>/Photos` and
`Phone sync <id>/Files` directories in the user's private drive. Photos and
Files are implemented sources; `LINE` and other social-app
directories under that same device root appear in Synced when present but
have no adapter yet. Each source requires its own consent and saved progress.
Existing receipts and old backup locations, including earlier `iOS/Photos` and
`iOS/Files` copies, remain valid; upgrading does not move or duplicate them.
Settings and consent show the source-specific destination and explain when
earlier copies remain under `iOS`.
Photo originals include video and Live Photo components; Photos adjustments are
not exported as rendered edits. Selected folders retain their subfolder layout;
hidden files, packages and symbolic links are skipped. Provider reads are
coordinated and staged, and files are hashed in bounded chunks away from the UI.
Content-derived filenames preserve the original stem and extension and save
changed files as separate versions. Originals and old node copies are never
deleted by sync. Renames produce another copy; this is a one-way backup, not a
two-way mirror.

Consent, folder bookmarks, successful-copy receipts and destination are scoped
to the node, application, user, drive and device identity. Forgetting the identity
removes that state. Receipts are saved only after a confirmed upload or a matching
deterministic destination, allowing a retry after a lost completion response.
Pending targets missing on the node are uploaded. Photos and Files each show their own
progress, errors and last completed scan. Their separate handlers share the
transfer worker; a Photos failure does not suppress Files, and a failed folder
does not suppress other selected folders. Foreground checks repeat every fifteen
minutes; scheduled failures wait six hours unless a user/transfer event requests
an earlier opportunity.
An enabled Files source without a folder selection is shown as awaiting
selection and is never marked as having completed a scan.
Auto sync does not depend on whole-drive listing limits. Source-specific
consent fields added later require explicit decoding defaults; the preferences
decoder preserves existing settings when optional fields are absent.

The WeChat-specific source was removed after device verification showed that
its external-storage backup flow requires physically connected storage and
rejects LifeDrive folders, including the root. See the
[discovery record](../../docs/LIFEDRIVE_WECHAT_SYNC.md). Files manually exported
by any app can still use ordinary selected-folder sync.

`Core/SyncSource.swift` defines stable source identifiers, directory names,
receipt prefixes and UI state for implemented integrations. `sourceLastCompleted`
adds independent scan timestamps to the existing scoped preferences. Upgrades
retain the original consent fields, bookmarks, receipt keys and stored paths;
the old global completion time is not copied into either source's timestamp.
An older app can still read these preferences, but its encoder can discard the
new scan timestamps. Progress and error messages are session state and reset
when the active identity changes or the app relaunches; receipts and completion
times persist. Future social adapters must add their own consent and discovery
handler using the same source and transfer contract; they are not implemented
by this change.

Validation: the iOS simulator target compiles. No tests or live photo/file uploads
were run. Device verification is still needed for limited Photos selection,
iCloud and third-party folder providers, interrupted transfers and network
changes. APIs follow Apple's [directory access](https://developer.apple.com/documentation/uikit/providing-access-to-directories)
and [cancellable photo-resource requests](https://developer.apple.com/documentation/photos/phassetresourcemanager/canceldatarequest(_:)).

## System Files integration

The development build embeds a replicated File Provider extension. For a
household identity, open **Settings → Files integration → Show LifeDrive in
Apple Files**, then enable LifeDrive in the Files app's Browse → ⋯ → Edit list.
The location supports browsing the personal drive, opening/downloading files,
and saving new files and folders with their original names. This opt-in is
independent of Auto sync and its Wi-Fi policy; transfers from Files can use
cellular data. Auto sync refuses this app's own provider folders as sources
to prevent copying the node back into itself.

The updated household node supports content replacement with a check against
the existing content version. Conflicting remote changes stop the upload.
Rename, move and deletion remain in the LifeDrive app. Files integration
requires the node to advertise this write capability. The installed provider passed
physical-iPhone upload, overwrite and download checks. This general-purpose
Files location does not provide a WeChat backup integration.

The extension reuses the existing transport and upload code. Reads use 1 MiB
ticket-authorized ranges written to disk; uploads use adaptive bounded chunks.
iOS manages local replicas and pending work. Local space is required for
downloads and staged uploads, and an offline node reports a transfer failure.
Complete listings are required; a truncated response is never shown as an
empty or complete drive. Changes are discovered during enumeration or when
the foreground app refreshes; there is no node push subscription.

Routine Files/Finder metadata requests share a complete catalog for five minutes
per domain on each device, including across extension restarts. Concurrent
requests join one fetch. Failed catalog requests back off for 5, 10, 20, then at
most 30 minutes, with the cooldown also retained on disk. Unchanged catalogs
keep their sync anchor. These are demand-driven checks, not a background timer;
changes from other devices appear on the next enumeration after the cache
expires. A catalog fetch can require multiple network requests for pagination
and node discovery.

Foreground app refreshes and provider writes invalidate the shared catalog.
Downloads and writes explicitly check fresh metadata for version/collision
safety; they still respect a failed node's cooldown. The policy applies to all
household nodes, including minipc. Updating the node alone does not
change an installed Apple provider: install the updated app on each device.

On 2026-09-25, signed Release **0.7.25 (41)** and its embedded Files extension
were installed in place on **cPhone (iPhone 13)**. Device inventory confirmed
build 41; the device build and signature verification passed. No tests or live
request-rate measurements were run. No other physical Apple device or installed
Mac copy was detected during this installation.

The opted-in household credential lives in a shared, device-only Keychain
group. Domain identifiers include the node, app, user, drive and device.
Disabling Files or forgetting/replacing the identity revokes extension access
before removing the domain. Existing app-only identity records are preserved.
See [implementation and device handoff](../../docs/LIFEDRIVE_IOS_FILES_PROVIDER.md)
for signing requirements, limitations and remaining checks.

## Receiving shared files

Two system entry points feed one inbox. A share extension (`LifeDriveShare`,
`uk.inoku.lifedrive.share`) puts LifeDrive in the system share sheet for files,
images and videos; choosing it copies what was shared into the app-group
container and shows what was kept. The App Store activation rule accepts up to 100 file, image or movie
attachments. Apps that expose only proprietary, nonconforming type identifiers
may not show the extension; use Open-In for those files. The app also declares one
`CFBundleDocumentTypes` entry — `public.data` at Alternate rank — which puts
LifeDrive in the "Open file in other apps" menu, where picking it opens
LifeDrive directly and saves the file. This plain configuration is
deliberate: an Owner-rank entry over concrete content types was tried to
reach the share sheet's suggestion row and was worse both ways — undeclared
UTI identifiers made LaunchServices drop the registration entirely, and with
Owner rank the system inserted an intermediate page before LifeDrive opened.

Neither entry point touches the network from the extension or the open: the
next time LifeDrive runs — brought back to the front, or launched — the app
stages those files as ordinary queued uploads and sends them through the
existing resumable transfer path. Every received file lands under `Shared` in
the drive. Both the share sheet and Open-In save to `Shared`; iOS does not provide a
public sender identifier to the share extension. The node
creates the folders on first upload. Forgetting the identity drops files still
waiting in the inbox, matching how interrupted manual uploads are treated.

For App Store distribution, the share extension uses only public APIs. iOS
provides no public sender identifier for a share extension, so incoming files
now land directly in `Shared`, just like Open-In. Existing sender subfolders
and queued records remain intact. No undocumented host lookup is performed.

This change has build and bundle validation plus one on-device Open-In pass
(WeChat → LifeDrive → `Shared`), and one simulator share-sheet pass: an app
presenting the system sheet with a JPEG showed LifeDrive in the
app-suggestion row. The share-sheet path on a physical device, per-app
subfolders and the background-to-foreground upload have not been exercised; a
phone that has seen many reinstalls may also need a reboot before its stale
extension index shows the extension.

## Building

```bash
apps/lifedrive-ios/install-mobilevlckit.sh
xcodebuild -project apps/lifedrive-ios/LifeDrive.xcodeproj -scheme LifeDrive \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
```

The setup script verifies the SHA-256 digest of VideoLAN's MobileVLCKit 3.7.3
archive and installs the framework into the ignored `Vendor/` directory. It
also accepts the path to an already downloaded archive. The app embeds the
framework and its upstream license file. Review redistribution requirements for
the framework and its bundled components before App Store distribution.

The Xcode project uses a synchronized
file-system group, so a new file under `LifeDrive/` joins the app target by
existing; `Info.plist` is the one membership exception. `LifeDriveFileProvider/`
and `LifeDriveShare/` are separate embedded extension targets, `Shared/`
belongs to the app and the file provider, and selected existing Core/Models
files plus `Shared/SharedInbox.swift` are explicitly compiled into the
extensions that need them.
Signing entitlements live under `Signing/`.

Keep normal code signing enabled when installing simulator builds. Building with
`CODE_SIGNING_ALLOWED=NO` omits the simulator application-identifier entitlement,
so the app cannot read its existing Keychain pairing and appears unpaired.
Reinstalling a normally signed build restores access; do not erase the simulator
or pair again to resolve this build configuration mistake.

## Why there is no hprose pod

The sibling Tweet app uses the `hprose` CocoaPod. This one does not.

LifeDrive needs a very small part of that library: one `RunMApp` call shape plus
`LoginWithPPT`, `GetVar` and `Logout`. The pod is an Objective-C library built
around a blocking API and deprecated SSL calls, and wrapping it to hide its
threading model is more code than the format itself. `Core/Hprose.swift`
implements hprose 2.0 serialization directly, taken from the reference
implementation this project already ships in the browser (`hprose-html5`,
`src/Writer.js` and `src/Reader.js`), so the two clients agree by construction.

It was verified against live nodes rather than only against itself: a `health`
call encoded by this writer is parsed by Leither, and the reply -- nested maps,
back-references, integers, booleans -- is decoded by this reader.

## How the phone reaches the node

The reverse of the web client's order. A phone has no mixed-content rule and no
secure-origin requirement, so the client resolves and uses direct addresses without a gateway fallback:

1. resolve the node ID through published Leither entry pages and public HTTP `GetVar("", "ips", nodeID)`;
2. race the advertised `host:port` candidates with `GetVar("", "hostid")`, because an
   unreachable address costs a full connect timeout and a node may advertise
   several;
3. keep the working direct address. After a household transport failure, probe
   the public node identity before discarding the route: a reachable node with
   an unresponsive LifeDrive app gets a distinct error. Cancellation and
   application refusals do not discard the route.

`NSAllowsLocalNetworking` is set for the same reason: a household node speaks
plain HTTP and has no certificate for an address that moves.

## Layout

```text
LifeDrive/
  Core/       Hprose codec, HTTP client, node resolution, session,
              device identity and Keychain, QR envelope, the drive API
  Models/     what the entries return
  Screens/    SwiftUI: pairing, files, waiting, sharing, scan, settings
```

`AppModel` is the one `@MainActor` observable; every network call goes through
`DriveClient`, which is an actor. Values cross that boundary, not models.

## Household device management

**Pair a browser** provides a copyable/shareable node-hosted HTTP URL and a scanner for household browser QR requests. **Pair another device** immediately presents the invitation attachment in the system share sheet; AirDrop, compatible messaging apps, and Save to Files are choices. Invitation creation shows progress with cancellation, and the share sheet is driven by the actual attachment to avoid an empty first presentation. **Invite another user** creates a separate user and private drive on the node, with no same-household requirement. The account list is **People on this node**. Recovery export and secret entry have been removed; recovery assistance is directed to the node operator.

The household QR flow requires matching identity-service and MApp support. It
grants the browser an independent, expiring, revocable device identity rather
than a phone passport. See [current acceptance status](../../docs/LIFEDRIVE_STATUS.md#evidence-and-remaining-verification)
for the remaining phone-approval and invitation-sharing checks.

## Backup ordering and dates

Photos sync oldest capture dates first. iOS Files sync oldest modification dates
first across all selected folders, with creation dates as fallback. Undated
items are checked first. Source sections in Auto sync and Synced show the latest
source date confirmed across scans, separate from when the scan completed.
A Live Photo advances the date only after all its original
resources are confirmed. Failed copies do not advance progress. Dates are saved
locally per account/device/source and retained across interrupted scans.
Photos and Files run as independent workers with bounded concurrency, oldest first,
so a long video or unavailable source does not prevent the other from starting.
Saved-copy receipt counts remain visible separately from the current file's
upload percentage. A photo pass consumes queued asset IDs and skips matching
receipts. Files compares source metadata and hashes only new/changed files or
files whose provider supplies no reliable metadata fingerprint.

The backup browser saves the identity of the latest confirmed photo backup
alongside its cached listing. The Photos extension advances that marker only
when it records a new or changed receipt; acknowledging the same receipt again
does not advance it. Browsing compares the marker locally and reuses the list
when unchanged. Older receipts without a marker cause one reconciliation when
browsing. A listing records the marker from before its request, so a concurrent
backup remains detectable afterward. Manual pull-to-refresh bypasses the cache
and is not canceled by the app's foreground/background transition. The sync
worker does not await this listing or extend its background grant for it.
Capture dates determine folders, not this completion marker. Deleting a device
original does not advance the marker or remove its backup.

The foreground app listens for a lightweight notification after the Photos
extension saves a changed receipt. Receipt imports during Sync now also request
a local marker check. A one-second coalescing delay combines events, and an
event arriving during a listing is retained for a later check. Listing requests
already started in foreground may finish after background entry, whether
automatic or manual, for as long as iOS permits. Queued automatic reads and
follow-up requests do not start in background. These reads are separate from
the sync worker and do not retry merely because a read failed. Main-app uploads
still publish rows directly. Identity changes and explicit superseding requests
retain cancellation; scene-phase changes alone do not cancel active listings.

Backup listings must be complete before their marker is saved. A truncated
response preserves the previous rows and marker. Caches written before build 52
remain visible but need one successful complete foreground listing before they
can skip future unchanged-marker checks.

Backups show confirmed upload percentage and byte counts, then a separate final
save stage. On iOS 26 or later, enabling backup, choosing backup folders or
tapping **Sync now** requests a user-initiated `BGContinuedProcessingTask` for
one finite backup pass. Once iOS grants it, the worker continues when the screen
locks or another app opens. The system progress interface receives checked-item
and confirmed-byte progress, including durable receipt on updated nodes. Routine foreground
polling does not create continuous user-visible background jobs. iOS 17 and
later also register a `BGProcessingTask` during app launch to check enabled
sources without waiting for a foreground visit. A successor is requested before
work starts, normally six hours later, with a thirty-minute earliest retry after
an unsuccessful pass. A foreground visit or completed background transfer can
request a check as early as fifteen minutes later. These dates are earliest
opportunities, not promised intervals: iOS controls actual scheduling.

The scheduler restores the paired identity and backup workers without fetching
unrelated UI data. It respects Wi-Fi preferences, reset pauses, source consent,
and a persisted **Stop sync** setting. **Sync now** or explicitly enabling a
source resumes a stopped backup. Scheduled processing ends after one pass or
expiration. Photo-library observers also prompt checks while the app can run;
they do not wake a suspended or terminated app.

For the Leither encrypted transport, backup chunks are staged as encrypted
request files under Application Support and handed to a background `URLSession`.
Already-submitted chunks can finish after normal system termination. The queue
contains no signing keys or unencrypted media, is excluded from device backup,
and uses protection until first device unlock. On reopening, the worker waits
for outstanding writes before reconciling the node's offset and receipts.
Preparing additional originals and submitting additional chunks still requires
a foreground or system-granted execution opportunity. File providers and Photos
may require unlocking before originals can be prepared. The older certificate-
pinned HTTPS transport keeps its existing request path and benefits from
scheduled processing, but does not use the new durable transfer queue.

The matching `lifedrive-identity` service accepts a signed `expires_at` for
`upload_write` into `backups` only, limited to fifteen minutes from issue time,
and retains the replay nonce through that window. All device, generation and
upload ownership checks remain in force. Other operations retain their 90-second
window. Older nodes reject delayed requests after 90 seconds; progress remains
resumable, but the service update is needed for the longer window.

**Auto sync → Backup reminders** offers off, daily, every three days, and weekly.
Reminders are opt-in local notifications and work without a push server. A
successful full check (including no new files) resets the interval; simply
opening the app does not. Stopping sync, disabling every usable source, reset
pause or forgetting the identity cancels reminders. Tapping a reminder for the
current account opens Auto sync. Text deliberately does not assert an unseen
photo count. Notification presentation remains subject to iOS notification
permissions, Focus and notification settings.

**Resumed after App Store approval (2026-09-25):** `LifeDrivePhotos` is now
embedded in the main app, with its separate Keychain access group. This source
change needs a new signed app build; it does not change the already distributed
App Store version. Development-signed 0.7.25 (42) was installed on cPhone on
September 26; its enabled status and a successful `assetsd` upload to MiniPC
were observed. See the [rollout status](../../docs/LIFEDRIVE_PHOTO_UPLOAD_FOLLOWUP.md)
for timestamps and remaining validation.

`LifeDrivePhotos` is an ExtensionKit Photos Background Resource Upload extension
(`com.apple.photos.background-upload`). On iOS 26.5 and later, enabling
photo sync with **Full Access** registers it after the node authenticates the
configured HTTPS origin and a signed HTTPS readiness request succeeds. iOS can
launch this extension after library changes without the containing app running.
This is the new-photo trigger; an immediate or fixed delivery time is not
promised by Apple. Older systems and Limited Access retain the existing paths.
Files do not have an equivalent new-photo trigger and use scheduled processing.

The extension registers original image/video resources (including Live Photo
video components) as `PHAssetResourceUploadJob`s. PhotoKit handles iCloud
original retrieval and uploads outside the app process. Newest assets are
considered first in bounded batches. Queued resources and completed receipts
are shared through a locked app-group store, and only the opted-in photo
extension receives the device signing seed in its own Keychain access group.
Existing foreground receipts seed the extension. Failed jobs obtain fresh
upload permits; successful jobs are acknowledged only after a signed node
receipt confirms durable staging or catalog commit. Interrupted replies are
reconciled before retransmission. Original-content hashes produce the same
filenames as foreground backup so overlapping pipelines do not create duplicate
backup entries. Wi-Fi preferences apply to upload requests and, on iOS 27,
also to PhotoKit's service options.

Each paired node supplies its own HTTPS upload origin over the existing
authenticated connection. Stored configuration includes the node and backup
root alongside account/device scope, consent epoch and content generation.
Discovery is repeated on a new app process and after an hour when background
services are refreshed, allowing a node to change its address. A failed recheck
preserves a matching existing configuration; a changed plan or destination
must pass readiness before it can register new jobs. Pending jobs return
`.processing` so PhotoKit can invoke the extension again to acknowledge receipts.

Photo upload is lazy by design. A new pairing starts with Photos disabled and
does not create DNS or enable the PhotoKit extension. The user must enable Photos
in Auto sync and grant access; only after the paired node confirms its HTTPS
upload endpoint does the app register background photo upload. Any future
managed DNS service should use that paired opt-in as its provisioning trigger,
instead of creating records during node installation.

`BackgroundUploadURLBase` is `https://lepan.org`, the existing app-link website,
used only as PhotoKit's connectivity probe. It receives no photo bytes or device
proofs. `lepan.org` remains available for future deep links; its DNS did not
resolve during the September 25 inspection. Actual `/v1/photo-control` and
`/v1/photo-upload/` requests go directly to the paired node. The
[node setup guide](../lifedrive-identity/README.md#configure-an-owners-node)
provides the validated configuration command. DNS, trusted certificate
provisioning/renewal and port reachability must be in place on each node;
managed DNS and automatic tunnels are not implemented yet.

PhotoKit sends original bytes, so this route uses direct TLS rather than the
existing encrypted RPC envelope. Keep Cloudflare **DNS only** and terminate TLS
on the node to retain a direct phone-to-node path; proxying through Cloudflare
would let it terminate TLS and would impose its upload limits. The upload
listener cannot enroll users or run ordinary drive operations. Capabilities
are device/resource/root/generation/consent scoped and expire after 24 hours.
Revocation and consent are rechecked before and after receiving an upload.
Stopping sync removes local extension authority immediately and attempts node
revocation. Previously registered jobs may finish if the node cannot yet be
reached to revoke their permits; the extension cancels stale jobs on its next
invocation. A content reset or device revocation is enforced on the node.

The Photos endpoint supports complete-body upload. It answers the resumable
upload OPTIONS probe with 501; it does not claim IETF draft resumability, so a
failed large original may require retransmission. The ordinary encrypted chunk
path remains resumable. PhotoKit execution cannot be validated in Simulator;
a physical iPhone with the signed extension, Full Access and a configured HTTPS
node is required. No device execution or automated tests were run for this
change.

References: [Apple background transfers](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/background(withidentifier:)),
[Photos background uploads](https://developer.apple.com/documentation/photokit/uploading-asset-resources-in-the-background),
and [local notifications](https://developer.apple.com/documentation/usernotifications/scheduling-a-notification-locally-from-your-app).

iOS controls scheduling and can expire the task; cancelling the system progress
UI also stops the worker without immediate resubmission of that user-visible
job; a later scheduled check can resume automatic backup. Explicit **Stop sync**
pauses automatic checks until resumed. Force-quitting the main app cancels its
background URLSession transfers until the user reopens it; the separate Photos
extension follows PhotoKit scheduling and must be verified on a physical device. Checkpoints preserve
the node's confirmed offset. The September 11 native-service update retains
unfinished backup uploads for seven days without writes; ordinary Files uploads
retain their 30-minute expiry. Expired or lost staging cannot be recovered.
Source providers may require unlocking before
originals can be prepared. Backup bytes travel directly from the phone to its
node. The seven-day retention requires the matching native-service update.
No additional background GPU entitlement is needed.

Final saving uses short status requests on the matching native service: the
node finalizes the staged upload while the phone polls until publication is
confirmed. Interrupted final-save retries reopen the authorized staging object
and verify its size, avoiding a resend merely because its old handle was closed.
Sync now is available in the top bar of Auto sync and Photos/Files source screens.
Settings reads run independently in a model-owned task; opening the tabs does
not wait for the node's initial access check, even with an empty listing cache.

Small files that fit the node's advertised chunk limit (currently 4 MiB) use one
upload request. Final-save status checks start at 250 ms and back off to two
seconds; the node delays rebuilding the working tree until publication is ready.

## Backup edits and Trash

Backup-folder rename, move, Copy to Files and deletion update immediately, with
per-item rollback on refusal and pending changes preserved over refreshes.
Restore and permanent deletion also update immediately in either Trash area.
Files Trash and Backup Trash share the regular Files grid/list layout, covers,
names and size labels, with original paths and Restore/Delete actions. Both
Trash areas match Android's: tapping a file opens it, Restore returns items to
their original folder at once, Select restores or deletes several, and every
permanent deletion (one item, a selection or Empty Trash) is confirmed and
covers exactly the confirmed snapshot. Trash
previews require the matching native service: they read the actual trashed
object and use its content ID, including if its old filename has been reused.

Backup folders and Backup Trash show photo/video covers generated from local
copies or bounded remote reads. Only generated thumbnails are retained for cover
requests; temporary local links and remote byte buffers are discarded.
Text files retain their type icons and backup search uses filenames only.
Explicitly opened/downloaded files keep their existing cache policy. The complete
backups remain on the node.

### Route refresh and cached node information (2026-09-11)

Node-address requests share discovery, refreshing at most once a minute while
a cached route is available. While it runs, the last known IP is usable
immediately. Discovery retrieves the node's advertised IPs through Leither
`GetVar("", "ips", nodeID)` and validates the returned node identity. LAN
addresses get a 250 ms head start, then public addresses race independently;
each group probes at most four addresses at a time. A successful winner
replaces the cache for subsequent requests; an in-flight upload is not restarted
just because a different address wins. A failed discovery preserves the previous
address until a transport failure or network change retires it. Concurrent callers of the same
resolver share discovery, and cancelling one screen does not cancel that race.

Settings restores saved storage, profile and server-version information; My
devices restores its display rows and, for administrators, member rows. These
metadata snapshots live in the protected caches directory, scoped to the user,
drive and enrolled device. Opening either page refreshes its information without
clearing existing values first. Successful edits update the cache, stale results
from another pairing are ignored, and forgetting the identity removes its cache.
Pending approval codes and credentials are excluded. These caches are display
information only; the node still authorizes every management operation.

### Downloaded content retention (build 74)

Files and network drives retain downloaded originals, previews, and the byte ranges
already fetched during streaming. Reopening reuses those ranges; an incomplete
file is never advertised as a complete download. Cached network content is scoped
to its account, connection, path, version and size. Removing a connection or
forgetting its account discards its network content. Settings → Clear cache also
clears these downloads, while leaving source files, upload snapshots and exports
alone.

Disposable content and network listings share an 8 GB (8,000,000,000-byte) disk
budget. Access renews an entry's timestamp. Entries unused for more than 14 days
expire; exceeding the size budget evicts the least recently accessed entries
first. Maintenance runs on foreground entry, each minute while active, and during
cache writes. Active transfers and players hold leases so cleanup cannot remove
their files; protected content can temporarily exceed the budget until released.

## Background network downloads (2026-10-23)

The network file and media-viewer Download action queues a screen-independent
job. It does not hold the network browser busy or cancel when leaving the page.
Encrypted bounded reads use a separate background URLSession, isolated from
photo and folder backups. Each durable local chunk has a saved checkpoint;
relaunching reattaches to outstanding transfers before continuing from that offset.
The node still verifies the source version and access on each read.

Ongoing downloads appear on Share & receive and can be paused, resumed or
cancelled. No floating download spinner covers other pages. Errors are
retained locally across relaunches and require an explicit OK. Local completion
and failure notifications are posted when notification permission is already granted.
iOS controls background execution and may defer work; a user force-quit requires
reopening the app to resume. No automated tests or live background-download
exercises were run for this change.

## Resumable downloads from all locations (2026-10-23)

Files, synced files and network-drive Download actions share the durable download
manager and its status panel. Pause retains the synchronized local prefix; Resume
continues from the saved offset. Failed reads retain that prefix too. Acknowledging
an error hides its alert without discarding the resumable job; Cancel discards the
partial file. Repeating Download for the same unfinished source resumes its job.
Personal and synced reads check the original content ID; network reads check the
listed source version. Every chunk is durable before its saved offset advances.
Completed originals remain stored locally; completion notices include the filename.
No automated tests or live interruption/cancellation exercises were run.

## Share & receive tab and download activity (2026-10-23)

Share & receive is a main bottom-navigation tab between Synced and Settings.
Settings no longer links to it. Its Downloads section is hidden when no unfinished
downloads remain; completed downloads are not listed. It shows each unfinished file's state,
percentage and transferred bytes, with Pause, Resume and Cancel controls.
Incoming approvals, request links and shared links remain on the same page.
Download progress stays on Share & receive, without a floating spinner; errors still
require acknowledgement wherever the user is in the app.

## Copy to Files and DNG covers (2026-10-23)

Network and backup copies are owned by the app rather than the destination
picker. Confirming Copy closes the picker immediately, keeps browsing usable,
and shows only ongoing copy activity in Share & receive. No floating copy
spinner or banner covers other pages. Network-copy progress comes from the node's confirmed byte offset.
iOS continued processing is requested for the copy queue; system expiration
cancels the active import and reports an interruption. No Leither restart or
publisher operation is involved.

Image recognition checks filename type independently of a generic node MIME
type, including DNG. The full-screen viewer can use ImageIO when UIImage cannot
decode a RAW original; its rendered image is retained as a small cached cover,
with a raster fallback when thumbnail preparation is unavailable. Returning to
the file grid reuses that cover and any already cached original.

## Download saves to the device (2026-10-23)

Files, Synced and network-drive file menus, including full-screen viewers, offer
one Download action that saves to the phone. It uses the background queue,
pause/resume controls, completion notices and manually acknowledged errors.
Photos and videos are imported into iPhone Photos using their original file
resources and filenames. All other types, including audio, are saved in the
LePan Downloads folder in Apple's Files app. Photos add-only permission is
requested from the Download/Resume action before importing media. A denied
permission or unsupported Photos format reports a persistent download error;
saved bytes remain available for retry. Completion notices explicitly say
"Saved [filename] to Photos on this iPhone" or "Saved [filename] to Files on this
iPhone", including when delivered as an iOS notification.
Partial files and queue metadata stay private. Existing filenames are preserved
with a numbered suffix on collision; completed device copies survive queue cleanup.
The app exposes its Documents directory for local access in Files, separately from
the node-backed Files provider. Unfinished downloads from earlier builds use the
same type-based destination when completed. There is no separate private-storage
download action. The short, system-owned Photos import retains its source until
PhotoKit confirms the save, then records completion before removing staging data.

## Continued background downloads (2026-10-23)

Starting or explicitly resuming a download requests the same iOS 26 continued
processing session used for copies. The system's Downloads progress notice uses
the queue's durably saved bytes and the active filename. Download uses this
session, with the existing background URLSession
transport retained underneath. Finishing, pausing or cancelling the last runnable
job ends the session. If iOS expires it or the user stops it from the system UI,
the worker and submitted reads stop, saved offsets remain, and unfinished jobs
wait for an explicit Resume in Share & receive. The interrupted job reports an
error until acknowledged. Routine app lifecycle events do not request a new
system progress session or restart jobs paused this way. Background execution
remains subject to the iOS grant, as it is for copies.
