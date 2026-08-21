# LifeDrive: File-Type MiMei Cloud Drive Design

**Status:** Refactored architecture baseline  
**Product relationship:** Independent cloud drive and storage foundation for LifeAlbum  
**Authoritative storage rule:** File-type MiMei only; objects are JSON files; directory structure maps relationships

## 1. Product Definition

LifeDrive is a private, local-first cloud drive that runs on Leither. It can function independently as a general file storage, synchronization, recovery, and sharing product. LifeAlbum uses LifeDrive as its durable storage foundation but does not control LifeDrive's core object model.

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
- LifeAlbum metadata containers.
- Audit and operation records.
- Configuration and policy objects.

Search indexes or local databases, if introduced later, are disposable acceleration layers and must be completely rebuildable from File-type MiMei data.

### 2.2 JSON Objects

Every logical entity is represented by a JSON object file. Examples include drives, folders, stored files, shares, policies, devices, imports, and LifeAlbum references.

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
- Durable references from LifeAlbum and share objects.

## 3. System Architecture

```text
LifeDrive clients
Web | Desktop sync | Mobile import | Administrative tools
                         |
LifeDrive service
Auth | Object operations | Upload sessions | Policy | Conflict handling
                         |
Leither adapter
Full external API | Version control | Publish/provide | Sync | Health
                         |
Leither node
File-type MiMei | Immutable blocks | IPFS | DHT | Provider network
                         |
Approved storage locations
Owner device | Home node | Cloud node | Trusted replica
```

