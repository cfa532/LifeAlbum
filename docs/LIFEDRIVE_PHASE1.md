# LifeDrive Phase I: Fundamental Functions and Client Design

**Status:** Phase I product and client architecture baseline
**Client platforms:** Web, iOS, and Android only
**Web:** Vue with TypeScript
**iOS:** Swift with UIKit; SwiftUI is not used
**Android:** Kotlin with native Android APIs
**Server:** Plain JavaScript LifeDriveServerApp running in Leither; no third-party libraries
**Storage:** File-type MiMei only; JSON objects and directory relationships

Detailed implementation contracts:

- `LIFEDRIVE_FUNCTIONAL_REQUIREMENTS.md` — numbered behavior and acceptance rules.
- `LIFEDRIVE_UI_SPEC.md` — shared information architecture and native platform interaction.
- `LIFEDRIVE_DATA_MODEL.md` — canonical File-type MiMei tree and JSON format.
- `LIFEDRIVE_SERVER_APP.md` — server entries, responsibilities, API boundary, and development plan.
- `LIFEDRIVE_INTERIM_SECURITY.md` — temporary per-user key, session, rights, and migration boundary.

## 1. Phase I Goal

Phase I delivers a dependable personal cloud drive on three client platforms. It proves that a user can create a drive on Leither, manage files from multiple devices, complete large transfers safely, recover from interruptions, and understand whether data is committed and replicated.

This phase builds Inoku as a standalone storage product. The same server behavior and object contract apply to all three clients, while each client uses its platform's native UI, background execution, security, and file-selection facilities. Internal event, timeline, topic, and theme metadata may be maintained privately, but it does not shape the Phase I interface or navigation.

## 2. Platform Decision

Phase I uses three native presentation implementations rather than one cross-platform UI runtime:

These are the only end-user application targets in Phase I. LifeDriveServerApp is a required server component, not an end-user platform. It follows TweetBackendApp's Leither-hosted JavaScript entry model but replaces its database storage pattern with File-type MiMei exclusively.

| Platform | Language and UI | Reason |
|---|---|---|
| Web | Vue and TypeScript | Fast browser delivery, reusable web components, direct drag-and-drop and browser access |
| iOS | Swift and UIKit | Predictable performance, mature collection views, explicit lifecycle control, and native system integration |
| Android | Kotlin and native Android UI | Native performance, background execution, storage integration, and Android lifecycle support |

UIKit is an explicit performance decision. SwiftUI is not part of Phase I. On Android, large file lists should use mature, virtualized native components such as `RecyclerView`; Jetpack Compose is not required for this phase.

The clients do not share UI code. They share:

- Product behavior and terminology.
- API definitions and error semantics.
- JSON schemas and object identifiers.
- Transfer and synchronization state machines.
- Security, conflict, and acceptance rules.
- Design assets and visual behavior where platform conventions permit.

## 3. Scope Boundaries

### 3.1 Included

- One personal drive per user.
- A LifeDriveServerApp deployed inside Leither using plain JavaScript entry files and built-in `lapi` only.
- A versioned client/server API through which all privileged drive operations pass.
- Connection to an existing Leither node.
- Leither key-derived owner identity and security-capability detection.
- Interim `SecurityCompat` owner authentication and authorization using one configured Leither private-key file per user; its filename is deployment-specific.
- File and folder browsing.
- Upload, download, preview, rename, move, copy, trash, restore, and purge.
- Multiple-file transfer queues with progress, retry, cancel, and resume.
- Foreground synchronization on every platform.
- Supported background transfers on iOS and Android.
- Basic filename search.
- Private internal catalog records for import facts and forward-compatible event, timeline, topic, and theme candidates.
- MiMei commit history and guarded whole-drive recovery.
- Node, storage, publication, and replica-health status.
- English and Chinese interface foundations.

### 3.2 Excluded

- Desktop clients for macOS, Windows, or Linux.
- SwiftUI, Flutter, React Native, or another cross-platform mobile UI.
- Collaborative multi-writer editing.
- Live shared folders or public sharing links.
- Full iOS File Provider extension or Android `DocumentsProvider` mounting.
- User-facing timeline, people, event, topic, theme, OCR, AI, or Digital Person features.
- A server dependency on Node.js, npm, third-party JavaScript libraries, or an external Go service.
- Content search inside documents and media.
- Database-type MiMei.
- Blockchain, credit, token, or consensus features.
- A claim that Leither passports, sessions, and MiMei-right delegation are production-ready.
- Production delegated sharing until key proof and recipient content-key delivery pass their release gates.

