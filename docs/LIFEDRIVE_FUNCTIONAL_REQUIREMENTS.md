# LifeDrive Phase I Functional Requirements

> Storage update (2026-09-19): [Hybrid Storage](LIFEDRIVE_HYBRID_STORAGE.md) is authoritative for household storage: the database catalog, per-request transactions with batched backups, migration and client reconciliation. Conflicting file-tree and roll descriptions below are historical.

**Status:** Implementation baseline
**Applies to:** Vue web, Swift/UIKit iOS, Kotlin Android, and LifeDriveServerApp
**Storage authority:** File-type MiMei only

## 1. Purpose

This document defines testable Phase I product behavior. It complements `LIFEDRIVE_PHASE1.md`, which defines scope and architecture; `LIFEDRIVE_DATA_MODEL.md`, which defines persistent data; and `LIFEDRIVE_INTERIM_SECURITY.md`, which defines the temporary key and authorization boundary.

Requirement priority:

- **P0:** Release-blocking.
- **P1:** Required for a complete Phase I unless explicitly moved by product decision.
- **P2:** Designed now but may follow the first production release.

Unless a requirement names one platform, it applies to web, iOS, and Android with equivalent behavior.

## 2. Product Invariants

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| INV-001 | P0 | File-type MiMei is the only authoritative storage. | The drive can be browsed and reconstructed without database-type MiMei. |
| INV-002 | P0 | Every remote file and folder has one normalized canonical path. | Rename and move update the path consistently on every client. |
| INV-003 | P0 | The committed `last` tree is the normal read authority. | A client never presents an uncommitted `cur` change as committed content. |
| INV-004 | P0 | Directory nesting is the authoritative parent-child relationship. | Rebuilding metadata from the tree yields one parent for every non-root object. |
| INV-005 | P0 | Incomplete uploads remain outside the committed MiMei tree. | Process termination during upload creates no visible partial object. |
| INV-006 | P0 | Household drive data remains local and private by default. | File and folder mutations commit with `FilesFlush` plus `MFSetCid` and never invoke `MiMeiPublish`, `MiMeiProvide`, or provider advertisement. |
| INV-007 | P0 | Client caches are disposable. | Clearing a client cache and reconnecting reconstructs the same committed drive view. |
| INV-008 | P0 | Stale writes do not silently overwrite new state. | A mutation with an obsolete base version returns conflict or produces an explicit conflict copy. |
| INV-009 | P0 | Privileged client operations pass through LifeDriveServerApp. | No foreground client invokes a raw Leither command, `lapi` function, or owner key path. |
| INV-010 | P0 | Inoku remains a standalone cloud-drive UI. | Normal navigation and file-management flows do not depend on event, timeline, topic, theme, or another application's concepts. |

