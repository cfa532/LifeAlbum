# LifeDrive Phase I UI and Interaction Specification

**Status:** Phase I design baseline with current iOS behavior noted below
**Platforms:** Vue web, Swift/UIKit iOS, Kotlin Android
**Related documents:** `LIFEDRIVE_PHASE1.md`, `LIFEDRIVE_SERVER_APP.md`, `LIFEDRIVE_FUNCTIONAL_REQUIREMENTS.md`, `LIFEDRIVE_DATA_MODEL.md`, `LIFEDRIVE_INTERIM_SECURITY.md`

The [iOS guide](../apps/lifedrive-ios/README.md) documents the current native
client, and [implementation status](LIFEDRIVE_STATUS.md) records what is deployed
and verified. Broader platform and protection features below remain design
targets unless that status records their implementation.

## 1. UI Goals

The interface should make a distributed, versioned cloud drive feel familiar without hiding important protection state.

The UI must:

- Present Inoku as a complete standalone cloud drive.
- Feel native on each platform.
- Remain responsive in large folders and during large transfers.
- Use ordinary file-management language before Leither terminology.
- Keep canonical paths, MiMei versions, and provider details available but secondary.
- Distinguish saved locally, published, replicated, offline, and failed states.
- Prevent accidental permanent deletion or whole-drive restoration.
- Preserve equivalent behavior across platforms without forcing identical layouts.

The server may privately maintain event, timeline, topic, theme, place, or people candidates for future authorized use. Those concepts do not appear in Phase I navigation, sorting, search filters, file details, onboarding, or status language. The UI consumes ordinary file metadata and protection state only.

## 2. Information Architecture

Primary destinations:

```text
LifeDrive
├── Files
│   ├── Root and folder browser
│   ├── Object details
│   └── Preview
├── Search
├── Transfers
├── Trash
└── Settings
    ├── Storage and node status
    ├── Devices
    ├── Access                         # feature-flagged compatibility grants
    ├── Offline files
    └── Version recovery
```

### 2.1 Web Navigation

The web application uses a persistent left sidebar on wide screens and a collapsible navigation drawer on narrow screens.

```text
┌──────────────┬────────────────────────────────────────────────┐
│ LifeDrive    │ Files / Family / 2026                         │
│              ├────────────────────────────────────────────────┤
│ Files        │ [Upload] [New folder] [List/Grid] [Sort]       │
│ Search       ├────────────────────────────────────────────────┤
│ Transfers  2 │                                                │
│ Trash        │ Folder and file content                        │
│              │                                                │
│ Storage      │                                                │
│ Settings     │                                                │
└──────────────┴────────────────────────────────────────────────┘
```

### 2.2 iOS Navigation

iOS uses `UITabBarController` for primary destinations and `UINavigationController` within each tab.

Recommended tabs:

1. Files
2. Search
3. Transfers
4. Settings

Trash appears in Files as a special location and in Settings. Preview is pushed or presented according to content type. Advanced version recovery is inside Settings.

### 2.3 Android Navigation

Android uses a bottom navigation bar for Files, Search, Transfers, and Settings. Large-screen layouts may use a navigation rail. Folder navigation remains inside the Files destination.

Trash is a special location accessible from Files and Settings. Android system Back returns through folder history before leaving the Files destination.

## 3. Global UI States

Every major screen supports these states explicitly:

| State | Presentation |
|---|---|
| Loading first content | Skeleton rows/cards, not an empty white screen |
| Refreshing cached content | Existing content remains visible with refresh indicator |
| Empty | Purpose-specific explanation and primary next action |
| Offline | A persistent bar immediately below the page header says **Offline**; cached content remains usable |
| Authentication required | Protected overlay or sign-in route; transfer state retained |
| Degraded protection | Amber status with explanation and retry/detail action |
| Fatal error | Error summary, retry, safe diagnostic ID, and navigation escape |
| Permission denied | Explain unavailable action without implying data loss |

Status must use text and icon in addition to color.

## 4. Connect and Open-Drive Experience

### 4.1 Node Screen

Fields and actions:

- Node address.
- Saved-node selector.
- Connect action.
- Advanced area for node ID, API version, security backend, and drive `mid`.

After connection, show:

- Verified node name/ID.
- Leither version.
- Security indicator: the versioned native Leither owner-security mode.
- Open the household drive.

The user must confirm a previously unseen node identity. A changed identity for a saved address is a blocking warning, not a normal reconnect.

