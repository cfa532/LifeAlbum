# LifeDrive Phase I Functional Requirements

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
| INV-002 | P0 | Every logical object has a stable object ID independent of name and location. | Rename and move do not change the object ID. |
| INV-003 | P0 | The committed `last` tree is the normal read authority. | A client never presents an uncommitted `cur` change as committed content. |
| INV-004 | P0 | Directory nesting is the authoritative parent-child relationship. | Rebuilding metadata from the tree yields one parent for every non-root object. |
| INV-005 | P0 | Incomplete uploads remain outside the committed MiMei tree. | Process termination during upload creates no visible partial object. |
| INV-006 | P0 | Local commit, publication, and replica completion are distinct states. | UI and API never describe a locally committed but unreplicated upload as fully protected. |
| INV-007 | P0 | Client caches are disposable. | Clearing a client cache and reconnecting reconstructs the same committed drive view. |
| INV-008 | P0 | Stale writes do not silently overwrite new state. | A mutation with an obsolete base version returns conflict or produces an explicit conflict copy. |
| INV-009 | P0 | Privileged client operations pass through LifeDriveServerApp. | No foreground client invokes a raw Leither command, `lapi` function, or owner key path. |
| INV-010 | P0 | Inoku remains a standalone cloud-drive UI. | Normal navigation and file-management flows do not depend on event, timeline, topic, theme, or another application's concepts. |

## 3. Connection, Identity, and Devices

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| AUTH-001 | P0 | The client shall connect to a manually entered or previously saved Leither node. | A valid node can be reached and its identity and version displayed. |
| AUTH-002 | P0 | The client shall reject an incompatible node or API contract. | The user sees an actionable compatibility error before login. |
| AUTH-003 | P0 | Trusted bootstrap shall verify the configured owner key and register the first application device key; normal login shall prove that device key. | A server-held owner key alone cannot create a remote client session, and no private key bytes are sent or returned. |
| AUTH-004 | P0 | First connection shall show the node identity, owner public identity, and active security backend before authorization. | The user confirms all three and a later unexpected change blocks connection. |
| AUTH-005 | P0 | The service shall register an application device ID and public key under the current principal. | The device appears in the owner's device list without claiming native Leither device authorization. |
| AUTH-006 | P0 | Compatibility sessions shall refresh through current proof or request reauthentication without losing transfer state. | An expired session pauses protected work and continues only after successful proof. |
| AUTH-007 | P0 | Sign-out shall remove decrypted cache data, session secrets, and temporary files. | A signed-out user cannot browse cached private filenames or open decrypted content. |
| AUTH-008 | P1 | The owner shall list and revoke registered devices and their compatibility sessions. | A revoked device cannot start a new authorized request. |
| AUTH-009 | P1 | The client shall remember multiple node profiles without mixing their caches or credentials. | Switching profiles shows only data belonging to the selected identity and node. |
| AUTH-010 | P0 | A new owner device shall require approval by an active owner device or another trusted local bootstrap. | An unknown device cannot self-register through an unauthenticated network request. |

### 3.1 Interim Access Rights

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| ACC-001 | P0 | All protected operations shall pass through `SecurityCompat`. | No client route or background worker invokes a privileged Leither operation directly. |
| ACC-002 | P0 | The service shall use stable rights named View, Modify, Publish, Delete, and Manage Access. | No client behavior depends on temporary numeric Leither right values. |
| ACC-003 | P0 | Rights shall be scoped by stable drive, folder, file, or MiMei ID. | Renaming an object does not alter its grant and a client path cannot broaden scope. |
| ACC-004 | P0 | Modify shall not imply Publish, Delete, or Manage Access. | Each independent denied action remains denied for a Modify-only principal. |
| ACC-005 | P0 | Delete shall move to trash; permanent purge shall additionally require `allow_purge`, fresh proof, and policy approval. | A Delete-only grant without `allow_purge` cannot permanently purge content. |
| ACC-006 | P0 | Every delegated decision shall validate grant signature, time, scope, rights, issuer, and revocation. | A malformed, expired, future, revoked, or out-of-scope grant fails closed. |
| ACC-007 | P0 | Long-running mutations shall recheck authorization immediately before commit. | Revoking Modify during upload prevents the upload from entering a backup. |
| ACC-008 | P0 | Compatibility grants and revocations shall be committed JSON records. | Cache deletion reconstructs the same access-policy state from MiMei. |
| ACC-009 | P0 | Every privileged operation shall cite the backend, principal, device, grants, action, resource IDs, and decision in a secret-free audit record. | A decision can be explained without exposing key or session material. |
| ACC-010 | P0 | The trusted executor shall map application actions to an allowlist of Leither operations and a fixed owner key handle. | Requests cannot supply raw commands, arguments, or key paths. |
| ACC-011 | P1 | Delegated rights shall remain feature-flagged until key-proof and recipient-key delivery gates pass. | A deployment lacking either capability exposes owner-only mode. |
| ACC-012 | P1 | The security backend shall be replaceable by versioned native Leither enforcement. | Clients and business operations do not change when the backend switches. |