## 3. Connection, Identity, and Devices

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| AUTH-001 | P0 | The client shall connect to a manually entered or previously saved Leither node. | A valid node can be reached and its identity and version displayed. |
| AUTH-002 | P0 | The client shall reject an incompatible node or API contract. | The user sees an actionable compatibility error before opening the drive. |
| AUTH-003 | P0 | A self-hosting owner shall install and configure LifeDrive with `npx --yes @inoku/lifedrive` from a terminal on the Leither node. | The npm package verifies its installer bundle, requires Leither V0.24.11, checks the public name with AV1, publishes the app, creates the primary device identity, grants its UID, binds the app MID, and prints the protected identity-file path. |
| AUTH-004 | P0 | The client shall show the node identity and active native security backend in diagnostics. | The connected node and `leither-key/v1` security state are visible after owner sign-in. |
| AUTH-005 | P0 | A browser shall authenticate with a device-held Ed25519 key rather than a password or publisher key. | The imported secret becomes a non-exportable WebCrypto key; the browser stores no raw private key, password, or PPT and the application bundle contains no credential. |
| AUTH-006 | P1 | An authenticated session shall pause and resume transfers without losing acknowledged ranges. | Session renewal does not require restarting a completed upload range. |
| AUTH-007 | P0 | Sign-out shall remove the browser SID and protected temporary view state. | A signed-out user cannot browse protected drive content until the paired device signs a fresh PPT; forgetting the device also removes its browser key. |
| AUTH-008 | P0 | Each approved device shall have a distinct Leither key UID that can be listed and revoked independently. | `--add-device`, `--list-devices`, and `--revoke-device` update native MiMei grants without copying a shared owner key. |
| AUTH-009 | P2 | Multiple household or node profiles are deferred. | Phase I cache data belongs only to the configured node and `lifeDrive` drive. |
| AUTH-010 | P0 | Public username registration shall execute only on AV1 under its retained program identity. | The rate-limited household request contains only the normalized username and published app MID; AV1 never releases its host key or requires the owner to access its management console. |
| AUTH-011 | P0 | The public LifeDrive name and subdomain label shall be the same canonical address but shall not be an authentication credential. | Setup prompts once, AV1 checks availability and binds `<username>.lepan.org`, while login uses only the device key UID and signed PPT. |
| AUTH-012 | P0 | AV1 shall maintain a one-to-one public username and LifeDrive app MID binding. | Repeating the same username/app MID pair is idempotent; a different app for that username or a different username for that app MID is rejected. |
| AUTH-013 | P0 | AV1 shall keep username/AppID reservation records private. | Forward and reverse records are committed locally on AV1 without `MiMeiPublish` or provider advertisement; public responses expose only availability and the resulting domain. |
| AUTH-014 | P0 | Application upgrades shall preserve key-auth owner state, while new device issuance remains explicit. | `--upgrade` does not change grants; `--add-device LABEL` creates a separate identity; password-era prototype state is intentionally rejected instead of migrated. |
| AUTH-015 | P0 | A newly granted owner shall be able to sign in before the drive has a committed version. | Authorization falls back from missing `last` to rights on the same drive's `cur`, then `drive_open` commits the initial root before normal reads begin. |
| AUTH-016 | P0 | Login guidance shall explain one-time identity import without exposing Leither internals. | The login page accepts the generated identity JSON once, explains offline recovery, and thereafter opens automatically with the paired device key. |

### 3.1 Native Owner and Future Delegated Rights

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| ACC-001 | P0 | All protected operations shall pass through the shared native authorization boundary. | No client route or background worker invokes a privileged Leither operation without an expiring SID and MiMei-right check. |
| ACC-002 | P0 | The service shall use stable rights named View, Modify, Publish, Delete, and Manage Access. | No client behavior depends on temporary numeric Leither right values. |
| ACC-003 | P1 | Future delegated rights shall be scoped by drive and normalized canonical path. | Path traversal cannot broaden scope; rename or move explicitly changes the scoped path. |
| ACC-004 | P0 | Modify shall not imply Publish, Delete, or Manage Access. | Each independent denied action remains denied for a Modify-only principal. |
| ACC-005 | P0 | Delete shall move to trash; permanent purge shall additionally require `allow_purge`, fresh proof, and policy approval. | A Delete-only grant without `allow_purge` cannot permanently purge content. |
| ACC-006 | P1 | When delegated access is enabled, every decision shall validate grant signature, time, scope, rights, issuer, and revocation. | A malformed, expired, future, revoked, or out-of-scope grant fails closed. |
| ACC-007 | P1 | When delegated access is enabled, long-running mutations shall recheck authorization immediately before commit. | Revoking Modify during upload prevents the upload from entering a backup. |
| ACC-008 | P1 | Compatibility policy state shall remain outside the fundamental drive hierarchy and catalog model. | Listing and reading `lifeDrive` never depends on a grant JSON tree. |
| ACC-009 | P1 | Every privileged operation shall cite the backend, action, canonical path, and decision in a secret-free audit record when auditing is enabled. | A decision can be explained without exposing key or session material. |
| ACC-010 | P0 | The MApp shall map application actions to an allowlist of Leither operations and derive its author session internally. | Requests cannot supply raw commands, `lapi` symbols, publisher sessions, or key paths. |
| ACC-011 | P1 | Delegated rights shall remain feature-flagged until key-proof and recipient-key delivery gates pass. | A deployment lacking either capability exposes owner-only mode. |
| ACC-012 | P1 | Future device and delegated enforcement shall extend the versioned native owner boundary. | Clients and business operations retain the same action vocabulary when device proof or delegated grants are added. |

