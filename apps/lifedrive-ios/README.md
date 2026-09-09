# LifeDrive for iOS

The phone client, and the sibling of `apps/inoku-web-demo`. It browses and manages
the user's drive, keeps its independent device key in Keychain, and approves
browser pairing by scanning a QR code. Household browsers use their own temporary
keys and HTTP-compatible signing libraries; they do not receive the phone's key.
Public sharing and anonymous delivery remain legacy-mode features and are not
enabled through the household service.

See [current implementation and staging status](../../docs/LIFEDRIVE_STATUS.md)
for deployment and verification boundaries, and [browser pairing](../../docs/LIFEDRIVE_QR_LOGIN.md)
for the household browser flow. The latest development build is installed in the
paired simulator; an earlier physical-iPhone installation does not include it.

## Files

Folder creation, rename, move, copy and deletion update the listing immediately.
Pending items show progress and cannot start conflicting operations. Subtree
paths update with a renamed or moved folder. A rejected operation restores only
its own changes; stale refreshes cannot erase pending edits. Copy shows success
feedback because its destination may be off screen. Rename, move and deletion
are silent on success. Failures remain visible. Folder context menus omit Open;
tapping a folder still opens it.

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

## Settings

| Section | Rows |
|---|---|
| Navigation | My devices in household mode; Set up users in legacy mode |
| This phone | Device name, Node, LifeDrive |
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