### 3.2 LifeDriveServerApp

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| SRV-001 | P0 | The server shall run as a Leither application composed of plain JavaScript entry files. | A clean deployment runs without Node.js, npm, a package installation step, or a third-party runtime library. |
| SRV-002 | P0 | Each public entry shall accept structured `request` data and optional binary `args`, following the established MApp handler convention. | Metadata and binary chunks reach the handler without base64-encoding the entire file into JSON. |
| SRV-003 | P0 | Every entry shall return the versioned LifeDrive success/error envelope. | Web, iOS, and Android make the same retry and localization decision for the same server result. |
| SRV-004 | P0 | The server shall translate client intent into an allowlisted Leither operation. | A client-supplied command name, `lapi` symbol, key path, passport path, or numeric right is rejected. |
| SRV-005 | P0 | Authoritative server persistence shall use File-type MiMei and JSON/files only. | Source inspection and a clean-drive scenario contain no database-type MiMei or database-style `Get`, `Set`, hash, sorted-set, or list persistence. |
| SRV-006 | P0 | Normal reads shall use `last`; a logical mutation shall write complete `cur` state and create one backup. | Readers observe either the previous state or the complete new operation, never an intermediate file tree. |
| SRV-007 | P0 | The server shall serialize commits per drive and enforce expected version plus idempotency. | Concurrent stale writes conflict safely, and retrying a lost response produces one logical commit. |
| SRV-008 | P0 | Upload chunks shall use bounded binary arguments and temporary-file storage outside the drive tree. | A file larger than server memory uploads without whole-file buffering or a visible partial object. |
| SRV-009 | P0 | The server shall create and maintain a private internal catalog record for every committed file object. | Import facts survive cache deletion, rename, and move because the record is keyed by stable object ID. |
| SRV-010 | P1 | Internal catalog records shall preserve provenance, confidence, review state, and source revision for event, timeline, topic, theme, place, and people candidates. | A stale or low-confidence inference cannot be mistaken for a user-confirmed fact. |
| SRV-011 | P0 | Internal enrichment shall not block ordinary file storage or become hierarchy authority. | Disabling enrichment still permits correct browse, upload, download, rename, move, trash, restore, and export. |
| SRV-012 | P0 | Server errors and logs shall exclude secrets and private content. | Responses and logs contain request IDs and safe codes but no keys, tokens, private paths, plaintext filenames where protected, binary content, or raw exception objects. |

## 4. Drive Lifecycle

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| DRV-001 | P0 | The service shall open the owner's existing deterministic drive or create it once. | Repeating open/create returns the same drive `mid`. |
| DRV-002 | P0 | A newly created drive shall contain valid drive metadata, root object, system directories, and schema information. | Validation succeeds on committed version 1. |
| DRV-003 | P0 | The client shall display drive owner, node, capacity, current `last` version, and protection state. | Values match the authoritative service response. |
| DRV-004 | P0 | Only the authoritative write node shall accept normal mutations. | A write sent to a replica returns the authoritative-node information and does not alter the replica. |
| DRV-005 | P1 | The owner shall export all readable content and JSON metadata. | Export reconstructs the logical hierarchy without proprietary database decoding. |
| DRV-006 | P1 | Schema incompatibility shall block writes while permitting safe read/export when possible. | An older client cannot rewrite unknown newer schema data. |

## 5. Folder Browsing

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| BRW-001 | P0 | The client shall list direct children of root and nested folders. | Results contain stable IDs, kind, display name, size, modified time, and thumbnail state. |
| BRW-002 | P0 | Folder listing shall support cursor pagination. | Large folders load incrementally without duplicates or missing items in an unchanged version. |
| BRW-003 | P0 | The user shall sort by name, modified time, size, and type. | All clients produce equivalent ordering for the same committed data and locale rules. |
| BRW-004 | P0 | The client shall provide list and grid views. | The selected presentation persists per device without changing stored drive data. |
| BRW-005 | P0 | Navigation shall preserve folder history. | Back returns to the previous folder and restores scroll position when practical. |
| BRW-006 | P0 | Manual refresh shall compare the current drive version and apply changes. | New committed objects appear without a complete reinstall or sign-out. |
| BRW-007 | P0 | The client shall display loading, empty, offline, error, and degraded states. | No state is represented as a permanently spinning blank screen. |
| BRW-008 | P1 | Multi-selection shall support valid batch operations. | Invalid mixed selections disable unsupported actions and explain why. |
| BRW-009 | P1 | Object details shall expose technical identifiers through an advanced section. | Normal users see useful metadata; support users can copy object ID and version. |