### 3.2 LifeDriveServerApp

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| SRV-001 | P0 | Storage operations shall run as one flat interpreted Go MApp using only Leither's registered packages. | A clean deployment requires no companion service, downloaded Go module, or third-party runtime library. |
| SRV-002 | P0 | Each public entry shall accept structured `request` data and optional binary `args`, following the established MApp handler convention. | Metadata and binary chunks reach the handler without base64-encoding the entire file into JSON. |
| SRV-003 | P0 | Every entry shall return the versioned LifeDrive success/error envelope. | Web, iOS, and Android make the same retry and localization decision for the same server result. |
| SRV-004 | P0 | The server shall translate client intent into an allowlisted Leither operation. | A client-supplied command name, `lapi` symbol, key path, passport path, or numeric right is rejected. |
| SRV-005 | P0 | Authoritative server persistence shall use one direct File-type MiMei directory tree. | Source inspection and a clean-drive scenario contain no database-type MiMei, database-style persistence, or mandatory JSON catalog. |
| SRV-006 | P0 | Normal reads shall use `last`; a logical mutation shall complete its `/appDrive` changes, flush once, and assign that root with `MFSetCid`. | Readers observe either the previous state or the complete new operation, never an intermediate file tree. |
| SRV-007 | P0 | The server shall serialize commits per drive and enforce expected version plus idempotency. | Concurrent stale writes conflict safely, and retrying a lost response produces one logical commit. |
| SRV-008 | P0 | Upload bodies shall enter through Leither's configured RPC endpoint and assemble in temporary-file storage outside the drive tree. | Negotiated bounded chunks use authoritative offsets; neither browser nor MApp buffers the complete file, and no partial object is visible. |
| SRV-009 | P0 | The single-owner household server shall deterministically resolve one File MiMei using mark `lifeDrive`. | Repeated calls under the same published application identity return the same drive MiMei; the username and AV1 domain do not change its storage identity. |
| SRV-010 | P1 | Optional metadata shall be introduced only for information the filesystem cannot represent and shall remain outside the fundamental path model. | Disabling or deleting rebuildable metadata does not prevent listing or reading the drive tree. |
| SRV-011 | P0 | Internal enrichment shall not block ordinary file storage or become hierarchy authority. | Disabling enrichment still permits correct browse, upload, download, rename, move, trash, restore, and export. |
| SRV-012 | P0 | Server errors and logs shall exclude secrets and private content. | Responses and logs contain request IDs and safe codes but no keys, tokens, private paths, plaintext filenames where protected, binary content, or raw exception objects. |

## 4. Drive Lifecycle

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| DRV-001 | P0 | The service shall open the owner's existing deterministic drive or create it once. | Repeating open/create returns the same drive `mid`. |
| DRV-002 | P0 | A newly created drive shall be an ordinary empty File MiMei directory. | It can immediately accept a directory or file without creating a catalog, root object, or schema file. |
| DRV-003 | P0 | The client shall display drive owner, node, capacity, current `last` version, and protection state. | Values match the authoritative service response. |
| DRV-004 | P0 | Only the authoritative write node shall accept normal mutations. | A write sent to a replica returns the authoritative-node information and does not alter the replica. |
| DRV-005 | P1 | The owner shall export all readable files and directories. | Export reconstructs the hierarchy without proprietary database or catalog decoding. |
| DRV-006 | P2 | Optional sidecar metadata shall be versioned independently if introduced later. | Unknown optional metadata never blocks ordinary file reads or exports. |

