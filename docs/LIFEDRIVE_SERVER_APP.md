# LifeDrive Server Application Design

**Status:** Phase I architecture baseline  
**Component name:** LifeDriveServerApp  
**Runtime:** Leither application server  
**Language:** Plain JavaScript supported directly by the Leither MApp runtime  
**Dependencies:** No third-party libraries, packages, frameworks, or runtime module loader  
**Storage:** File-type MiMei only

## 1. Purpose

LifeDrive needs a server application between the web, iOS, and Android clients and the Leither storage node. The server is not an optional administrative tool. It is the authoritative foreground-service boundary for Phase I.

LifeDriveServerApp follows the proven structural model of TweetBackendApp:

- One plain JavaScript file for each callable server entry.
- Each entry receives Leither-provided `request` and `args` values and returns a JSON-compatible result.
- Binary transfer data travels through `args`; request metadata remains in `request`.
- Server entries call the built-in `lapi` surface directly.
- Entries may compose other application entries through Leither's application-call mechanism.
- Logging uses Leither's built-in debug and error facilities.
- Deployment uses the Leither application lifecycle rather than a separate Node.js service.

TweetBackendApp is a structural precedent, not a storage precedent. Its database-style MiMei calls must not be copied into LifeDrive. LifeDriveServerApp uses File-type MiMei and file APIs exclusively for authoritative data.

## 2. Product Boundary

Inoku is designed and presented as a standalone cloud drive. Its user interface must be complete and understandable without referring to another product.

The server still preserves useful internal metadata about stored material, including capture time, event candidates, timeline placement, topics, themes, places, and other future enrichment signals. This metadata is:

- Private implementation data, not a visible product dependency.
- Stored as encrypted JSON files in the owner's File-type MiMei.
- Addressed by stable LifeDrive object ID.
- Updated as files are imported or their known facts change.
- Preserved across rename and move operations.
- Exportable with the drive and safe for future authorized consumers.
- Excluded from normal Files, Search, Transfers, and Trash UI unless a standalone LifeDrive feature later needs it.

The drive remains useful even when no enrichment process is enabled. A minimal catalog envelope with objective import facts is written as part of the normal file commit; optional enrichment may fail or be disabled without blocking the file operation. Neither form of metadata becomes the authority for the directory hierarchy.

## 3. System Position

```text
Inoku clients
Vue web | Swift/UIKit iOS | Kotlin Android
                         |
              versioned LifeDrive API
                         |
LifeDriveServerApp inside Leither
request validation | SecurityCompat | drive operations | transfers
commit serialization | internal metadata | publish/replica coordination
                         |
                  built-in lapi
                         |
Leither node
File-type MiMei | versions | IPFS | publication | providers
```

Clients never invoke privileged Leither operations directly. They express user intent through the LifeDrive API. The server validates identity, rights, object scope, version, and idempotency before translating that intent into an allowlisted Leither operation.

## 4. Server Responsibilities

LifeDriveServerApp owns:

- API version negotiation and request validation.
- Request IDs, stable error codes, and safe diagnostic logging.
- Trusted node bootstrap and the `SecurityCompat` boundary.
- Device challenge, proof, session issuance, refresh, and revocation.
- Drive discovery, deterministic creation, and authoritative-node routing.
- Reads from committed `last` state.
- Serialized mutations against `cur` followed by one logical backup.
- Folder and file operations using stable object IDs.
- Upload-session allocation, chunk acceptance, resumption, verification, and commit.
- Download information and verified range delivery.
- Trash, restore, purge, and version recovery orchestration.
- Publication, provider, replica, and protection-state reporting.
- Operation records, idempotency records, and internal metadata maintenance.
- Schema compatibility, migration gating, and complete export.

The server does not own:

- Platform UI or navigation.
- Client-side list/grid preferences.
- Native background-execution scheduling.
- Authoritative search databases.
- A user-visible timeline, event organizer, or thematic browsing experience.
- Direct custody of client device private keys.

## 5. Runtime and Source Rules

### 5.1 Plain JavaScript Only

The deployed server source uses the JavaScript language and global functions supplied by the Leither MApp runtime. It must not require npm, Node.js, TypeScript compilation, a web framework, an ORM, or third-party cryptography, validation, logging, or utility packages.

Small first-party helpers may be repeated where necessary, but security decisions must remain centralized. Shared security and routing decisions should be invoked through narrowly scoped internal server entries so that one rule does not diverge across dozens of public handlers.

### 5.2 Entry Shape

Every callable file follows one conceptual shape:

```text
immediately invoked handler(request, args)
  -> normalize request
  -> validate API version and fields
  -> authenticate and authorize
  -> perform one bounded operation
  -> return standard result
  -> sanitize and log failures
```

Entrypoint names use lower snake case, matching the TweetBackendApp convention. Public and internal entries are explicitly separated in the application manifest or deployment configuration. A client cannot turn an internal helper into arbitrary code execution.

### 5.3 Standard Response

All new LifeDrive entries use one response contract from the first version:

```json
{
  "success": true,
  "api_version": "v1",
  "request_id": "req_...",
  "server_time": "2026-08-22T00:00:00.000Z",
  "data": {}
}
```

A failure returns `success: false` and an `error` object containing a stable code, localization key, retryability, and optional safe details. It never returns raw key material, private paths, stack traces, plaintext metadata, or a serialized exception object.

### 5.4 Application Packaging and Publication

The Leither deployment name is `lifeDrive`. The current server layout is:

```text
/home/pi/demo/                 Leither server root
  lifeDrive/                   uploaded application source files
  lifeDrive.sh                 operator-controlled deployment script
```

The operator performs the application lifecycle in a fixed order:

```text
request MiMei service
  -> upload application directory (`lapp uploadapp lifeDrive`)
  -> back up application (`lapp backup -a lifeDrive`)
  -> capture the appId created by backup
  -> publish that appId (`mimei publish --mid <appId>`)
```

Copying the directory and running `uploadapp` do not themselves create the application `appId`. The successful `lapp backup` operation creates it. The publish command must use the `appId` returned by that backup operation. The deployment script keeps the value explicit so an operator can inspect and update it before publication.

Application backup packages the executable server application. It must not be confused with the File-type MiMei backup used later by a running LifeDrive entry to commit a user's drive mutation. The two operations share the word “backup” but have different subjects, identifiers, and correctness boundaries.

The deployment script and all application entries may be versioned. Private keys, certificates, passports, and other deployment credentials may not be stored in the application directory or source repository.

## 6. File-Type Storage Rules

### 6.1 Mandatory Boundary

LifeDriveServerApp must not create or use database-type MiMei for drives, users, sessions, metadata, operations, search, or queues. Database-oriented `Get`, `Set`, hash, sorted-set, or list calls used by TweetBackendApp are not part of the LifeDrive persistence design.

The server uses the File-type operations corresponding to Leither's `mimei` and `files` command families:

- Create and open File-type MiMei.
- Read and list committed files and directories.
- Create directories and attach files to `cur`.
- Copy, move, and remove file-tree entries.
- Back up `cur` to create the next `last` version.
- Inspect, restore, release, and retain versions.
- Publish, provide, discover, and synchronize MiMei state.

Exact JavaScript `lapi` names are confirmed against the installed Leither runtime during the server foundation spike. Those names remain inside a small first-party Leither adapter so the public API and business rules do not depend on an unstable low-level symbol.

### 6.2 Read and Write Authority

- Normal reads use `last` or an explicitly requested immutable version.
- Mutations open the authoritative drive's `cur` state.
- One server mutation writes every related object, operation, and metadata file before one backup.
- The server never exposes incomplete `cur` content as committed data.
- Publication and replication occur after backup and are reported independently.

### 6.3 Single Writer

One Leither node is the authoritative writer for each drive in Phase I. The server serializes commits per drive. Every mutation carries the expected committed version and an idempotency key.

If the expected version is stale, the server either performs a defined safe rebase or returns a structured conflict. It does not silently overwrite newer state. If a response is lost after backup, a retry resolves the prior operation by idempotency key rather than committing it twice.

## 7. Transfer Design

### 7.1 Upload

1. The client asks the server to create an upload session for a destination folder and proposed file metadata.
2. The server validates name, rights, quota, expected drive version, and object scope.
3. The server allocates a stable file object ID and a Leither temporary file outside the MiMei tree.
4. The client sends bounded binary chunks in `args` with session ID, offset, length, and chunk integrity information in `request`.
5. The server writes chunks at validated offsets and reports authoritative received ranges.
6. Completion verifies size and integrity before attaching anything to the visible tree.
7. The server writes the payload, `object.json`, operation record, idempotency record, and initial internal metadata record into `cur`.
8. One backup commits the complete object.
9. Publication and replica work continue as separate observable states.

An abandoned or corrupt upload remains temporary and is removed by expiry policy. It never appears as a file in `last`.

### 7.2 Download

The server authorizes the stable object ID against a committed version, resolves the payload, and supports bounded range reads. The API provides declared length, media type, integrity data, and content disposition separately from the bytes. Decryption occurs on the authorized client whenever the active encryption profile permits it.

## 8. Initial Entry Catalog

The first server application should expose these entry groups. Names are illustrative but become stable once the v1 contract is frozen.

### System and session

- `health`
- `server_capabilities`
- `session_connect`
- `session_begin_device_challenge`
- `session_complete_device_proof`
- `session_refresh`
- `session_logout`
- `device_register`
- `device_list`
- `device_revoke`

### Drive and objects

- `drive_open_or_create`
- `drive_get_state`
- `object_get`
- `object_list_children`
- `object_create_folder`
- `object_rename`
- `object_move`
- `object_copy`
- `object_trash`
- `object_restore`
- `object_purge`

### Transfers

- `upload_create_session`
- `upload_write_chunk`
- `upload_get_status`
- `upload_complete`
- `upload_cancel`
- `download_get_info`
- `download_read_range`

### Synchronization, recovery, and health