## 6. Folder and Object Management

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| OBJ-001 | P0 | The owner shall create a folder with a valid sibling-unique name. | The committed folder appears once with a stable ID. |
| OBJ-002 | P0 | The owner shall rename a file or folder. | Only display metadata changes; object ID and payload identity remain stable. |
| OBJ-003 | P0 | The owner shall move an object to another folder. | The committed tree has the same object ID under the new parent only. |
| OBJ-004 | P0 | The service shall reject a move into the object itself or its descendant. | The original tree remains unchanged and a cycle error is returned. |
| OBJ-005 | P1 | The owner shall copy a file or folder. | The copy has a new object ID and source provenance; the source remains unchanged. |
| OBJ-006 | P0 | Name collision handling shall offer replace, keep both, or cancel where valid. | The selected behavior is committed deterministically across all clients. |
| OBJ-007 | P0 | Mutations shall carry expected base version and idempotency key. | Retrying the same request does not create duplicate objects or commits. |
| OBJ-008 | P0 | A successful logical mutation shall create one operation record and one coherent new `last`. | Content and metadata are never split across visible versions. |

## 7. Upload Requirements

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| UPL-001 | P0 | Clients shall import one or multiple files from platform-native pickers. | Each selected readable file enters the transfer queue. |
| UPL-002 | P0 | Web shall support drag-and-drop into the current folder. | Dropped files are queued for the visible destination after confirmation when needed. |
| UPL-003 | P0 | Upload shall be chunked and streamed. | Memory use remains bounded while uploading a file larger than available memory. |
| UPL-004 | P0 | Private payload shall be encrypted before entering distributed storage. | Stored payload bytes do not contain the original plaintext. |
| UPL-005 | P0 | The service shall expose authoritative received ranges for resumption. | A restarted client continues from acknowledged data rather than restarting unnecessarily. |
| UPL-006 | P0 | The client shall show item and aggregate progress. | Progress does not report 100% until data transfer and verification complete. |
| UPL-007 | P0 | The user shall cancel an upload. | Transfer stops, temporary state becomes eligible for cleanup, and no visible object is committed. |
| UPL-008 | P0 | Transient failures shall retry with bounded backoff. | Retryable errors recover without unbounded rapid requests. |
| UPL-009 | P0 | Completion shall verify length and integrity before commit. | Corrupt or incomplete data fails without entering the committed tree. |
| UPL-010 | P0 | Commit shall attach payload, object JSON, and operation record in one backup. | Readers see either the prior state or the complete uploaded object. |
| UPL-011 | P0 | Upload result shall expose committed, published, and replicated state independently. | A degraded result remains visible in transfer and health UI. |
| UPL-012 | P1 | Mobile transfers shall continue in the background where the OS permits. | Background suspension does not corrupt state; work resumes when permitted. |
| UPL-013 | P1 | The queue shall use configurable bounded concurrency. | Starting many files does not open an unbounded number of network streams. |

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
| TRS-002 | P0 | Trash shall retain original parent, name, deletion time, and actor. | The information is available after client cache deletion. |
| TRS-003 | P0 | Restore shall return an object to its original parent when valid. | The same object ID reappears and the tombstone is resolved. |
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

## 12. Publication, Providers, and Health

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| HLT-001 | P0 | The service shall expose node reachability, version, identity, and storage capacity. | Settings displays current values or a timestamped unavailable state. |
| HLT-002 | P0 | Every committed mutation shall schedule publication. | A publication failure produces degraded state and retry work. |
| HLT-003 | P0 | The service shall expose approved provider count and replica-policy satisfaction. | The client can distinguish protected from under-replicated content. |
| HLT-004 | P1 | Replica repair shall retry or request another approved provider. | Loss of one replica moves health to degraded and repair can return it to protected. |
| HLT-005 | P0 | Health errors shall not roll back a valid local commit automatically. | The committed version remains readable while distribution retries. |
| HLT-006 | P1 | The user shall manually retry failed publication or replication. | Retry updates the existing operation rather than creating a duplicate file mutation. |