## 5. Folder Browsing

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| BRW-001 | P0 | The client shall list direct children of root and nested folders. | Results contain canonical path, kind, display name, size where available, and preview state. |
| BRW-002 | P0 | Folder listing shall support cursor pagination. | Large folders load incrementally without duplicates or missing items in an unchanged version. |
| BRW-003 | P0 | The user shall sort by name, modified time, size, and type. | All clients produce equivalent ordering for the same committed data and locale rules. |
| BRW-004 | P0 | The client shall provide list and grid views. | The selected presentation persists per device without changing stored drive data. |
| BRW-005 | P0 | Navigation shall preserve folder history. | Back returns to the previous folder and restores scroll position when practical. |
| BRW-006 | P0 | Manual refresh shall compare the current drive version and apply changes. | New committed paths appear without clearing or reinstalling the client. |
| BRW-007 | P0 | The client shall display loading, empty, offline, error, and degraded states. | No state is represented as a permanently spinning blank screen. |
| BRW-008 | P1 | Multi-selection shall support valid batch operations. | Invalid mixed selections disable unsupported actions and explain why. |
| BRW-009 | P1 | Object details shall expose technical identifiers through an advanced section. | Normal users see useful metadata; support users can copy canonical path, drive `mid`, and version. |

## 6. Folder and Object Management

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| OBJ-001 | P0 | The owner shall create a folder with a valid sibling-unique name. | The committed folder appears once at its canonical path. |
| OBJ-002 | P0 | The owner shall rename a file or folder. | The directory entry moves to the new canonical path and its bytes remain unchanged. |
| OBJ-003 | P0 | The owner shall move an object to another folder. | The committed tree contains the object only at the new canonical path. |
| OBJ-004 | P0 | The service shall reject a move into the object itself or its descendant. | The original tree remains unchanged and a cycle error is returned. |
| OBJ-005 | P1 | The owner shall copy a file or folder. | The copy has a new canonical path and the source remains unchanged. |
| OBJ-006 | P0 | Name collision handling shall offer replace, keep both, or cancel where valid. | The selected behavior is committed deterministically across all clients. |
| OBJ-007 | P0 | Mutations shall carry expected base version and idempotency key. | Retrying the same request does not create duplicate objects or commits. |
| OBJ-008 | P0 | A successful logical mutation shall create one coherent new `last`. | Readers see the entire resulting directory-tree change in one File-MiMei commit. |

## 7. Upload Requirements

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| UPL-001 | P0 | Clients shall import one or multiple files from platform-native pickers. | Each selected readable file enters the transfer queue. |
| UPL-002 | P0 | The Files page shall accept dropped files and folder trees into the current folder without opening the upload dialog. | Dropped files begin uploading immediately; dropped directories are created in depth order and preserve their relative hierarchy. |
| UPL-003 | P0 | Upload shall use bounded binary chunks through Leither with negotiated chunk size and authoritative offsets. | A file larger than available memory is written incrementally without a second listener or whole-file buffering. |
| UPL-004 | P0 | Private payload shall be encrypted before entering distributed storage. | Stored payload bytes do not contain the original plaintext. |
| UPL-005 | P1 | A later resumable-transfer extension shall expose authoritative received ranges. | When enabled, a restarted client continues from acknowledged data rather than restarting unnecessarily. |
| UPL-006 | P0 | The client shall show item and aggregate progress. | Progress does not report 100% until data transfer and verification complete. |
| UPL-007 | P0 | The user shall cancel an upload. | Transfer stops, temporary state becomes eligible for cleanup, and no visible object is committed. |
| UPL-008 | P0 | Transient failures shall retry with bounded backoff. | Retryable errors recover without unbounded rapid requests. |
| UPL-009 | P0 | Completion shall verify length and integrity before commit. | Corrupt or incomplete data fails without entering the committed tree. |
| UPL-010 | P0 | Commit shall attach the completed temporary file at its canonical `/appDrive` path, flush the tree once, and assign the root with `MFSetCid`. | Readers see either the prior tree or the complete uploaded file in `last`. |
| UPL-011 | P0 | Upload result shall expose local commit completion without implying publication. | A completed transfer is described as stored on the owner's Leither node; no publication or replica state is scheduled. |
| UPL-012 | P1 | Mobile transfers shall continue in the background where the OS permits. | Background suspension does not corrupt state; work resumes when permitted. |
| UPL-013 | P1 | The queue shall use configurable bounded concurrency. | Starting many files does not open an unbounded number of network streams. |
| UPL-014 | P0 | Web shall dismiss the upload-preparation dialog after submission and continue the transfer through the background queue. | A toast directs the user to Transfers and warns against closing the page for a large active upload; reloading or closing an active upload invokes the browser's standard warning. |