### 4.2 Native Owner Phase I

- Show the configured node and deterministic `lifeDrive` drive after owner sign-in.
- Ask the owner to import the installer-created device identity once; keep its private key non-exportable in browser storage and keep only the expiring native SID in App-MID-scoped session storage.
- Explain that the physically owned node's retained identity is recovery authority without asking for a key filename or private key.
- Do not show device registration or delegated-access controls before those features exist.

Successful owner login verifies native MiMei rights, initializes the first committed drive root when necessary, and transitions to Files. Device proof and delegated access remain future features and are not represented by simulated controls.

## 5. Files Screen

### 5.1 Header

The Files header contains:

- Current folder name.
- Back/breadcrumb navigation.
- Search affordance.
- Refresh/sync status.
- View mode and sort.
- Primary add action.

On web, actions can remain visible. On mobile, the most important action is a navigation-bar button or floating/action menu; secondary actions use overflow menus.

### 5.2 File and Folder Item

Each item shows:

- Thumbnail or type icon.
- Display name.
- Folder indicator or file size.
- Modified time.
- Offline or transfer indicator when relevant.
- Protection warning only when the object requires attention.
- More-actions affordance.

Object ID, CID, and MiMei version are not shown in the primary row.

### 5.3 List and Grid

- List is the default for general folders.
- Grid is optimized for visual media.
- Switching presentation retains selection and scroll anchor when feasible.
- Virtualization is mandatory.
- Thumbnails load lazily and never block metadata rows.

### 5.4 Selection Mode

Entry:

- Web: checkbox, Shift-click, Command/Ctrl-click, or selection action.
- iOS: Select action or context menu.
- Android: long press or selection action.

Selection toolbar actions:

- Download/offline.
- Move.
- Copy.
- Trash.
- More.

Rename and details require a single selection. Unsupported mixed selections remain visible but disabled with an explanation.

### 5.5 Context Actions

Single-object actions:

- Open/preview.
- Download or make offline.
- Rename.
- Move.
- Copy.
- Details.
- Move to trash.

Permanent purge never appears in the normal Files context menu. In the current
iOS client, tapping a folder opens it; its context menu omits the redundant Open item.

### 5.6 Empty Folder

Message: “This folder is empty.”

Actions:

- Upload files.
- Create folder.

Offline empty state must say that the folder has no cached items, not assert that the authoritative folder is empty.

## 6. Add and Upload UI

### 6.1 Add Menu

- Upload files.
- Import photos/videos on supported mobile platforms.
- Create folder.
- Scan/camera capture is deferred unless supplied by the platform picker without custom capture work.

### 6.2 Upload Preparation

Before transfer, show:

- Destination folder.
- Selected item count and total known size.
- Network warning for large cellular transfer.
- Name collisions requiring decisions.
- Start/cancel.

The user does not choose encryption details in the normal flow; the active drive policy is shown in advanced details.

### 6.3 Collision Sheet/Dialog

For each collision or the entire batch where applicable:

- Replace existing object.
- Keep both using a deterministic new display name.
- Skip/cancel this item.
- Apply to all compatible collisions.

Replacing is explicit and describes whether the old object moves to trash or becomes historical state according to policy.

### 6.4 Upload Progress

Submitting the upload dismisses the preparation dialog immediately. A toast confirms that the files are uploading in the background and warns the user to keep the web page open until large files finish. The full queue and per-file progress live in Transfers; navigating within the application does not cancel work. While a browser upload is active, an attempt to close or reload the page invokes the browser's standard unsaved-work warning.

Upload completion message distinguishes:

- “Saved” — committed locally.
- “Protected” — required replicas confirmed.
- “Saved; protection pending” — committed but degraded.

## 7. Transfer Center

```text
Transfers
├── Active
│   ├── Uploading
│   ├── Verifying
│   ├── Committing
│   └── Waiting / Retrying
├── Needs attention
└── Recent
```

Each transfer row/card shows:

- File name and direction.
- Destination/source folder.
- State label.
- Bytes and percentage when measurable.
- Speed and remaining size when stable enough to be useful.
- Pause/resume, retry, or cancel as valid for the state.
- Protection result after commit.

The transfer center never labels `committing` as cancelable if cancellation could create ambiguous state. At that stage, the user may leave the screen while the service resolves the outcome.

Completed records can be cleared from the client without deleting files.

## 8. Preview and Details

### 8.1 Preview