## 13. MiMei Version Recovery

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| VER-001 | P1 | The owner shall list retained MiMei versions. | Each entry includes version, timestamp, and available operation summary. |
| VER-002 | P1 | A retained version shall be inspectable read-only. | Inspection cannot mutate `cur` or `last`. |
| VER-003 | P1 | Restore shall require reauthentication and explicit confirmation. | Accidental single-tap restoration is impossible. |
| VER-004 | P1 | Restore shall copy selected history into `cur` and then create a new backup. | The restored state becomes a new latest version without erasing earlier history. |
| VER-005 | P2 | Per-file historical extraction may be offered without per-file merge. | Extraction creates a copy and does not rewrite history. |

## 14. Security and Privacy

| ID | Priority | Requirement | Acceptance |
|---|---|---|---|
| SEC-001 | P0 | Network traffic shall use an authenticated secure transport. | Clients reject invalid server identity according to deployment policy. |
| SEC-002 | P0 | Encryption keys shall use platform-protected storage. | Ordinary application storage does not contain raw long-term secrets. |
| SEC-003 | P0 | Logs shall exclude plaintext content, credentials, keys, and decrypted filenames where policy marks them sensitive. | Diagnostic export passes secret-field inspection. |
| SEC-004 | P0 | Physical object paths shall use opaque stable IDs. | A storage listing does not reveal human filenames. |
| SEC-005 | P0 | Decrypted cache and temporary files shall follow sign-out and expiration cleanup. | A new unauthenticated session cannot open earlier decrypted material. |
| SEC-006 | P0 | Destructive and key-affecting actions shall require fresh authorization when risk warrants it. | Device revocation, purge, and version restore cannot rely indefinitely on a stale session. |
| SEC-007 | P1 | The user shall see and revoke active devices. | Revocation invalidates future access and updates audit records. |
| SEC-008 | P0 | Each owner shall use a distinct configured Leither key file. | Two customer drives never resolve to one shared authority key. |
| SEC-009 | P0 | Owner key files shall remain outside MiMei, repositories, logs, diagnostics, and client requests. | Secret inspection finds no owner key or key bytes in those locations. |
| SEC-010 | P0 | POSIX key files shall require mode `0600` and a non-shared location outside explicit development override. | Unsafe permissions prevent privileged production startup. |
| SEC-011 | P0 | The owner signing key shall not be used directly for payload encryption. | File objects use independently generated data keys and wrapped-key envelopes. |
| SEC-012 | P0 | The product shall disclose Compatibility Security and its bypass limitations. | UI and diagnostics do not claim native decentralized enforcement. |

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
| OPS-004 | P1 | The service shall expose metrics for transfer failures, commit failures, publication delay, and replica degradation. | Operators can distinguish storage, network, and client failure classes. |
| OPS-005 | P0 | Unknown JSON fields shall be preserved or safely ignored according to schema rules. | An older compatible reader does not erase newer extension data. |

## 17. Cross-Platform Release Scenarios

These scenarios must behave consistently on all applicable clients:

1. Sign in, open the same drive, and list the same root objects.
2. Upload on iOS, refresh web, and download the same verified bytes.
3. Rename on web, refresh Android, and retain the same object ID.
4. Interrupt an Android upload, restart, resume, and commit one object.
5. Move a folder on one client while another holds a stale version; preserve both user intent and current data.
6. Trash on one client and restore on another.
7. Lose a provider after local commit; show degraded state without hiding the file.
8. Clear each client cache and rebuild from the same `last` version.
9. Expire authentication during a transfer and continue safely after reauthentication.
10. Inspect and restore a retained MiMei version without erasing later history.
11. Revoke a delegated Modify grant during upload and confirm that no object commits.
12. Give one principal View without Modify, Publish, or Delete and confirm all four decisions independently.
13. Upload through the Vue client, verify one File-type MiMei commit through LifeDriveServerApp, and download byte-identical content through a second client.
14. Rename and move an object, then verify that its private catalog record retains the same object ID without adding timeline or theme controls to the normal UI.

## 18. Traceability

Implementation tasks, server entries, API operations, UI screens, and data schemas should cite the relevant requirement IDs. A feature is not complete when only one client implements it; Phase I parity requires equivalent behavior on Vue web, Swift/UIKit iOS, and Kotlin Android unless this document explicitly states a platform exception. All privileged parity scenarios pass through the same LifeDriveServerApp contract.
