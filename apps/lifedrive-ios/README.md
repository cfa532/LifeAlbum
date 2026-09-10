# LifeDrive for iOS

The phone client, and the sibling of `apps/inoku-web-demo`. It browses and manages
the user's drive, keeps its independent device key in Keychain, and approves
browser pairing by scanning a QR code. Household browsers use their own temporary
keys and HTTP-compatible signing libraries; they do not receive the phone's key.
Public sharing and anonymous delivery remain legacy-mode features and are not
enabled through the household service.

See [current implementation and staging status](../../docs/LIFEDRIVE_STATUS.md)
for deployment and verification boundaries, and [browser pairing](../../docs/LIFEDRIVE_QR_LOGIN.md)
for the household browser flow. The Synced browser build from `05c0a73` is
installed in the paired iPhone 17 simulator; see its
[verification record](../../docs/LIFEDRIVE_SYNC_BROWSER_SIMULATOR_2026-09-10.md).

## Files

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

Video covers use the node's shared poster cache, with requests tied to visible
rows and backoff for failed jobs. Only a small JPEG reaches the phone; opening or
downloading the video is unnecessary. A complete local video can supply a fallback
on older nodes. Source and local cover caches are scoped to the paired identity.
See the [poster record](../../docs/LIFEDRIVE_VIDEO_POSTERS_2026-09-09.md).

## Synced

The bottom navigation is **Files · Synced · Settings**. The middle Synced tab
opens an app list, with Photos, Files and WeChat always present. Each entry opens its
backup folders across the current user's devices; opening a folder uses the
existing Files browser, including previews, search and Download. Browsing does
not enable sync or request Photos/folder access. A toolbar link opens Auto sync
settings when the user wants to configure copies from this phone.

Entries come from the current private-drive listing, including cached copies
when offline, rather than this phone's consent or local receipts. Pull to
refresh requests the node's current listing. The browser recognizes source
folders under `Phone sync <id>` roots plus this phone's saved destination, and
includes older `iOS/Photos` and `iOS/Files` backups. This device appears first;
other device roots retain their folder names because there is no shared device
label registry for these archives. WeChat is a registered source with its own
entry; further sibling directories such as LINE appear automatically, without
claiming that their sync adapters are implemented. Empty Photos/Files entries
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

Settings → Auto sync offers separate, initially disabled switches for photos and
selected folders. Each requires **Agree and enable**, with the destination node,
scope and metadata disclosure shown before enabling. Photo sync also requires
iOS Photo Library access; limited access syncs only the allowed assets. Merely
granting system permission or choosing a folder does not enable a disabled sync
source. Folder selection uses the system picker and saved security-scoped
bookmarks. Removing a folder stops future work for that source.

The app checks on returning to the foreground and every minute while open. Wi-Fi
without Low Data Mode is required by default; the user can allow cellular data.
There is no background scheduler in this implementation. Leaving the foreground,
disabling a source, losing the permitted network, or forgetting the identity
cancels pending work, including Photo Library downloads and chunked uploads. A
commit already received by the node may still finish. Manual drive changes drain
auto sync first, so the automatic worker does not race a user's tree mutations.

New copies go into separate `Phone sync <id>/Photos` and
`Phone sync <id>/Files` directories in the user's private drive. Photos,
Files and WeChat are implemented sources; `LINE` and other social-app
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
Missing node copies are uploaded again. Photos and Files each show their own
progress, errors and last completed scan. Their separate handlers share the
transfer worker; a Photos failure does not suppress Files, and a failed folder
does not suppress other selected folders. Failures retry after one minute.
An enabled Files source without a folder selection is shown as awaiting
selection and is never marked as having completed a scan.
Auto sync pauses if the node reports a truncated listing: the current whole-drive
scan needs pagination before it can handle libraries beyond the node's listing
limit. It must not mistake an omitted item for a missing backup. Source-specific
consent fields added later require explicit decoding defaults; the preferences
decoder preserves existing settings when optional fields are absent.

WeChat is the first social-app source, implemented in the sync engine with the
[shared contract](../../docs/LIFEDRIVE_SYNC_COMPATIBILITY.md) and the
[WeChat design](../../docs/LIFEDRIVE_WECHAT_SYNC.md). It copies the files
WeChat has downloaded and exposes in the Files app — never messages, voice
notes or conversation structure — into `Phone sync <id>/WeChat/`, preserving
WeChat's folder and file names. Receipts are per origin path; a per-pass
digest index reuses a confirmed node copy server-side through `object_copy`
when identical bytes appear at a new origin, so re-links and duplicate
attachments across chats keep separate entries without re-transfer. Size and
modification date skip unchanged files for at most seven days, after which
content is hashed again; a successful pass says whether it verified content
or only matched stats. Its Settings toggle and folder picker are not wired
in this build — the engine exposes `setWechat`, `setWechatFolder` and
`removeWechatFolder` — and the Synced tab lists WeChat archives from any of
the user's devices regardless of this phone's consent. Nothing is verified
on a physical device yet; see the design's verification boundary.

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

## Building

```bash
xcodebuild -project apps/lifedrive-ios/LifeDrive.xcodeproj -scheme LifeDrive \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
```

No package manager and no dependencies. The Xcode project uses a synchronized
file-system group, so a new file under `LifeDrive/` joins the target by existing;
`Info.plist` is the one membership exception.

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