## 8. Download, Offline Availability, and Preview

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| DWN-001 | P0 | Download shall support byte ranges and resume. | An interrupted large download continues from verified completed ranges. |
| DWN-002 | P0 | Download shall verify ciphertext before or during decryption and verify every authenticated plaintext chunk and declared final length. | Corrupted content is not presented as a successful download. |
| DWN-003 | P0 | The user shall export a decrypted copy to a platform-selected destination. | Every authenticated chunk is written in order and the exported length matches object metadata. |
| DWN-004 | P0 | Common image, video, audio, text, and PDF types shall preview through supported platform facilities. | Supported files open without requiring a permanent decrypted duplicate. |
| DWN-005 | P0 | Unsupported preview types shall offer metadata and open/export actions. | Unsupported content does not produce a blank or broken preview. |
| DWN-006 | P1 | iOS and Android shall mark selected files for offline use. | The file opens without network after a successful verified download. |
| DWN-007 | P0 | Decrypted temporary files shall be protected and removed after their authorized lifecycle. | Sign-out and expiration remove preview/export temporaries controlled by the app. |
| DWN-008 | P0 | The user shall cancel or retry a download. | State transitions are reflected in the transfer center and no corrupt final file remains. |

## 9. Trash, Purge, and Recovery

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| TRS-001 | P0 | Normal delete shall move objects to trash. | The object disappears from its folder and appears in trash after one commit. |
| TRS-002 | P0 | Trash shall retain the original path and name through a reversible filesystem convention. | The restore destination can be reconstructed after client cache deletion without a catalog. |
| TRS-003 | P0 | Restore shall return an object to its original parent when valid. | The object reappears at its restored canonical path and the trash entry is resolved. |
| TRS-004 | P0 | Restore shall allow another destination if the original parent is unavailable. | The object is restored once under the chosen parent. |
| TRS-005 | P0 | Purge shall require explicit destructive confirmation. | Cancel leaves the object and retained versions unchanged. |
| TRS-006 | P0 | Purge shall remove the visible object and eligible references in a new backup. | The object is absent from the new tree and prior retained versions remain governed by retention policy. |
| TRS-007 | P1 | The owner shall empty trash as a batch operation. | Partial failure reports per-object outcomes without claiming complete success. |

## 10. Search

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| SRC-001 | P0 | Search shall match file and folder display names. | Matching is consistent across platforms for the defined normalization rules. |
| SRC-002 | P1 | Search shall filter by object kind and modified-date range. | Combined filters return only matching objects. |
| SRC-003 | P0 | Results shall show containing-folder context. | Selecting a result can open its location or preview. |
| SRC-004 | P0 | Search indexes shall be rebuildable and non-authoritative. | Deleting the index affects performance temporarily but not correctness. |
| SRC-005 | P1 | Search shall update after committed changes. | A renamed or trashed object no longer appears under stale metadata after synchronization. |