## 4. User Roles and Authority

Phase I has one production human role: the drive owner. Each owner has a distinct Leither key file. LifeDriveServerApp references that key through a fixed server-side handle; the private key is never uploaded by a web or mobile client.

Because native Leither authentication and delegated authorization are still under development, Phase I routes every security decision through the `SecurityCompat` contract implemented by LifeDriveServerApp. Trusted local bootstrap verifies the owner key and registers an application device key. Normal clients prove the device key—not access to the server-held owner key—to obtain short-lived sessions. The compatibility backend checks LifeDrive rights and invokes allowlisted Leither operations with the correct owner's key. Delegated View, Modify, Publish, and Delete grants are modeled now but remain feature-flagged until their cryptographic and content-key paths are proven.

One Leither node is the authoritative write node for the drive. Other approved nodes may serve read replicas. Clients never select a replica as the write authority merely because it responds faster.

The owner can:

- Add and remove authorized devices.
- View the authoritative node and replica state.
- Manage files and folders.
- Restore from trash or a retained MiMei version.
- Export all drive content and JSON metadata.
- Create and revoke experimental scoped grants when delegated mode is explicitly enabled.

## 5. Fundamental Functions

### 5.1 Node Connection and Sign-In

The user can:

- Enter or select a Leither node address.
- See whether the node is reachable and compatible.
- Complete trusted owner bootstrap locally, then authenticate normal sessions by proving a registered application device key.
- Create a new primary drive or open the existing deterministic drive MiMei.
- Register the current device and its public key.
- Reconnect automatically while credentials remain valid.
- Sign out and remove local decrypted state.

The client displays the target node and public owner-key identities before first authorization so a user does not unknowingly connect to the wrong node or key. Diagnostics label the interim backend **Compatibility Security**.

### 5.2 File and Folder Browser

The main browser provides:

- Root and nested-folder navigation.
- List and grid presentation.
- Breadcrumb or back-stack navigation appropriate to the platform.
- Sorting by name, modified time, size, and type.
- Manual refresh and current sync state.
- Multi-selection.
- Object details: name, type, size, timestamps, object ID, and committed version.
- Empty, loading, offline, degraded, and error states.

The client addresses objects by stable object ID, not by user-entered physical paths. Human names are presentation metadata.

### 5.3 Folder Operations

The owner can:

- Create a folder.
- Rename a folder.
- Move a folder and its subtree.
- Copy a folder when supported by available capacity.
- Move a folder to trash.
- Restore it to its former parent or a chosen destination.
- Permanently purge it after explicit confirmation.

The service rejects moves that would create a directory cycle.

### 5.4 Upload and Import

The owner can upload one or many files from platform-native sources:

- Web drag-and-drop and browser file picker.
- iOS document picker, photo picker, camera roll, and share/import flow.
- Android Storage Access Framework, photo picker, and share/import intent.

Required upload behavior:

- Stream in chunks; never load the whole file into memory.
- Encrypt before distributed storage.
- Show per-file and aggregate progress.
- Retry transient errors with bounded backoff.
- Pause, resume, and cancel where the platform permits.
- Preserve resumable session state across application restarts.
- Detect a name collision before commit and offer replace, keep both, or cancel.
- Keep incomplete data outside the committed MiMei tree.
- Verify integrity before attaching the object to `cur`.
- Commit payload, object JSON, and operation record in one backup.

### 5.5 Download, Preview, and Export

The owner can:

- Download to a platform-selected destination.
- Keep selected files available offline on mobile.
- Open a common file type using the platform preview facility.
- Share/export a decrypted copy through the operating system after confirmation.
- Cancel and resume large downloads.
- Verify ciphertext and plaintext integrity.

Phase I previews common images, video, audio, text, and PDF through native or browser capabilities. Unsupported formats show metadata and provide download/open-in options.

Decrypted temporary files are protected and removed after use according to platform lifecycle rules.

### 5.6 Rename, Move, and Copy

