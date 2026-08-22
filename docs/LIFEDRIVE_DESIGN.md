# LifeDrive: File-Type MiMei Cloud Drive Design

**Status:** Refactored architecture baseline  
**Product relationship:** Standalone cloud-drive product
**Server:** Dependency-free JavaScript LifeDriveServerApp running inside Leither
**Authoritative storage rule:** File-type MiMei only; objects are JSON files; directory structure maps relationships

## 1. Product Definition

LifeDrive is a private, local-first cloud drive that runs on Leither. Inoku is its consumer-facing application. The product is designed, implemented, and presented as a complete general file storage, synchronization, recovery, and sharing product. Its screens, terminology, navigation, and release decisions do not depend on another application.

LifeDriveServerApp is a required fourth implementation component beside the three foreground clients. It runs as a Leither server application, exposes the LifeDrive client API, and performs all authoritative File-type MiMei operations using plain JavaScript and built-in Leither APIs only.

The first release should let a user:

- Create a private drive on a Leither node.
- Upload, download, browse, rename, move, copy, and delete files and folders.
- Preserve version history through MiMei backups.
- Synchronize the drive to approved Leither nodes.
- Monitor provider and replica health.
- Recover after a node or device is lost.
- Export files and JSON metadata without proprietary database tooling.
- Grant controlled access to selected content.

## 2. Core Decisions

### 2.1 File Type Exclusively

Every authoritative LifeDrive container is a File-type MiMei. The design does not store business data in MiMei databases.

This applies to:

- Primary user drives.
- Share containers.
- Export packages.
- Internal catalog and enrichment metadata.
- Audit and operation records.
- Configuration and policy objects.

Search indexes or local databases, if introduced later, are disposable acceleration layers and must be completely rebuildable from File-type MiMei data.

### 2.2 JSON Objects

Every logical entity is represented by a JSON object file. Examples include drives, folders, stored files, shares, policies, devices, imports, operations, and internal catalog records.

Binary media is not encoded inside JSON. A file object directory contains JSON metadata and one or more binary payload files.

### 2.3 Directory Structure Is the Relationship Model

The physical nesting of object directories is authoritative:

```text
folder object directory
└── children
    ├── child folder object directory
    └── child file object directory
```

Moving an object changes its directory parent. No database relation must be updated. A cached `parent_id` may be included for diagnostics, but it is not authoritative.

### 2.4 Stable IDs, Opaque Storage Names

Each object receives an application-level stable ID. Its storage directory uses that ID rather than the human-visible filename. The JSON object contains the display name.

This provides:

- Stable identity across rename and move operations.
- No collision between repeated display names.
- Safer path handling across operating systems.
- Less metadata leakage to storage providers.
- Durable references from internal metadata and share objects.

## 3. System Architecture

```text
Inoku foreground clients
Vue web | Swift/UIKit iOS | Kotlin Android
                         |
versioned LifeDrive client API
                         |
LifeDriveServerApp in Leither — plain JavaScript, no third-party libraries
Auth | Object operations | Upload sessions | Metadata | Conflict handling
SecurityCompat | Version control | Publish/provide | Sync | Health
                         |
Leither node
File-type MiMei | Immutable blocks | IPFS | DHT | Provider network
                         |
Approved storage locations
Owner device | Home node | Cloud node | Trusted replica
```

Foreground clients own presentation, native device integration, transfer scheduling, and rebuildable caches. They do not perform privileged storage mutations directly. LifeDriveServerApp validates client intent, enforces the temporary security boundary, serializes commits, and calls the built-in Leither `lapi` surface. Its source and deployment model follow TweetBackendApp's one-entry-per-JavaScript-file convention, while its storage model is strictly File-type rather than TweetBackendApp's database pattern.

## 4. Storage Topology

### 4.1 Primary Drive MiMei

Each user has one primary File-type MiMei for the initial product. It is created with a deterministic application mark derived from the owner identity and LifeDrive namespace.

The primary MiMei contains:

```text
/
├── drive.json
├── root/
│   ├── object.json
│   └── children/
│       ├── <folder-object-id>/
│       │   ├── object.json
│       │   └── children/
│       └── <file-object-id>/
│           ├── object.json
│           ├── payload.bin
│           └── derivatives/
├── .system/
│   ├── policies/
│   ├── operations/
│   ├── tombstones/
│   ├── trash/
│   ├── devices/
│   ├── imports/
│   ├── catalog/
│   │   └── objects/
│   └── schema/
```

The exact names are part of the storage contract and must be reserved.