## 11. Synchronization and Conflicts

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| SYN-001 | P0 | Clients shall record the last observed committed drive version. | Reconnection requests only required changes or a fresh snapshot. |
| SYN-002 | P0 | The service shall provide changes after a known version or require snapshot refresh. | Clients can recover even when incremental history was pruned. |
| SYN-003 | P0 | Cache updates shall be applied atomically for one committed version. | UI does not combine half of two drive versions. |
| SYN-004 | P0 | Ordinary metadata mutation shall require connectivity in Phase I. | Offline attempts remain unapplied and clearly indicate network requirement. |
| SYN-005 | P0 | Transfer sessions may wait for network and resume. | Waiting work retains its destination and session identity. |
| SYN-006 | P0 | Stale mutations shall return structured conflict information. | The client can show local intent and current remote state. |
| SYN-007 | P0 | File-content conflicts shall preserve both versions when automatic rebase is unsafe. | Neither payload is discarded and the conflict is visibly named. |
| SYN-008 | P1 | Non-conflicting operations may be rebased automatically. | The operation result records the actual base and resulting version. |

## 12. Private Storage and Health

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| HLT-001 | P0 | The service shall expose node reachability, version, identity, and storage capacity. | Settings displays current values or a timestamped unavailable state. |
| HLT-002 | P0 | The service shall explicitly report the drive distribution policy as private-local. | Health and capabilities report that the drive is neither published nor provider-advertised. |
| HLT-003 | P0 | The owner shall view the configured node-wide Leither `StorageMax` limit. | Settings explains that the value covers all data on the active Leither node, reads `ds/config`, and exposes neither its path nor other configuration values. |
| HLT-004 | P0 | The owner shall change `StorageMax` in whole decimal gigabytes. | The server validates the value, changes only `Datastore.StorageMax` using an atomic local file replacement, and returns a restart-required state. |
| HLT-005 | P0 | Storage-limit management shall require native owner authorization. | An expired, missing, or non-owner SID cannot read or modify the node capacity setting. |
| HLT-006 | P0 | LifeDrive shall not restart Leither or the server from a browser request. | After saving, the UI tells the physical node owner to restart the Leither service through its existing service manager, or restart the server, to apply the new limit. |

## 13. MiMei Version Recovery

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| VER-001 | P1 | The owner shall list retained MiMei versions. | Each entry includes version, timestamp, and available operation summary. |
| VER-002 | P1 | A retained version shall be inspectable read-only. | Inspection cannot mutate `cur` or `last`. |
| VER-003 | P1 | Restore shall require explicit destructive confirmation; a future authenticated mode shall also require fresh proof. | Accidental single-tap restoration is impossible. |
| VER-004 | P1 | Restore shall copy selected history into `cur` and then create a new backup. | The restored state becomes a new latest version without erasing earlier history. |
| VER-005 | P2 | Per-file historical extraction may be offered without per-file merge. | Extraction creates a copy and does not rewrite history. |

## 14. Security and Privacy

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| SEC-001 | P0 | Network traffic shall use an authenticated secure transport. | Clients reject invalid server identity according to deployment policy. |
| SEC-002 | P0 | Encryption keys shall use platform-protected storage. | Ordinary application storage does not contain raw long-term secrets. |
| SEC-003 | P0 | Logs shall exclude plaintext content, credentials, keys, and decrypted filenames where policy marks them sensitive. | Diagnostic export passes secret-field inspection. |
| SEC-004 | P0 | Canonical paths shall be normalized and confined to the drive root. | Traversal, NUL, and path-separator injection cannot address data outside `lifeDrive`. |
| SEC-005 | P0 | Decrypted cache and temporary files shall follow expiration and explicit cleanup. | Removed temporary material cannot be reopened by the client. |
| SEC-006 | P0 | Destructive actions shall require explicit confirmation; future authenticated deployments may additionally require fresh proof. | Purge and version restore cannot occur from an accidental single action. |
| SEC-007 | P2 | Active-device visibility and revocation are deferred until device authentication exists. | The Phase I UI makes no unsupported revocation claim. |
| SEC-008 | P0 | Each deployment shall use its configured Leither author key file. | The server never assumes the filename is `gen8.key`, and clients never supply a key path. |
| SEC-009 | P0 | Owner key files shall remain outside MiMei, repositories, logs, diagnostics, and client requests. | Secret inspection finds no owner key or key bytes in those locations. |
| SEC-010 | P0 | POSIX key files shall require mode `0600` and a non-shared location outside explicit development override. | Unsafe permissions prevent privileged production startup. |
| SEC-011 | P0 | The owner signing key shall not be used directly for payload encryption. | File objects use independently generated data keys and wrapped-key envelopes. |
| SEC-012 | P0 | The product shall disclose the native single-owner boundary and physical-node limitations. | UI and diagnostics identify native Leither owner authentication without claiming device proof, delegated access, or protection from the node administrator. |