- Image: zoom, pan, share/export, details.
- Video/audio: system media controls and streaming/range support where possible.
- PDF/text: system/native renderer.
- Unsupported: large type icon, metadata, download/open-in.

Preview loads metadata first, then content. It shows a clear download state rather than appearing frozen. Images and videos preserve their aspect ratio and scale up or down to fit completely within the current viewport after reserving space for preview controls.

### 8.2 Details

Primary details:

- Display name.
- Kind and media type.
- Size.
- Created and modified time.
- Location.
- Offline availability.
- Protection state.

Advanced details:

- Canonical File MiMei path.
- Drive `mid`.
- Last committed version observed.
- Ciphertext/content integrity state.
- Provenance/import source.
- Operation or diagnostic ID when relevant.

Technical values support copy but avoid accidental editing.

## 9. Rename, Move, and Copy UI

Current iOS behavior: folder creation, rename, move, copy and deletion update
optimistically. Pending paths cannot start conflicting operations. Failed requests
restore only the affected items, and stale refreshes cannot erase pending edits.
A folder rename or move updates its descendant paths together.

### 9.1 Rename

- Prepopulate current display name.
- Select filename stem without extension where platform conventions support it.
- Validate locally and confirm with service.
- Preserve typed input after recoverable errors.
- Explain sibling collision and invalid-character errors precisely.

### 9.2 Destination Picker

Used by move, copy, restore, and upload destination change.

- Starts at a sensible current location.
- Allows folder traversal and new-folder creation.
- Shows selected destination persistently.
- Disables the object itself and descendants for move.
- Confirms the final operation and object count.

### 9.3 Conflict UI

When a stale operation cannot be rebased:

- Explain that the item changed on another device.
- Show local intended name/location and current committed state.
- Offer refresh, keep both, or cancel as valid.
- Never make “overwrite remote” the visually dominant default.

## 10. Trash UI

Trash uses a list/grid derived from trash records, not the normal root hierarchy.

Each item shows:

- Name and icon.
- Original location.
- Deleted time.
- Restore action.
- Permanent delete action.

Global actions:

- Select.
- Restore selected.
- Delete selected permanently.
- Empty trash.

Permanent delete confirmation:

- Names the selected count or object.
- Explains that retained MiMei history follows version-retention policy.
- Requires a second deliberate action.
- Uses stronger confirmation for large folders or empty-trash.

## 11. Search UI

Search begins with name matching and optional filters:

- Files/folders/all.
- Modified-date range.
- Current folder or entire drive when supported.

Results show:

- Icon/thumbnail.
- Name.
- Containing path expressed through display names.
- Modified time and size.

Search states distinguish:

- No matches in a complete index.
- Searching or rebuilding index.
- Offline results limited to cached metadata.

## 12. Settings and Health

### Current iOS Settings

- Navigation: My devices in household mode, Set up users in legacy mode.
- This phone: Device name, Node, LifeDrive.
- Auto sync: independent Photos and Files consent; each source
  has help, progress and a destination. The Wi-Fi policy is shared by Auto sync.
- Files integration (household only): opt-in LifeDrive location in the system
  Files picker, with version-checked file updates. Its transfers are independent of Auto sync's Wi-Fi policy.
- Storage: Username, Used when statistics are available, Limit.
- Local identity: Forget this identity with confirmation.

Device name, Username and Limit use modal Save/Cancel sheets. Profile and About
are absent. Limit accepts typed whole-GB values and −/+ adjustments inside its
editor. Usage is the entire Leither repository. A saved quota requiring activation
shows a restart toast and a persistent footer; LifeDrive does not restart Leither.
Device name is an editable label, synchronized with My devices and saved locally.
Self-renaming is available to ordinary devices; other-device management is gated.

The following protection views describe the broader Phase I target:

### Household Drive and Node

- Node name/ID and address.
- Connection state.
- Deterministic drive mark and `mid`.
- Native owner-security mode and retained-node recovery disclosure.

### Storage Protection

- Used/available capacity.
- Current drive version.
- Local commit state.
- Publication state.
- Approved providers and replica target.
- Retry protection action.

Use a simple summary:

- **Protected**
- **Protection pending**
- **Action required**

The detail screen can expose provider IDs and timestamps.

### Devices

Household-mode My devices is implemented with server-enforced enrollment and
management permissions. This is separate from the legacy owner-mode baseline.
See the [household design](LIFEDRIVE_HOUSEHOLD_USERS.md) for the authority model.