- Rename updates `display_name` and preserves object ID.
- Move changes the object's parent directory and preserves object ID.
- Copy creates a new object ID and records source provenance.
- Every mutation supplies an expected base MiMei version and an idempotency key.
- A conflicting mutation creates a clearly named conflict copy or asks the user; it never silently overwrites newer data.

### 5.7 Trash and Recovery

Trash is the default deletion behavior. The user can:

- View trashed objects.
- See original location and deletion time.
- Restore to the original parent when it exists.
- Choose a different destination if the original parent is gone.
- Permanently purge selected objects.
- Empty trash after explicit confirmation.

Retention time is configurable at the service level. Purge removes directory entries and eligible references, commits a new version, and allows unreferenced blocks to become garbage-collection candidates.

### 5.8 Search

Phase I search is intentionally limited to object metadata:

- Filename and folder-name matching.
- Optional filtering by file type and modified-date range.
- Results identify their containing folder.
- Selecting a result opens its location or preview.

Search may use a local platform index—IndexedDB on web and a rebuildable local store on mobile—but that index is never authoritative. It can be deleted and reconstructed from the committed JSON object tree.

### 5.9 Transfer Center

Every client has a transfer center showing:

- Active uploads and downloads.
- Waiting, paused, retrying, verifying, committing, and completed work.
- Failure reason and retry action.
- Per-item progress, total progress, speed, and remaining size when available.
- Whether a completed upload is only locally committed or also replicated.

Users can pause, resume, cancel, retry, or clear completed transfer records.

### 5.10 Storage and Node Health

The settings/status experience shows:

- Connected Leither node identity and version.
- Authoritative drive `mid` and current committed version.
- Reachability and authentication status.
- Used and available storage.
- Local commit, publication, and replica-policy status.
- Known approved provider count.
- Last successful refresh and last error.
- Device registration and sign-out controls.

Technical identifiers can be placed behind a detail view rather than dominating the normal interface.

### 5.11 Version Recovery

MiMei backups preserve whole-drive versions. Phase I provides a guarded recovery screen that can:

- List retained versions with timestamp and operation summary.
- Inspect a version in read-only mode.
- Restore a selected version into a new `cur` state.
- Create a new backup after restoration.

Per-file version history and merge are deferred. Trash and operation records are the normal user-level recovery tools.

## 6. Shared Screens and Navigation

All three clients implement the same conceptual destinations:

1. **Connect and Sign In**
2. **Files** — root and folder browser
3. **Search**
4. **Transfers**
5. **Trash**
6. **Preview or File Details**
7. **Storage and Node Status**
8. **Settings and Devices**
9. **Version Recovery** — guarded advanced function

Navigation follows platform conventions rather than forcing pixel-identical behavior.

## 7. LifeDriveServerApp Contract

The clients use one logical service contract exposed by LifeDriveServerApp. Exact Leither transport paths may evolve, but these capabilities and semantics are stable. Foreground clients never send a raw Leither command, `lapi` function name, key path, passport path, or database operation.

The server source is dependency-free plain JavaScript. Public entry names use lower snake case and map to the logical operations below. Each entry accepts structured request fields plus optional binary `args` and returns the standard success/error envelope defined in `LIFEDRIVE_SERVER_APP.md`.

### 7.1 Session and Device

- `Session.Connect`
- `Session.BeginDeviceChallenge`
- `Session.CompleteDeviceProof`
- `Session.Refresh`
- `Session.Logout`
- `Device.Register`
- `Device.List`
- `Device.Revoke`

### 7.2 Access and Rights

- `Access.GetSecurityMode`
- `Access.GetMyRights`
- `Access.ListGrants`
- `Access.CreateGrant`
- `Access.RevokeGrant`
- `Access.Check`

The client uses stable LifeDrive rights and never sends a key-file path, raw CLI argument, passport implementation detail, or numeric Leither right.

### 7.3 Drive and Objects

- `Drive.OpenOrCreate`
- `Drive.GetState`
- `Object.Get`
- `Object.ListChildren`
- `Object.CreateFolder`
- `Object.Rename`
- `Object.Move`
- `Object.Copy`
- `Object.Trash`
- `Object.Restore`
- `Object.Purge`

### 7.4 Transfers

- `Upload.CreateSession`
- `Upload.WriteChunk`
- `Upload.GetStatus`
- `Upload.Complete`
- `Upload.Cancel`
- `Download.GetInfo`
- `Download.ReadRange`

### 7.5 Synchronization and Recovery