Upload staging is deliberately outside the MiMei tree in Leither's temporary-file area. This prevents an unrelated backup from accidentally committing an incomplete upload.

### 4.2 Future Partitioning

One primary MiMei is the simplest reliable MVP because one backup captures a consistent directory tree. As drives grow, selected top-level folders may become separate File-type MiMei containers when they need:

- Independent sharing rights.
- Different replica policies.
- Independent synchronization.
- Archival or cold-storage treatment.
- Reduced update scope.

The parent contains a JSON mount object and an explicit MiMei reference to the child container. Partitioning is an optimization and policy boundary, not the initial default.

## 5. Object Model

### 5.1 Drive Object

`drive.json` contains the container-level contract:

```json
{
  "schema": "lifedrive.drive/v1",
  "drive_id": "drv_...",
  "mimei_mid": "...",
  "owner_identity": "...",
  "root_object_id": "fld_root",
  "created_at": "2026-08-21T00:00:00Z",
  "operation_sequence": 0,
  "encryption_profile": "lifedrive-private-v1",
  "replica_policy_id": "pol_...",
  "extensions": {}
}
```

### 5.2 Folder Object

Every folder directory contains an `object.json`:

```json
{
  "schema": "lifedrive.folder/v1",
  "object_id": "fld_...",
  "kind": "folder",
  "display_name": "Family Photos",
  "created_at": "2026-08-21T00:00:00Z",
  "modified_at": "2026-08-21T00:00:00Z",
  "created_by_device": "dev_...",
  "policy_id": "pol_...",
  "extensions": {}
}
```

Its children are the object directories immediately beneath its `children` directory.

### 5.3 File Object

A file object contains metadata and payload:

```json
{
  "schema": "lifedrive.file/v1",
  "object_id": "fil_...",
  "kind": "file",
  "display_name": "graduation-photo.jpg",
  "media_type": "image/jpeg",
  "plaintext_size": 4281902,
  "payload": {
    "path": "payload.bin",
    "format": "lifedrive-chunked-aead/v1",
    "chunk_plaintext_size": 8388608,
    "chunk_count": 1,
    "ciphertext_sha256": "...",
    "wrapped_key": {
      "profile": "lifedrive-key-envelope/v1",
      "key_id": "...",
      "value": "..."
    }
  },
  "created_at": "2026-08-21T00:00:00Z",
  "modified_at": "2026-08-21T00:00:00Z",
  "created_by_device": "dev_...",
  "provenance": {
    "source": "ios-import",
    "source_name": "graduation-photo.jpg",
    "imported_at": "2026-08-21T00:00:00Z"
  },
  "policy_id": "pol_...",
  "extensions": {}
}
```

Global plaintext digests are not stored because they create sensitive cross-user correlation data. Authenticated chunks, declared plaintext length, and the ciphertext digest provide the Phase I integrity contract; any duplicate-detection fingerprint must be keyed and private.

### 5.4 Operation Records

Important mutations produce immutable JSON operation records under `.system/operations`. They provide an audit and recovery trail without a database:

```json
{
  "schema": "lifedrive.operation/v1",
  "operation_id": "op_...",
  "type": "move",
  "actor_identity": "...",
  "device_id": "dev_...",
  "idempotency_key": "...",
  "sequence": 42,
  "targets": ["fil_..."],
  "from_parent_id": "fld_a...",
  "to_parent_id": "fld_b...",
  "base_version": "41",
  "prepared_at": "2026-08-21T00:00:00Z"
}
```

The writer increments `drive.json.operation_sequence` before backup. The resulting version is returned by the API rather than embedded in the record, avoiding a circular dependency on a version that does not yet exist. These records are not a second relationship model; the committed directory tree remains authoritative.

## 6. Encryption and Privacy

IPFS and provider discovery do not make content private. LifeDrive encrypts private payloads before they become distributed blocks.

Recommended model:

- Generate a random data-encryption key for each file object.
- Encrypt payloads as independently authenticated AES-256-GCM chunks so large downloads support ranges and resume across Web Crypto, CryptoKit, and Android cryptographic APIs.
- Wrap data keys for the owner and other authorized principals.
- Encrypt sensitive JSON metadata or store sensitive fields in an encrypted metadata envelope.
- Use opaque object IDs for physical paths.
- Keep key-recovery material separate from ordinary storage replicas.
- Never place raw account recovery secrets inside the same MiMei they unlock.