## 15. Accessibility, Localization, and Usability

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| UX-001 | P0 | All user-visible text shall be localizable. | English and Simplified Chinese can be selected without rebuilding the app. |
| UX-002 | P0 | Primary actions shall be accessible by screen readers and keyboard where applicable. | Platform accessibility inspection identifies names, roles, and states. |
| UX-003 | P0 | Text and controls shall support platform text scaling without hiding critical actions. | Largest supported accessibility sizes remain operable. |
| UX-004 | P0 | Status shall not be communicated by color alone. | Transfer and health states include iconography and text. |
| UX-005 | P0 | Destructive actions shall name the affected object and consequence. | Confirmation distinguishes trash from permanent purge. |
| UX-006 | P1 | Dates, sizes, sorting, and plural forms shall follow locale rules. | The same stored values render appropriately in English and Chinese locales. |

## 16. Operational Requirements

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| OPS-001 | P0 | Every request shall carry a traceable operation/request ID without exposing secrets. | Client and service logs can correlate a failed operation. |
| OPS-002 | P0 | API errors shall include stable code, localization key, retryability, and optional safe detail. | All clients make the same retry decision for the same code. |
| OPS-003 | P0 | Temporary uploads shall expire and be cleaned without deleting committed payloads. | Cleanup removes abandoned sessions only. |
| OPS-004 | P1 | The service shall expose metrics for transfer failures, local commit failures, and datastore-capacity pressure. | Operators can distinguish storage, network, and client failure classes without publishing drive state. |
| OPS-005 | P1 | Unknown fields in API envelopes or optional sidecars shall be safely ignored according to their version rules. | An older compatible reader does not damage the direct filesystem tree. |

## 17. Cross-Platform Release Scenarios

These scenarios must behave consistently on all applicable clients:

1. Sign in, open the same drive, and list the same root objects.
2. Upload on iOS, refresh web, and download the same verified bytes.
3. Rename on web, refresh Android, and observe the same content at the new canonical path.
4. Interrupt an Android upload, restart, resume, and commit one object.
5. Move a folder on one client while another holds a stale version; preserve both user intent and current data.
6. Trash on one client and restore on another.
7. Approach the configured local storage limit; show capacity pressure without hiding committed files.
8. Clear each client cache and rebuild from the same `last` version.
9. Interrupt connectivity during a transfer and continue safely from acknowledged ranges.
10. Inspect and restore a retained MiMei version without erasing later history.
11. Revoke a delegated Modify grant during upload and confirm that no object commits.
12. Give one principal View without Modify, Publish, or Delete and confirm all four decisions independently.
13. Upload through the Vue client, verify one File-type MiMei commit through LifeDriveServerApp, and download byte-identical content through a second client.
14. Reconstruct the complete visible hierarchy from File MiMei directory listing without consulting a catalog.

## 18. Traceability

Implementation tasks, server entries, API operations, UI screens, and data schemas should cite the relevant requirement IDs. A feature is not complete when only one client implements it; Phase I parity requires equivalent behavior on Vue web, Swift/UIKit iOS, and Kotlin Android unless this document explicitly states a platform exception. All privileged parity scenarios pass through the same LifeDriveServerApp contract.