- `Sync.GetChanges`
- `Sync.GetSnapshot`
- `Sync.GetStatus`
- `Version.List`
- `Version.Inspect`
- `Version.Restore`
- `Health.GetNode`
- `Health.GetReplicas`

### 7.6 Required Request Fields

Every mutation carries:

- Authenticated actor and device.
- Drive `mid`.
- Stable target object ID.
- Expected base `last` version.
- Unique idempotency key.
- Client operation timestamp for diagnostics, not ordering authority.
- Security backend and grant references supplied by the service, not trusted from the client.

### 7.7 Required Mutation Result

A successful response distinguishes:

```text
accepted -> committed -> published -> replicated
```

It returns the new committed version, affected object IDs, operation ID, and replication state. A request can be committed successfully while publication or replication remains pending.

## 8. Transfer State Machine

```text
queued
  -> preparing
  -> transferring
  -> verifying
  -> committing
  -> publishing
  -> complete
```

Side states:

- `paused`
- `waiting_for_network`
- `waiting_for_auth`
- `retrying`
- `degraded` — committed, but publication or replica policy is incomplete
- `failed`
- `canceled`

The client persists enough non-secret session information to resume after restart. LifeDriveServerApp remains the authority for uploaded chunk ranges and commit state.

## 9. Synchronization Model

Phase I is not a free-form multi-writer filesystem. It uses one authoritative write node and optimistic version checks.

Clients synchronize by:

1. Reading the current drive `last` version.
2. Requesting changes after their last observed version.
3. Updating their local metadata cache.
4. Invalidating previews or offline files whose content identity changed.
5. Applying queued transfers only against a confirmed base version.

Ordinary metadata mutations require network access in Phase I. Upload/download sessions may wait and resume. This avoids an uncontrolled offline mutation log before conflict semantics are mature.

## 10. Client Storage and Security

Authoritative content never lives only in a client cache.

### 10.1 Web

- Vue and TypeScript application.
- IndexedDB for rebuildable metadata, search, and resumable-transfer state.
- Web Crypto for supported cryptographic operations.
- Browser file and stream APIs for chunked transfer.
- Clear warning that browser background execution is limited.
- Sensitive state removed on sign-out.

### 10.2 iOS

- Swift and UIKit.
- `UICollectionView` with diffable data sources for large virtualized lists and grids.
- `URLSession` background transfers where compatible with the encrypted transfer protocol.
- `UIDocumentPickerViewController`, Photos picker, Quick Look, and system share sheet.
- Keychain and Secure Enclave-backed key protection where applicable.
- Protected temporary files and iOS data-protection classes.
- Background task APIs used only for bounded reconciliation; the system may suspend work.

The full File Provider extension is deferred, so Phase I does not mount LifeDrive as a universal location inside Apple's Files app.

### 10.3 Android

- Kotlin and native Android SDK.
- `RecyclerView`-based large directory lists and grids.
- WorkManager for persistent scheduled work and foreground service behavior for user-visible long transfers where required.
- Storage Access Framework, Android Photo Picker, and share intents.
- Android Keystore for protected key material.
- Scoped storage and protected application cache.

The full `DocumentsProvider` integration is deferred, so Phase I does not mount LifeDrive as a system-wide document provider.

### 10.4 Local Caches

Platform databases are allowed only for local, rebuildable caches. They are not MiMei databases and never become the source of truth. A user must be able to delete the application cache and reconstruct the same drive view from File-type MiMei JSON and files.

## 11. Performance Principles

- Virtualize directory lists and grids; never create one active view for every object.
- Paginate folder results with stable cursors.
- Generate and load thumbnails lazily.
- Stream encryption, upload, download, and hashing.
- Keep memory usage independent of total file size.
- Bound concurrent transfers according to device and network condition.
- Coalesce rapid UI refreshes after a commit.
- Cache only immutable thumbnails and validated metadata.
- Cancel work promptly when the user cancels or leaves an expensive preview.

UIKit is chosen partly to give the iOS implementation explicit control over these performance characteristics.

## 12. Error and Conflict Semantics

The shared contract defines at least these error classes:

- Invalid request or object name.
- Authentication expired or permission denied.
- Object or parent not found.
- Base version conflict.
- Insufficient storage.
- Node unavailable or network timeout.
- Upload session expired.
- Integrity verification failure.
- Commit failure.
- Publication or replica degradation.
- Unsupported file or preview type.