Leither's complete rights and session enforcement is not yet production-ready. Phase I therefore uses the application-owned `SecurityCompat` boundary defined in `LIFEDRIVE_INTERIM_SECURITY.md`. It checks owner or delegated LifeDrive rights and invokes only allowlisted Leither operations with that owner's configured Leither private-key file. The filename is arbitrary and has no security meaning. This is temporary application-level enforcement and cannot prevent bypass by a node administrator or owner-key holder.

Encryption protects content if a ciphertext block or storage copy escapes an authorization boundary. Authorization and encryption are both required, but a View grant does not itself deliver a decryption key.

## 7. Storage Workflows

### 7.1 Create Drive

1. During trusted local bootstrap, verify the configured per-user key handle, register the first application device key, and obtain a short-lived device-proven application session.
2. Create a deterministic File-type MiMei for the owner and LifeDrive application.
3. Create `drive.json`, the root folder object, and required `.system` directories in `cur`.
4. Back up once to establish `last` version 1.
5. Publish the MiMei.
6. Provide it from the owner's root node.
7. Record and verify the initial replica policy.

### 7.2 Upload File

```text
authorize -> stage encrypted bytes -> validate -> write object JSON
          -> move object directory into destination -> backup
          -> publish -> replicate -> verify
```

Detailed sequence:

1. Validate the target folder, name, quota, policy, and expected base version.
2. Allocate an upload session and stable file object ID.
3. Stream encrypted chunks into a Leither temporary file outside the MiMei tree.
4. Verify ciphertext length and digest; verify plaintext digest on the trusted client when applicable.
5. Write the final `object.json` beside the completed payload.
6. Attach the completed immutable payload and object JSON to `cur` under the target folder's `children` directory.
7. Write one operation record.
8. Back up the MiMei once, advancing `last` atomically for readers.
9. Publish the new MiMei state and schedule required replicas.
10. Report local commit separately from replica completion.

An incomplete upload never appears in the visible directory tree.

### 7.3 Download File

1. Resolve the requested stable object ID through the committed `last` tree.
2. Authorize the requester through `SecurityCompat`; use native Leither rights as an additional boundary only when the detected implementation is production-ready.
3. Select a healthy local or remote provider.
4. Stream the encrypted payload with range support.
5. Unwrap the data key and decrypt on an authorized device or trusted service.
6. Verify integrity before presenting the completed file.

### 7.4 Rename and Move

- Rename changes `display_name` in JSON and preserves the object directory ID.
- Move relocates the object directory between `children` directories.
- Moving a folder moves the directory-tree reference rather than rewriting every contained payload.
- The operation uses an expected base MiMei version to prevent silent lost updates.

### 7.5 Copy

A logical copy receives a new object ID. The implementation may initially reuse immutable encrypted payload blocks when policy and key ownership allow it. Metadata clearly records the source object and copy operation.

### 7.6 Delete and Restore

Deletion is two-stage:

1. **Trash:** Move the object directory into a trash area, write a tombstone JSON object, and back up. The object remains recoverable.
2. **Purge:** After retention expires, remove the object directory, update cross-MiMei references, back up again, and allow unreferenced blocks to become eligible for garbage collection.

For separately published containers, purge also includes unpublish and unprovide operations. Cryptographic key destruction may make approved copies unreadable, but LifeDrive cannot promise erasure from uncontrolled peers.

## 8. Commit and Concurrency Model

The primary drive has one authoritative write node in the first release. Other nodes are read replicas unless explicitly promoted.

Every mutation includes the `last` version from which it was prepared:

- If it matches the authoritative version, the service applies the operation to `cur` and backs up.
- If it does not match, the service rebases a non-conflicting operation or creates an explicit conflict copy.
- It never silently overwrites a newer object state.

The result distinguishes:

- `committed`: A new local `last` version exists.
- `published`: Network state was announced.
- `replicated`: Required providers have confirmed availability.
- `degraded`: The local commit is safe but replica policy is not yet satisfied.

## 9. Replication and Recovery

A replica policy specifies:

- Minimum provider count.
- Required owner-controlled copy.
- Optional geographically separate copy.
- Approved nodes or provider classes.
- Recovery priority and maximum tolerated stale time.
- Different treatment for originals, derivatives, shares, and trash.

The service monitors MiMei state with provider discovery, local provider checks, version inspection, node health, and file availability checks.

Recovery after loss of the primary node:

1. Authenticate the owner on a replacement node.
2. Find approved providers for the drive `mid`.
3. Synchronize the required committed version.
4. Check that referenced file blocks are locally available; fetch missing blocks.
5. Verify the directory tree, object JSON schemas, and ciphertext digests.
6. Promote the recovered node only after integrity verification.
7. Publish and re-establish the replica policy.