- `sync_get_changes`
- `sync_get_snapshot`
- `sync_get_status`
- `version_list`
- `version_inspect`
- `version_restore`
- `health_get_node`
- `health_get_replicas`

### Access

- `access_get_security_mode`
- `access_get_my_rights`
- `access_list_grants`
- `access_create_grant`
- `access_revoke_grant`

Delegated access entries remain feature-flagged until the security gates in `LIFEDRIVE_INTERIM_SECURITY.md` are satisfied.

## 9. Internal Metadata Tracking

Each stored object may have a private catalog record at:

```text
/.system/catalog/objects/<object-id>.json
```

The record tracks known facts and inferred candidates without changing the file object or its location in the drive. Its initial fields include:

- Original creation and modification times.
- Import time and import source.
- Capture time and time-zone confidence.
- Optional timeline sort range.
- Event candidates.
- Topic or tag candidates.
- Theme candidates.
- Place and people candidates when available.
- The source, algorithm/profile, confidence, and review state of every inference.
- The object revision from which the metadata was derived.

Facts supplied by the operating system are distinguished from inferred values. Low-confidence guesses are retained as candidates, not promoted to facts. A rename or move does not discard the catalog record because it is keyed by stable object ID. A payload replacement invalidates derivations tied to the earlier content identity.

Phase I creates and maintains the catalog envelope and objective import facts. Expensive media analysis and user-facing semantic experiences are later capabilities. The normal cloud-drive UI does not expose event, timeline, topic, or theme concepts.

## 10. Security Boundary

The server is the enforcement point for the temporary `SecurityCompat` backend:

- A configured key handle resolves to one owner's Leither key file outside the repository and MiMei.
- A client never supplies a key filename, raw command, passport path, or low-level right value.
- Possession of a server-side owner key does not authenticate a remote client.
- Normal clients prove registered device keys and receive short-lived sessions.
- Every protected entry authorizes the action and stable resource scope.
- Long-running mutations recheck authorization immediately before backup.
- Privileged Leither calls are allowlisted by server action.
- Audit records exclude secrets and are committed as JSON files.

The compatibility layer remains replaceable by native Leither security without changing the client API or storage operations.

## 11. Failure Model

- Validation, authentication, or authorization failure makes no storage change.
- Failure before backup leaves the prior `last` authoritative.
- Failure after backup but before response is reconciled through operation ID and idempotency key.
- Publication failure returns a committed but protection-pending result.
- A non-authoritative node does not accept a write merely because it has a replica.
- Unknown or newer schema blocks mutation but should allow safe read and export.
- Internal metadata failure is reported and queued for repair but does not invalidate a successfully committed user file unless the missing record is required for structural integrity.

## 12. Development Plan

### Server milestone 0 — Runtime proof

- Package and run a minimal plain-JavaScript Leither application entry.
- Confirm request, binary `args`, response, logging, and internal application calls.
- Confirm the JavaScript APIs corresponding to required File-type MiMei and temporary-file operations.
- Record unsupported runtime capabilities before freezing the adapter.

### Server milestone 1 — Read-only vertical slice

- Implement health, capabilities, session proof, drive open, state, object get, and child listing.
- Read one real File-type MiMei from `last`.
- Return stable response and error envelopes to the Vue client.

### Server milestone 2 — First complete file path

- Implement resumable upload, verification, object JSON, catalog JSON, one backup, and range download.
- Demonstrate one file traveling from the browser into Leither and back unchanged.

### Server milestone 3 — File management

- Implement folders, rename, move, copy, trash, restore, purge, operation history, idempotency, and conflicts.

### Server milestone 4 — Distribution and recovery

- Implement publication, protection status, provider checks, synchronization, version inspection, and guarded restore.

### Server milestone 5 — Multi-client and hardening

- Stabilize the v1 contract for web, iOS, and Android.
- Harden key custody, logging, resource bounds, cleanup, restart recovery, and compatibility-security disclosure.

## 13. Acceptance Criteria

LifeDriveServerApp's Phase I foundation is acceptable when:

- It is deployable as a Leither application made of plain JavaScript entry files.
- It has no third-party runtime dependency or package installation step.
- No authoritative path uses database-type MiMei or database-style persistence calls.
- Clients perform privileged storage work only through versioned server entries.
- A large upload is chunked, resumable, and invisible until one complete backup.
- A lost response cannot duplicate a committed mutation.
- Reads use committed versions and stale writes never silently overwrite them.
- The same file is visible and downloadable through web, iOS, and Android contracts.
- Internal event, timeline, topic, and theme metadata remains private, portable, and independent of the primary UI.
- Clearing every rebuildable cache does not lose drive data or catalog metadata.

## 14. Final Server Statement

> LifeDriveServerApp is a dependency-free JavaScript application running inside Leither. It is the authoritative service boundary for Inoku clients, translates versioned cloud-drive operations into File-type MiMei changes, commits coherent file trees, maintains private forward-compatible metadata, and keeps unfinished Leither security behind one replaceable compatibility layer.