### Access

This section is hidden in owner-only deployments and marked experimental while delegated compatibility mode is feature-flagged.

- List each person, stable public identity, scope, rights, expiry, and status.
- Grant View, Modify, Publish, and Delete independently.
- Explain that Modify does not include Publish or Delete.
- Keep Manage Access owner-only in the first production release.
- Require fresh owner proof before granting, revoking, or enabling permanent purge.
- Show revoked and expired grants as historical records rather than silently deleting them.
- Explain that a View grant also requires secure delivery of a content decryption entitlement.

Do not label this experience “secure sharing” until delegate key proof and recipient content-key wrapping are both active and verified.

### Offline Files

- Mobile-only list of downloaded offline objects.
- Local size and remove-download action.
- Removing offline data does not trash the cloud object.

### Advanced

- Version recovery.
- Diagnostic export with secret redaction.
- Schema and application version.
- Security backend, public owner-key identity, and capability status; never private key content or path.

## 13. Version Recovery UI

This is intentionally separated from ordinary undo.

Flow:

1. Reauthenticate.
2. List retained versions.
3. Select a version and inspect it read-only.
4. Show current versus selected version summary.
5. Confirm that restoration creates a new latest version.
6. Restore and show commit/publication progress.

The primary button says “Restore as new latest version,” not “Roll back,” because prior history remains.

## 14. Notifications and Feedback

Use transient feedback for reversible or low-risk success:

- Copy completed, because the destination may not be visible.
- Transfer queued.

Current iOS Files uses the updated listing as success feedback for folder
creation, rename, move and deletion. Successful deletions show no toast.
Failures remain visible and optimistic state is rolled back.

Use persistent surfaces for states requiring action:

- Authentication expired.
- Transfer failed.
- Storage full.
- Protection degraded.
- Conflict.

Do not show a modal dialog for every successful operation. Do not hide destructive or security failures in a disappearing toast.

## 15. Platform-Specific Interaction

### 15.1 Vue Web

- Sidebar navigation on desktop; drawer on narrow screens.
- Drag-and-drop target highlights the actual destination folder.
- Keyboard: arrows for navigation where implemented, Enter to open, Space/select, Delete moves to trash, Command/Ctrl+A selects visible context, Escape exits selection/dialog.
- Browser Back follows folder/navigation history without leaving unexpectedly.
- Right-click context menu may supplement but never replace visible actions.
- Warn that transfers may pause when the browser closes or suspends the tab.

### 15.2 Swift/UIKit iOS

- `UITabBarController` plus per-tab `UINavigationController`.
- `UICollectionView` compositional layouts and diffable data sources.
- `UIContextMenuInteraction` for secondary object actions.
- Sheets for add, sort, collision, destination, and destructive confirmation.
- Pull to refresh in folder and trash lists.
- `UIDocumentPickerViewController`, Photos picker, Quick Look, and share sheet.
- Respect safe areas, Dynamic Type, VoiceOver, Reduce Motion, and platform swipe behavior.
- Avoid gesture-only critical actions; every swipe action has another accessible route.

### 15.3 Kotlin Android

- Bottom navigation on phones; navigation rail on larger screens.
- `RecyclerView` list/grid with stable IDs and efficient diff updates.
- Material-style menus, dialogs, snackbars, and progress indicators using native Android views.
- Long press enters selection; system Back exits selection before navigating up.
- Pull to refresh in folder and trash lists.
- Storage Access Framework, Photo Picker, share intents, WorkManager, and foreground transfer notification where required.
- Support TalkBack, font scaling, contrast, and system animation preferences.

## 16. Responsive and Large-Screen Behavior

- Web and tablets may show folder content and preview/details side by side.
- Phones show one primary pane at a time.
- Selection and transfer state survive rotation/size-class changes.
- Controls reflow before truncating the current folder name or hiding the primary action.
- Very long names use line limits with accessible full-name exposure.

## 17. Visual Semantics

Brand styling can evolve, but status semantics remain stable:

- Neutral: ordinary content.
- Blue/accent: selected or active action.
- Green plus text/icon: protected or verified.
- Amber plus text/icon: pending, offline, or degraded.
- Red plus text/icon: destructive action or failure requiring attention.

Do not use the same icon for local save and replica protection.

## 18. UI Performance Rules