## 10. Sharing Model

Leither's intended MiMei rights are container-oriented, while users expect file- and folder-level sharing. Until those rights are production-ready, sharing remains behind the `SecurityCompat` boundary. LifeDrive should not expose the entire primary drive to share one path.

The initial sharing design creates a separate File-type **Share MiMei**:

- The share has its own unique `mid`, rights, key envelope, expiration, and provider policy.
- It contains JSON share metadata and the selected file/folder object tree.
- Immutable payload blocks may be reused when encryption and recipient policy permit; otherwise content is re-encrypted.
- The primary drive contains a mount/reference object pointing to the share.
- Revocation removes rights and keys, then unpublishes and unprovides the share where appropriate.

The first implementation may use immutable share snapshots. Live shared folders can follow after conflict handling and multi-writer semantics are proven.

## 11. Internal Catalog and Enrichment Metadata

LifeDrive quietly preserves metadata that can make a personal archive more useful over time without turning the drive UI into an event, timeline, topic, or theme application.

Each object may have an encrypted JSON record under `.system/catalog/objects/<object-id>.json`. It is keyed by stable object ID and may track original timestamps, capture-time confidence, a timeline range, event candidates, topics or tags, themes, places, people candidates, provenance, confidence, review state, and the content revision from which a value was derived.

The rules are:

- The normal Inoku UI remains a standalone cloud-drive interface.
- Objective import facts are recorded when content enters the drive.
- Inferred values remain candidates and retain their source and confidence.
- Rename and move preserve the catalog record.
- Replacing payload content invalidates derivations tied to the old content identity.
- Metadata processing never becomes the authority for file hierarchy.
- Metadata processing failure does not block a valid file commit unless structural metadata is also invalid.
- Catalog data is private, encrypted, portable, and included in complete export.

This internal namespace keeps future options open without adding another product's concepts to the LifeDrive experience.

## 12. Service and Client Components

Phase I client behavior is specified in `LIFEDRIVE_PHASE1.md`. The server architecture is defined in `LIFEDRIVE_SERVER_APP.md`. Numbered requirements, interface behavior, and the persistent contract are defined respectively in `LIFEDRIVE_FUNCTIONAL_REQUIREMENTS.md`, `LIFEDRIVE_UI_SPEC.md`, and `LIFEDRIVE_DATA_MODEL.md`.

### 12.1 Web Client

- Vue with TypeScript.
- File browser and upload experience.
- Drag-and-drop, progress, resume, and local conflict display.
- Client-side encryption where supported.
- Browser streaming and a rebuildable IndexedDB cache.

### 12.2 iOS Client

- Swift with UIKit; SwiftUI is excluded from Phase I.
- Native large-list and grid rendering.
- Background-capable transfers, document/photo import, preview, and system export.
- Keychain and iOS data-protection integration.

### 12.3 Android Client

- Kotlin with native Android APIs.
- RecyclerView-based large-list and grid rendering.
- WorkManager, native file/photo import, preview, and system export.
- Android Keystore and scoped-storage integration.

### 12.4 LifeDriveServerApp

- Runs as a Leither server application.
- Uses plain JavaScript entry files with no third-party libraries or separate Node.js runtime.
- Receives structured `request` data and binary `args`, following the TweetBackendApp handler model.
- Exposes the only supported foreground-client path to privileged LifeDrive operations.
- Coordinates upload sessions, streaming, verification, and cleanup.
- Implements `SecurityCompat` authentication, authorization, grant/revocation evaluation, and audit.
- Executes allowlisted operations using the correct per-user key handle.
- Serializes commits and enforces expected-version and idempotency behavior.
- Maintains private catalog metadata as JSON files.
- Coordinates publication, providers, replica repair, schema validation, and recovery.

### 12.5 Leither Adapter

The server exposes a small first-party adapter around built-in `lapi` functions so business operations do not depend on low-level function names. Operations include:

- Create/open File-type MiMei.
- Read and mutate file trees.
- Back up, inspect, restore, release, and delete versions.
- Add, remove, and inspect cross-MiMei references.
- Publish, provide, unpublish, unprovide, find providers, and synchronize.
- Query key-derived public identity, available security capabilities, node health, repository capacity, and file availability.

The adapter uses File-type MiMei and temporary-file APIs inside Leither. The CLI's JSON mode remains an administration and diagnostic aid, not a foreground-client backend. The adapter must not expose raw command execution, client-selected key paths, database-style storage calls, or temporary numeric Leither right values to clients.