Every error contains a stable machine code, localized user message key, retryability, and optional technical detail. Clients must not infer retry behavior from human-readable text.

## 13. Development Sequence

### Milestone 1 — Foundations

- Prove a minimal plain-JavaScript entry inside the installed Leither runtime.
- Establish the `lifeDrive` deployment directory and operator script; upload the application, run `lapp backup`, record the `appId` created by backup, and publish that returned ID.
- Confirm built-in JavaScript APIs for File-type MiMei, temporary files, backup, publication, and binary `args`.
- Freeze the server entry catalog, response envelope, API behavior, and JSON schemas.
- Implement LifeDriveServerApp health, capabilities, Leither adapter, and centralized authorization entries without third-party libraries.
- Establish Vue, UIKit, and Kotlin application shells.
- Implement `SecurityCompat`, fixed per-owner key handles, trusted owner bootstrap, application device-key proof, short-lived sessions, and drive open/create.
- Enforce safe key-file permissions, allowlisted privileged calls, and Compatibility Security disclosure.
- Establish shared fixtures and error-code catalog.

### Milestone 2 — Web and Server Vertical Slice

- Open a real File-type MiMei through LifeDriveServerApp and list root and nested folders in Vue.
- Upload one real file, commit it once, and download the same verified bytes through the server.
- Create the object's private internal catalog record without adding semantic concepts to the UI.
- Freeze the proven v1 behavior before reproducing it on mobile.

### Milestone 3 — Native Read-Only Parity

- List root and nested folders on iOS and Android through the same server entries.
- Display file/folder details, thumbnails, node state, and refresh status.
- Prove pagination and large-folder performance.

### Milestone 4 — Transfers

- Implement resumable upload and download.
- Add transfer center, progress, retry, cancel, integrity verification, and restart recovery.
- Add native import/export and basic previews.

### Milestone 5 — File Management

- Create folder, rename, move, copy, trash, restore, and purge.
- Add expected-version and idempotency behavior.
- Add filename search and local rebuildable indexes.

### Milestone 6 — Multi-Device Reliability

- Add change synchronization and cache invalidation.
- Add publication/replica status and degraded-state recovery.

### Milestone 7 — Delegated Security Pilot

- Enable View, Modify, Publish, and Delete grants only behind a deployment feature flag.
- Verify delegate key proof, grant signatures, expiry, revocation, scope, recipient content-key delivery, and secret-free audit.
- Keep `manage_access` owner-only and require fresh proof for purge and grant changes.
- Do not promote the pilot until direct native Leither enforcement has a versioned capability and migration contract.
- Add version inspection and guarded restore.

### Milestone 8 — Product Hardening

- Accessibility and English/Chinese localization.
- Security review of keys, temporary files, logs, and sign-out.
- Network interruption, process termination, low-storage, and large-folder handling.
- Cross-platform behavior parity review.

## 14. Phase I Acceptance Criteria

Phase I is complete when:

- The same account and drive can be opened from web, iOS, and Android.
- All clients render the same committed object tree and stable object IDs.
- Every foreground client reaches privileged storage operations through LifeDriveServerApp.
- The deployed server uses plain JavaScript and built-in Leither APIs with no third-party runtime dependencies.
- A large file transfers without being fully loaded into memory.
- An interrupted transfer resumes without creating a visible partial file.
- Rename and move preserve object identity.
- Trash, restore, and purge behave consistently across clients.
- Concurrent stale mutations never silently overwrite newer data.
- Client caches can be deleted and rebuilt from the File-type MiMei.
- Commit status is visibly distinct from publication and replica status.
- Common previews and native import/export work on all applicable platforms.
- A retained MiMei version can be inspected and restored safely.
- No authoritative object depends on database-type MiMei.
- Internal catalog metadata survives rename and move but remains absent from the normal cloud-drive UI.

## 15. Phase I Product Statement

> Phase I delivers one reliable standalone personal drive through Vue on the web, Swift with UIKit on iOS, and Kotlin on Android. All three foreground clients use one dependency-free JavaScript LifeDriveServerApp running inside Leither. They remain native and independent at the UI layer while sharing one server contract, object model, transfer state machine, security model, and definition of correctness. File-type MiMei remains the sole authoritative storage system.