- Never render an entire large folder without virtualization.
- Apply one committed change set in one UI update where practical.
- Do not decode full-size media for a grid thumbnail.
- Cancel thumbnail/preview tasks for off-screen objects.
- Keep scrolling independent of active transfer callbacks by throttling visible progress updates.
- Restore cached content immediately, then reconcile in the background.
- Avoid modal progress screens for transfers that can continue independently.

## 19. UI Acceptance Checklist

- Every P0 requirement maps to at least one screen or background behavior.
- All screens have loading, empty, error, offline, and accessibility treatment where relevant.
- The user can always tell whether an upload is transferring, committed, or protected.
- Technical storage concepts are available without being required for routine tasks.
- Destructive actions distinguish trash, purge, offline-copy removal, and version restoration.
- iOS contains no SwiftUI dependency in Phase I UI.
- Web, iOS, and Android use equivalent terms and state meanings.
- Large folders and transfers do not block interaction.

## Files and backup areas (implemented 2026-09-10)

**Files is standalone user storage.** Manual uploads, including photos, belong
in the user's ordinary Files container. Automatic Photos and selected iOS Files
copies go to a separate private Backups container, grouped by device and source.
The containers have distinct MiMei IDs, working trees, committed versions and
trash. They may share the node's physical disk and content-addressed blocks.
This does not provide protection against losing that disk.

- **Files:** ordinary folders/files, search, upload destinations and Files Trash.
  The iOS system Files provider exposes only this container. No folder-name
  heuristic or reserved `Phone sync` namespace is used to hide backups.
- **Synced → Photos / iOS Files → device:** backup archives. Browsing and search
  stay in the selected archive; Backup Trash is separate. Manual add/import
  and request-files controls are absent inside archives.
- **Copy to Files:** explicitly copies a backup file or folder into ordinary
  storage. The source remains in Backups. The node refuses destination
  collisions and verifies the copied content hash after committing Files.
- **Web:** Files and Backups have separate navigation, with separate trash.
  Backup files can be downloaded or copied into My files.

Every storage request carries `storage_area=files|backups`. The service resolves
the actual container from the authenticated user's record; clients cannot
supply a container MID. Upload sessions and read tickets bind their area.
Mutations across both containers share the account's serialization gate, so
revocation waits for outstanding writes and cross-area copies cannot race them.
Each container still commits independently; no multi-container transaction is
assumed. Storage limits remain node-wide; separate area quotas and retention
controls are not implemented.

Existing account/device identities remain valid. Upgrading provisions a backup
container without migrating existing contents. On the testing node, the old
`Phone sync` test root was explicitly removed from ordinary Files. The iPhone
preserves source consent and selected folder bookmarks, discards old completion
receipts once, and repopulates the new backup container when auto sync runs.
Older clients must be upgraded to route their backups correctly.

Validation: native Linux service, signed iOS app/extension and production Vue
bundle compile successfully. The test node reports distinct containers and
private backup readback passed. No automated test suite was run for this change.
See [storage separation record](LIFEDRIVE_STORAGE_AREAS.md) for deployment status.

### Empty Trash

Files Trash and Backup Trash each expose **Empty Trash**, disabled when empty
or busy. A destructive confirmation names the area and number of selected
entries and explains that folder contents are included. Show progress, remove
confirmed deletions, and report partial completion when any item fails. Do not
claim all items were deleted after a partial failure. Emptying one area's trash
must never send purge requests to the other container.

### Backup chronology

Backups run oldest first: Photos by date taken, iOS Files by last modification
across all selected folders. Show each source's newest confirmed source date in
Auto sync and its source backup browser, separately from **Last completed**.
Label progress as a source date; do not present upload time as the age of the
content or imply an entire date range is complete after a partial failure.
Undated items are processed first and never assigned fabricated dates.

### Node reachability

Offline means the paired LifeDrive node cannot be accessed. Internet connectivity,
missing files, authentication refusals, and application errors are separate states.
On startup, display cached content immediately and check the node; retry a failed
check once after two seconds before showing the Offline bar. Reachability probes
are bounded and concurrent checks share the same pending work.

While offline, check every five minutes while the app is active. On foreground
return, perform an overdue check. A user action requiring backend data attempts
access immediately. Read-only requests retry once after a connection failure;
failed writes use a harmless node probe instead of being submitted twice. Failed
access is confirmed with a node probe so an application error cannot mark an
accessible node offline. Any node response restores online status, removes the
bar, and refreshes displayed data. Older failed requests must not override newer
successful responses. Changing or forgetting the paired node resets monitoring.