### 12.6 Security Compatibility Layer

`SecurityCompat` separates LifeDrive behavior from unfinished Leither security details. It provides trusted owner bootstrap, application device-key proof, short-lived sessions, stable conceptual rights, committed JSON grants and revocations, authorization decisions, privileged-operation mapping, and secret-free auditing. Its compatibility backend uses one user-owned Leither private-key file per drive for privileged execution but never treats server possession of that key as proof of a remote caller. Its future backend maps the same contract to native Leither passports, sessions, and rights.

## 13. Development Stages

### Stage 0 — Storage Contract

- Freeze path conventions and reserved names.
- Define JSON schemas and schema migration rules.
- Define the LifeDriveServerApp entry catalog, response envelope, and plain-JavaScript runtime boundary.
- Define object IDs, encryption envelopes, chunking, and key recovery.
- Define the Leither API adapter and error model.
- Define expected-version commit semantics.
- Define `SecurityCompat`, key custody, application rights, grant/revocation schemas, and native-security migration gates.

### Stage 1 — Server Vertical Slice and Single-Node Drive

- Prove the plain-JavaScript MApp runtime and required File-type `lapi` operations.
- Implement health, device proof, drive open, object listing, resumable upload, backup, and range download in LifeDriveServerApp.
- Connect the Vue web client first as the reference foreground implementation.
- Create/open a primary File-type MiMei.
- Browse folders and file objects from `last`.
- Upload through staging and one backup boundary.
- Download, rename, move, copy, trash, restore, and export.
- Provide local integrity and capacity reporting.
- Support one owner through a configured per-user key handle and Compatibility Security status.
- Keep delegated access feature-flagged until key proof and recipient key delivery pass their acceptance gates.

### Stage 2 — Three Foreground Clients

- Stabilize the v1 server contract from the working web vertical slice.
- Deliver Swift/UIKit iOS and Kotlin Android clients against the same behavior and error semantics.
- Preserve native background execution, secure storage, import, preview, and export behavior.

### Stage 3 — Multi-Node Durability

- Publish, provide, discover, and synchronize.
- Define root-node authority and replica promotion.
- Monitor replica policy and repair missing copies.
- Run recovery drills using a replacement node.

### Stage 4 — Controlled Sharing

- Create snapshot Share MiMei containers.
- Apply rights, share keys, expiration, revocation, and audit.
- Add trusted cloud-provider replicas.
- Introduce live shares only after conflict behavior is reliable.

### Stage 5 — Internal Metadata Enrichment

- Maintain objective import facts in the internal catalog from the first file commit.
- Add asynchronous extraction profiles for capture time, event candidates, topics, themes, places, and people candidates.
- Preserve provenance, confidence, review state, and source object revision.
- Keep all enrichment concepts out of the normal standalone drive UI.

### Stage 6 — Desktop Sync Clients

- Add macOS, Windows, and Linux desktop targets after the Phase I clients are stable.
- Add watched-folder synchronization and offline operation queues.
- Add bandwidth scheduling, selective sync, and conflict resolution.

## 14. Initial Non-Goals

- MiMei database storage.
- Multi-writer collaborative editing.
- Public, unencrypted file publication.
- Recursive sharing directly from the primary drive.
- Blockchain, credit, or consensus integration.
- Search indexes that become authoritative.
- Automatic permanent deletion from uncontrolled peers.
- A separate Go or Node.js foreground backend for operations supported by LifeDriveServerApp.
- Third-party JavaScript dependencies in the Leither server application.

## 15. Acceptance Criteria for the Storage Foundation

The storage foundation is acceptable when it can demonstrate:

- A drive can be reconstructed using only its File-type MiMei versions, JSON objects, payload files, and keys.
- No MiMei database is required to browse or recover the drive.
- An interrupted upload never appears as a valid file.
- A committed operation produces one coherent `last` version.
- Rename and move preserve stable object IDs.
- A replacement node can discover, synchronize, verify, and serve the drive.
- Replica status is distinguishable from local commit status.
- A share does not expose unrelated primary-drive content.
- Internal metadata remains attached to stable object identity across rename and move.
- Complete export does not require Leither-specific database decoding.

## 16. Final Architecture Statement

> LifeDrive is a standalone cloud drive backed by a versioned JSON object tree stored entirely in File-type MiMei. Inoku clients call a dependency-free JavaScript server application running inside Leither; that server serializes coherent file-tree commits, maintains private forward-compatible metadata, and coordinates publication and approved replicas without exposing low-level storage or unfinished security details to the UI.