The browser interface may perform much of the interaction logic, consistent with Leither's front-end-first model. A small external Go service coordinates security-sensitive and multi-step storage operations against the full Leither API.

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
│   ├── imports/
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
  "mimei_id": "...",
  "owner_id": "...",
  "root_object_id": "fld_...",
  "created_at": "2026-08-21T00:00:00Z",
  "encryption_profile": "enc_...",
  "replica_policy": "replica_...",
  "extensions": {}
}
```

### 5.2 Folder Object

Every folder directory contains an `object.json`:

```json
{
  "schema": "lifedrive.object/v1",
  "object_id": "fld_...",
  "kind": "folder",
  "display_name": "Family Photos",
  "created_at": "2026-08-21T00:00:00Z",
  "modified_at": "2026-08-21T00:00:00Z",
  "created_by": "usr_...",
  "policy_id": "policy_...",
  "extensions": {}
}
```

Its children are the object directories immediately beneath its `children` directory.

### 5.3 File Object

A file object contains metadata and payload:

```json
{
  "schema": "lifedrive.object/v1",
  "object_id": "fil_...",
  "kind": "file",
  "display_name": "graduation-photo.jpg",
  "media_type": "image/jpeg",
  "plaintext_size": 4281902,
  "plaintext_digest": "...",
  "payload": {
    "path": "payload.bin",
    "ciphertext_digest": "...",
    "chunking": "fixed-v1"
  },
  "encryption": {
    "profile": "xchacha20-poly1305-v1",
    "wrapped_key_id": "key_..."
  },
  "created_at": "2026-08-21T00:00:00Z",
  "modified_at": "2026-08-21T00:00:00Z",
  "created_by": "usr_...",
  "provenance": {
    "source": "desktop-import",
    "source_name": "graduation-photo.jpg",
    "imported_at": "2026-08-21T00:00:00Z"
  },
  "policy_id": "policy_...",
  "extensions": {}
}
```

Digests of plaintext are sensitive correlation data. They should be encrypted with the metadata or keyed where privacy policy requires it.

### 5.4 Operation Records

Important mutations produce immutable JSON operation records under `.system/operations`. They provide an audit and recovery trail without a database:

```json
{
  "schema": "lifedrive.operation/v1",
  "operation_id": "op_...",
  "type": "move",
  "actor_id": "usr_...",
  "object_id": "fil_...",
  "from_path": ["fld_a", "fil_x"],
  "to_path": ["fld_b", "fil_x"],
  "base_version": "41",
  "created_at": "2026-08-21T00:00:00Z"
}
```

These records are not a second relationship model. The committed directory tree remains authoritative.

## 6. Encryption and Privacy

IPFS and provider discovery do not make content private. LifeDrive encrypts private payloads before they become distributed blocks.

Recommended model:

- Generate a random data-encryption key for each file object.
- Encrypt payloads in chunks so large downloads support ranges and resume.
- Wrap data keys for the owner and other authorized principals.
- Encrypt sensitive JSON metadata or store sensitive fields in an encrypted metadata envelope.
- Use opaque object IDs for physical paths.
- Keep key-recovery material separate from ordinary storage replicas.
- Never place raw account recovery secrets inside the same MiMei they unlock.

Leither rights protect access through cooperating nodes. Encryption protects content if a ciphertext block or storage copy escapes that policy boundary. Both are required.

## 7. Storage Workflows

### 7.1 Create Drive

1. Authenticate the owner through Leither identity and obtain an authorized session.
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
2. Authorize the requester against Leither rights and LifeDrive policy.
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

MiMei rights are container-oriented, while users expect file- and folder-level sharing. LifeDrive should not expose the entire primary drive to share one path.

The initial sharing design creates a separate File-type **Share MiMei**:

- The share has its own unique `mid`, rights, key envelope, expiration, and provider policy.
- It contains JSON share metadata and the selected file/folder object tree.
- Immutable payload blocks may be reused when encryption and recipient policy permit; otherwise content is re-encrypted.
- The primary drive contains a mount/reference object pointing to the share.
- Revocation removes rights and keys, then unpublishes and unprovides the share where appropriate.

The first implementation may use immutable share snapshots. Live shared folders can follow after conflict handling and multi-writer semantics are proven.

## 11. LifeAlbum Integration

LifeDrive remains a general-purpose storage product. LifeAlbum adds meaning without taking ownership of the stored bytes.

The integration contract uses:

```text
LifeDrive object reference = drive MiMei ID + object ID + optional committed version
```

LifeAlbum stores its own events, people, assertions, stories, consent records, and AI derivatives as JSON objects in a separate File-type MiMei. Its JSON objects reference LifeDrive objects by stable identity.

This separation provides:

- Independent LifeDrive operation without LifeAlbum.
- No mutation of original file bytes by AI processing.
- Separate permissions for personal files and life-story interpretation.
- Rebuildable derivatives and indexes.
- Explicit provenance from every LifeAlbum assertion back to stored evidence.

LifeDrive object JSON reserves an `extensions` namespace for lightweight application annotations, but large or private LifeAlbum metadata stays in the LifeAlbum MiMei.

## 12. Service Components

### 12.1 TypeScript Client

- File browser and upload experience.
- Drag-and-drop, progress, resume, and local conflict display.
- Client-side encryption where supported.
- Shared component model across web and future desktop shells.

### 12.2 External Go Service

- Full Leither API integration.
- Upload-session coordination and streaming.
- Authorization and policy enforcement.
- Commit serialization and optimistic concurrency.
- Publication, provider management, and replica repair.
- Schema validation, audit records, and recovery orchestration.

### 12.3 Leither Adapter

The application should expose an internal interface independent of the transport used to reach Leither. Operations include:

- Create/open File-type MiMei.
- Read and mutate file trees.
- Back up, inspect, restore, release, and delete versions.
- Add, remove, and inspect cross-MiMei references.
- Publish, provide, unpublish, unprovide, find providers, and synchronize.
- Query identity, rights, node health, repository capacity, and file availability.

The adapter may use the external API directly in production and the CLI's JSON mode for administration and diagnostics.

## 13. Development Stages

### Stage 0 — Storage Contract

- Freeze path conventions and reserved names.
- Define JSON schemas and schema migration rules.
- Define object IDs, encryption envelopes, chunking, and key recovery.
- Define the Leither API adapter and error model.
- Define expected-version commit semantics.

### Stage 1 — Single-Node Drive

- Create/open a primary File-type MiMei.
- Browse folders and file objects from `last`.
- Upload through staging and one backup boundary.
- Download, rename, move, copy, trash, restore, and export.
- Provide local integrity and capacity reporting.

### Stage 2 — Multi-Node Durability

- Publish, provide, discover, and synchronize.
- Define root-node authority and replica promotion.
- Monitor replica policy and repair missing copies.
- Run recovery drills using a replacement node.

### Stage 3 — Controlled Sharing

- Create snapshot Share MiMei containers.
- Apply rights, share keys, expiration, revocation, and audit.
- Add trusted cloud-provider replicas.
- Introduce live shares only after conflict behavior is reliable.

### Stage 4 — LifeAlbum Integration

- Create a separate File-type LifeAlbum metadata MiMei.
- Reference LifeDrive objects by `mid`, object ID, and version.
- Add import provenance and derivative-generation records.
- Add controlled handoff to OCR, transcription, and semantic indexing.

### Stage 5 — Cross-Platform Sync Clients

- Package the TypeScript experience for desktop and mobile.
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
- Running the critical storage coordinator inside the limited Go MApp runtime.

## 15. Acceptance Criteria for the Storage Foundation

The design is ready to support LifeAlbum when it can demonstrate:

- A drive can be reconstructed using only its File-type MiMei versions, JSON objects, payload files, and keys.
- No MiMei database is required to browse or recover the drive.
- An interrupted upload never appears as a valid file.
- A committed operation produces one coherent `last` version.
- Rename and move preserve stable object IDs.
- A replacement node can discover, synchronize, verify, and serve the drive.
- Replica status is distinguishable from local commit status.
- A share does not expose unrelated primary-drive content.
- LifeAlbum can cite a stable stored object and committed version.
- Complete export does not require Leither-specific database decoding.

## 16. Final Architecture Statement

> LifeDrive is a versioned JSON object tree stored entirely in File-type MiMei. Opaque nested directories define object relationships, encrypted files carry payloads, MiMei backups define commits, and Leither publication/provider operations distribute approved replicas. LifeAlbum integrates through stable object references and maintains its own File-type JSON metadata container.
