# LifeDrive Phase I: File-type MiMei Data Model

**Status:** Canonical Phase I storage contract  
**Authority:** Committed File-type MiMei content  
**Representation:** Directories express relationships; JSON files describe objects  
**Excluded:** Database-type MiMei and authoritative client-side databases

The temporary access-policy and key boundary is defined in `LIFEDRIVE_INTERIM_SECURITY.md`.

## 1. Purpose

This document defines the persistent format shared by LifeDriveServerApp, the web client, the iOS client, and the Android client. It makes a drive portable and recoverable without depending on a particular application database.

The committed File-type MiMei tree is the source of truth. IndexedDB, SQLite, thumbnails, search indexes, and transfer journals are disposable projections or working state. A conforming implementation must be able to rebuild them from committed files.

## 2. Design Rules

1. Use File-type MiMei exclusively for authoritative drive data.
2. Represent each logical object with an `object.json` file.
3. Represent parent-child relationships by directory nesting.
4. Use opaque stable IDs for physical directory names; user-visible names are metadata.
5. Encrypt payloads and private metadata before they enter MiMei.
6. Stage incomplete uploads outside the MiMei tree.
7. Treat a successful MiMei `backup` as the atomic drive commit boundary.
8. Treat `publish` and provider replication as states after commit, not as part of the commit.
9. Keep historical versions immutable; recovery creates a new committed version.
10. Permit unknown JSON fields so newer writers remain readable by older clients.

## 3. Canonical Directory Layout

```text
/
├── drive.json
├── root/
│   ├── object.json
│   └── children/
│       └── <opaque-object-id>/
│           ├── object.json
│           ├── payload.bin                 # file objects only
│           ├── derivatives/                # optional, rebuildable
│           │   └── <derivative-id>/
│           │       ├── object.json
│           │       └── payload.bin
│           └── children/                   # folder objects only
│               └── <opaque-object-id>/
└── .system/
    ├── schema/
    │   └── schema.json
    ├── policies/
    │   └── <policy-id>.json
    ├── operations/
    │   └── <zero-padded-sequence>-<operation-id>.json
    ├── tombstones/
    │   └── <object-id>.json
    ├── trash/
    │   └── <object-id>/                # retained complete object/subtree
    ├── access/
    │   ├── config.json
    │   ├── principals/<principal-id>.json
    │   ├── grants/<grant-id>.json
    │   └── revocations/<grant-id>.json
    ├── devices/
    │   └── <device-id>.json
    ├── imports/
    │   └── <import-id>.json
    └── catalog/
        └── objects/
            └── <object-id>.json
```

`root` is the single drive root and has a fixed logical object ID recorded in `drive.json`. Every non-root object appears below exactly one parent's `children` directory. Moving an object changes its physical parent path but not its object ID.

`.system` is reserved. Normal file operations cannot create, rename, move, or delete it. System JSON is private by default and may use the same encrypted-envelope format as `object.json`.

## 4. Object and Identifier Rules

### 4.1 Identifiers

IDs are random, immutable, and unrelated to filenames or content. The generator uses at least 128 bits from a cryptographically secure random source and encodes them in lowercase Crockford Base32.

| Entity | Prefix | Example |
|---|---|---|
| Drive | `drv_` | `drv_7m4...` |
| Folder | `fld_` | `fld_2k9...` |
| File | `fil_` | `fil_8q1...` |
| Operation | `op_` | `op_5dg...` |
| Upload | `upl_` | `upl_1ta...` |
| Device | `dev_` | `dev_9cx...` |
| Policy | `pol_` | `pol_4fs...` |
| Import | `imp_` | `imp_6vr...` |
| Derivative | `der_` | `der_3pn...` |
| Principal | `usr_` | `usr_7fa...` |
| Access grant | `grt_` | `grt_2pd...` |

The prefix is diagnostic; uniqueness comes from the random portion. An object ID is never reused, including after purge.

### 4.2 Display names

Before commit, a display name is normalized to Unicode NFC. It must:

- Contain 1 to 255 UTF-8 bytes after normalization.
- Not contain `/`, NUL, or Unicode control characters.
- Not equal `.` or `..`.
- Not use a reserved system name such as `.system` at drive root.
- Be unique among active siblings after Unicode case folding.

Case-folded uniqueness prevents a folder created on one platform from becoming ambiguous on another. A conflict suffix is added before the filename extension, for example `Photo (conflict 2026-08-21).jpg`.

## 5. JSON Conventions

- UTF-8 encoding without a byte-order mark.
- JSON object at the top level; no comments or trailing commas.
- UTC timestamps in RFC 3339 format with millisecond precision.
- Decimal integers for byte counts and chunk indexes.
- Schema identifiers use names such as `lifedrive.file/v1`.
- Writers preserve unknown fields where practical; readers ignore fields they do not understand.
- Arbitrary application additions belong under `extensions`, keyed by a reverse-domain identifier.

The examples below show decrypted logical metadata for readability. On storage, private metadata is normally carried inside the envelope in Section 7.

## 6. Core JSON Objects

### 6.1 Drive descriptor: `drive.json`

```json
{
  "schema": "lifedrive.drive/v1",
  "drive_id": "drv_7m4...",
  "mimei_mid": "<leither-mid>",
  "owner_identity": "<leither-owner-identity>",
  "root_object_id": "fld_root",
  "created_at": "2026-08-21T08:30:00.000Z",
  "operation_sequence": 0,
  "security_profile": "lifedrive-security-compat/v1",
  "encryption_profile": "lifedrive-private-v1",
  "replica_policy_id": "pol_4fs...",
  "features": {
    "trash": true,
    "derivatives": true,
    "operation_log": true
  },
  "extensions": {}
}
```

`mimei_mid` binds the logical drive to its File-type MiMei. A client must reject a descriptor whose recorded `mid` does not match the opened MiMei.

### 6.2 Folder object

```json
{
  "schema": "lifedrive.folder/v1",
  "object_id": "fld_2k9...",
  "kind": "folder",
  "display_name": "Family",
  "created_at": "2026-08-21T08:35:00.000Z",
  "modified_at": "2026-08-21T08:35:00.000Z",
  "created_by_device": "dev_9cx...",
  "policy_id": "pol_4fs...",
  "extensions": {}
}
```

### 6.3 File object

```json
{
  "schema": "lifedrive.file/v1",
  "object_id": "fil_8q1...",
  "kind": "file",
  "display_name": "Birthday.jpg",
  "media_type": "image/jpeg",
  "plaintext_size": 4821931,
  "created_at": "2026-08-21T08:40:00.000Z",
  "modified_at": "2026-08-21T08:40:00.000Z",
  "created_by_device": "dev_9cx...",
  "policy_id": "pol_4fs...",
  "payload": {
    "format": "lifedrive-chunked-aead/v1",
    "path": "payload.bin",
    "chunk_plaintext_size": 8388608,
    "chunk_count": 1,
    "ciphertext_sha256": "<hex-digest>",
    "wrapped_key": {
      "profile": "lifedrive-key-envelope/v1",
      "key_id": "<drive-key-id>",
      "value": "<base64-wrapped-file-key>"
    }
  },
  "provenance": {
    "source": "ios-photo-picker",
    "original_modified_at": "2026-08-20T12:10:02.000Z"
  },
  "extensions": {}
}
```

The media type is advisory and must not be trusted for executable handling. Clients inspect content safely when previewing.

### 6.4 Replica policy

```json
{
  "schema": "lifedrive.replica-policy/v1",
  "policy_id": "pol_4fs...",
  "minimum_approved_providers": 2,
  "publish_after_commit": true,
  "created_at": "2026-08-21T08:30:00.000Z",
  "updated_at": "2026-08-21T08:30:00.000Z"
}
```

The policy describes the desired protection level. It does not claim that providers have already completed replication.

### 6.5 Operation record

```json
{
  "schema": "lifedrive.operation/v1",
  "operation_id": "op_5dg...",
  "type": "move",
  "actor_identity": "<leither-owner-identity>",
  "device_id": "dev_9cx...",
  "idempotency_key": "<client-generated-unique-key>",
  "security_backend": "compat-owner-key/v1",
  "grant_ids": [],
  "sequence": 42,
  "base_version": "<mimei-version-before-commit>",
  "targets": ["fil_8q1..."],
  "from_parent_id": "fld_2k9...",
  "to_parent_id": "fld_4aa...",
  "requested_at": "2026-08-21T08:45:00.000Z",
  "prepared_at": "2026-08-21T08:45:01.000Z"
}
```

Operation records are immutable audit and synchronization facts. The single writer increments `drive.json.operation_sequence` and allocates that value immediately before backup. A record is committed by being present in the resulting snapshot. The resulting MiMei version is returned in `MutationResult` and can be indexed outside MiMei; it is not embedded in the record because that version does not exist until backup completes. Authoritative order comes from `sequence` and MiMei history, not device clock time.

### 6.6 Tombstone

```json
{
  "schema": "lifedrive.tombstone/v1",
  "object_id": "fil_8q1...",
  "kind": "file",
  "display_name": "Birthday.jpg",
  "original_parent_id": "fld_2k9...",
  "deleted_at": "2026-08-21T09:00:00.000Z",
  "deleted_by_device": "dev_9cx...",
  "delete_operation_id": "op_7zm...",
  "stored_path": ".system/trash/fil_8q1...",
  "purge_after": "2026-09-20T09:00:00.000Z",
  "state": "trashed"
}
```

Moving to trash relocates the complete object directory or folder subtree to `.system/trash/<object-id>` and creates a tombstone in the same commit. Restore moves that retained subtree to its original or selected parent. Purge removes the retained subtree in a new commit, marks the tombstone `purged`, and releases eligible content references; historical MiMei versions can still retain blocks according to node policy.

### 6.7 Device record

```json
{
  "schema": "lifedrive.device/v1",
  "device_id": "dev_9cx...",
  "display_name": "Alice's iPhone",
  "platform": "ios",
  "public_key": "<base64-public-key>",
  "key_purpose": "lifedrive-device-authentication",
  "approved_by_device": "dev_owner_bootstrap",
  "authorized_at": "2026-08-21T08:32:00.000Z",
  "last_seen_at": "2026-08-21T09:02:00.000Z",
  "state": "authorized"
}
```

This is an application device key used to authenticate a client; it is distinct from the owner's Leither key used by the trusted executor. The first device is approved during trusted local bootstrap. A later device is approved by an active owner device or another bootstrap. Revocation changes the state in a new commit, invalidates active device sessions, and rejects later requests from that device.

### 6.8 Derivative object

```json
{
  "schema": "lifedrive.derivative/v1",
  "derivative_id": "der_3pn...",
  "source_object_id": "fil_8q1...",
  "purpose": "thumbnail",
  "media_type": "image/jpeg",
  "generator": "lifedrive-ios/1.0",
  "source_ciphertext_sha256": "<hex-digest>",
  "payload": {
    "format": "lifedrive-chunked-aead/v1",
    "path": "payload.bin",
    "plaintext_size": 48210
  },
  "rebuildable": true
}
```

Derivatives are never the only copy of user content and may be deleted and regenerated.

### 6.9 Import record

```json
{
  "schema": "lifedrive.import/v1",
  "import_id": "imp_6vr...",
  "device_id": "dev_9cx...",
  "source": "web-file-picker",
  "destination_parent_id": "fld_2k9...",
  "created_object_ids": ["fil_8q1..."],
  "requested_at": "2026-08-21T08:39:00.000Z",
  "completed_at": "2026-08-21T08:40:01.000Z"
}
```

An import record groups source provenance for a batch. It does not replace per-object operation records or transfer-session state.

### 6.10 Schema registry

`.system/schema/schema.json` records the required storage profiles for the snapshot:

```json
{
  "schema": "lifedrive.schema-registry/v1",
  "minimum_reader": "1.0.0",
  "minimum_writer": "1.0.0",
  "required_schemas": [
    "lifedrive.drive/v1",
    "lifedrive.folder/v1",
    "lifedrive.file/v1",
    "lifedrive.envelope/v1",
    "lifedrive.internal-metadata/v1",
    "lifedrive.security-principal/v1",
    "lifedrive.security-grant/v1",
    "lifedrive.security-revocation/v1"
  ],
  "payload_format": "lifedrive-chunked-aead/v1"
}
```

It is a compatibility declaration, not an executable schema or authority for relationships.

### 6.11 Access policy records

`.system/access` contains principals, grants, and append-only revocations defined in `LIFEDRIVE_INTERIM_SECURITY.md`. Rights use stable LifeDrive names—`view`, `modify`, `publish`, `delete`, and `manage_access`—rather than temporary numeric Leither right values.

The owner's Leither private-key file never appears in these JSON files, regardless of its local filename. The drive records only the key-derived public identity and the active compatibility profile. An encrypted envelope may hide access relationships from storage observers, while the issuer proof detects policy tampering after decryption.

### 6.12 Internal object metadata

`.system/catalog/objects/<object-id>.json` keeps private forward-compatible metadata separate from the normal file object and directory hierarchy. It is keyed by stable object ID, so rename and move do not break the association.

```json
{
  "schema": "lifedrive.internal-metadata/v1",
  "object_id": "fil_8q1...",
  "source_revision": {
    "ciphertext_sha256": "<content-identity>",
    "object_modified_at": "2026-08-21T08:40:00.000Z"
  },
  "facts": {
    "imported_at": "2026-08-21T08:40:01.000Z",
    "import_source": "ios-photo-picker",
    "original_created_at": "2026-08-20T12:10:02.000Z",
    "original_modified_at": "2026-08-20T12:10:02.000Z"
  },
  "timeline": {
    "start": "2026-08-20T12:10:02.000Z",
    "end": "2026-08-20T12:10:02.000Z",
    "timezone": "Asia/Shanghai",
    "confidence": 0.98
  },
  "candidates": {
    "events": [],
    "topics": [],
    "themes": [],
    "places": [],
    "people": []
  },
  "provenance": [
    {
      "field": "timeline.start",
      "source": "embedded-capture-time",
      "profile": "metadata-extractor/v1",
      "confidence": 0.98,
      "review_state": "unreviewed"
    }
  ],
  "updated_at": "2026-08-21T08:40:01.000Z",
  "extensions": {}
}
```

Facts supplied by a trusted import source remain distinguishable from inferred candidates. Every inference carries provenance, profile, confidence, and review state. Replacing a payload invalidates values whose `source_revision` no longer matches. Moving to trash retains the catalog record; purge follows the drive's metadata-retention policy.

The normal cloud-drive UI does not expose event, timeline, topic, or theme concepts. This record is internal storage metadata, never a second relationship model, and never required to list or recover the directory tree. Phase I must maintain objective import facts; later enrichment may add candidates asynchronously.

## 7. Private Metadata Envelope

Opaque directory IDs hide names from paths, but plaintext `object.json` would still expose them. The private default stores each logical JSON object in an authenticated encrypted JSON envelope:

```json
{
  "schema": "lifedrive.envelope/v1",
  "object_id": "fil_8q1...",
  "kind": "file",
  "algorithm": "AES-256-GCM",
  "key_id": "<drive-metadata-key-id>",
  "nonce": "<base64-96-bit-nonce>",
  "ciphertext": "<base64-encrypted-logical-json>",
  "aad_profile": "lifedrive-object-aad/v1"
}
```

Only the routing minimum—schema, stable ID, object kind, and cryptographic parameters—remains visible. The display name, timestamps, media type, and other private metadata are inside `ciphertext`. The drive descriptor uses `drive_id` as its envelope object ID and `drive` as its kind. System records use their respective stable record IDs and the same approach when they contain private information.

The exact key hierarchy and recovery ceremony require a dedicated security review before implementation. No recovery key may be uploaded in plaintext.

## 8. Payload Encryption and Integrity Baseline

The Phase I interoperability baseline is:

- A new random 256-bit data key for each file.
- AES-256-GCM authenticated encryption, available through Web Crypto, Apple CryptoKit, and Android cryptographic APIs.
- 8 MiB plaintext chunks, except the final chunk.
- A unique 96-bit nonce per chunk, derived without reuse from a random file nonce prefix and the chunk index.
- Authenticated additional data containing format version, object ID, chunk index, and plaintext length.
- A SHA-256 digest of the complete ciphertext for storage and transfer verification.
- A wrapped file key in metadata; the raw data key is never committed.

The wire format must define byte order, chunk headers, nonce construction, and authentication-tag placement before coding. Cryptographic test vectors must be shared by the three clients. A keyed plaintext fingerprint may support local duplicate detection; a global plaintext hash is not stored because it can reveal that two users possess the same content.

Encryption reduces content exposure but does not hide every storage characteristic. Phase I accepts leakage of approximate object count, hierarchy depth, ciphertext size, and change timing. Padding and privacy-preserving access patterns are future work.

## 9. Upload and Commit Transaction

1. Client requests an upload session with destination, name, size, base version, and idempotency key.
2. Service allocates a Leither temporary file outside MiMei and returns `upload_id`, chunk parameters, and expiry.
3. Client encrypts and uploads chunks. Service records received ranges in disposable session state.
4. Service verifies authenticated chunks and the final ciphertext digest.
5. In `cur`, service creates the opaque object directory, `object.json`, `payload.bin`, and operation record.
6. Service checks that the requested base version still matches the authoritative version.
7. Service calls MiMei `backup` once. Only success makes the object visible as committed.
8. Service may then publish and request providers. The UI reports protection separately.
9. Temporary data is removed after success, cancellation, or expiry.

An interrupted upload never appears as a committed child. Retrying the same idempotency key returns the prior result or resumes the same session; it must not create a duplicate object.

## 10. Mutation, Versioning, and Concurrency

The service is the only component that mutates MiMei `cur`. Clients submit intent through the shared API.

Every mutation includes:

- `base_version`: the committed version the client observed.
- `idempotency_key`: stable across retries of one user action.
- `device_id`, authenticated actor, security backend, and the grant IDs used for a delegated decision.

If `base_version` is current, the service validates invariants and authorization, mutates `cur`, writes an operation record, and creates one backup. Authorization is checked again immediately before this commit so expiry or revocation during a transfer takes effect. If the version or permission is stale, the service returns a structured conflict or denial without silently overwriting newer state.

Phase I uses one authoritative writer node. Approved providers are read/protection replicas, not competing writers. This avoids distributed directory merges while preserving portable committed data.

## 11. Synchronization Contract

Clients store the last observed commit version. A change response contains ordered operation records after that version plus the newest version. If the operation window is unavailable or validation fails, the client discards its projection and walks the committed tree again.

Minimum shared API data transfer objects are:

| DTO | Required purpose |
|---|---|
| `ObjectSummary` | ID, kind, display name, size, media type, modified time, state, version |
| `ListChildrenResponse` | Parent ID, ordered entries, current version, pagination cursor |
| `MutationResult` | Operation ID, result version, affected IDs, protection state |
| `UploadSession` | Upload ID, chunk size, received ranges, expiry, state |
| `TransferStatus` | Transfer ID, direction, bytes, phase, retryability, error |
| `ChangeSet` | From/to versions, ordered operations, continuation cursor |
| `DriveHealth` | Node, commit, publish, provider, capacity, and last-error state |

Protocol schemas are generated from a single versioned definition during implementation. Platform models may differ internally but cannot change field meaning.

## 12. Object State Machines

```text
Upload:  staged -> uploading -> verifying -> committing -> committed
                    |             |             |
                    +---------- failed/cancelled/expired

Object:  active -> trashed -> active      (restore)
                    |
                    +-------> purged       (new commit; ID never reused)

Protection: committed -> published -> provider_pending -> protected
                 |             |                 |
                 +---------- degraded/error <----+
```

Only `committed` upload state creates an active object. “Protected” means the configured provider policy has been observed as satisfied, not merely requested.

## 13. Structural Invariants

A commit is rejected unless all of these are true:

- Exactly one drive root exists and matches `drive.json`.
- Every active non-root object has exactly one active parent; every trashed object has exactly one retained trash root.
- Every non-root physical object directory name equals its object ID; `root` is the defined exception.
- No folder is its own ancestor.
- Sibling display names are portable-unique under the normalization rule.
- A file has one valid `payload.bin`; a folder has no authoritative payload.
- Every JSON object's schema, ID, and kind match its location and envelope.
- Every referenced policy and device exists or is explicitly marked external/legacy.
- Every delegated operation cites active, valid grants whose rights and stable scope cover the action.
- Every revocation is append-only, signed by an authorized issuer, and takes precedence over its grant.
- Every catalog record names the stable object it describes and never acts as the object's parent or location authority.
- A tombstone identifies a real removed object or retained historical reference.
- Active objects never occupy reserved `.system` paths; retained trash objects are allowed only below `.system/trash`.
- Ciphertext size, chunk count, authentication tags, and digests are consistent.
- The operation record describes every visible mutation in the commit.

Validation runs before backup. A periodic read-only integrity scan reports damage but does not rewrite history automatically.

## 14. Schema Evolution and Migration

Schema names include a major version. Additive optional fields do not change the major version. A breaking semantic or storage change creates a new schema such as `lifedrive.file/v2`.

A migration:

1. Opens a retained version read-only.
2. Copies and transforms it into working `cur`.
3. Validates the complete tree.
4. Creates a new backup with a migration operation record.
5. Leaves all earlier MiMei versions untouched.

Clients that cannot safely interpret a newer required schema open the drive read-only and explain that an upgrade is required.

## 15. Local Caches and Offline Copies

Web IndexedDB and mobile SQLite may contain object summaries, search terms, transfer checkpoints, and observed versions. Mobile offline files may contain encrypted payloads and a protected local key reference. These stores:

- Are device-specific and not synchronized as authoritative content.
- Can be erased and rebuilt.
- Must be encrypted or protected using platform facilities.
- Are cleared on sign-out according to the user's offline-retention choice.
- Never permit a local row to override committed MiMei data.

Application sessions and key handles are deliberately absent from MiMei. They are short-lived device/service state, not portable drive content.

## 16. Export and Portability

A logical export reconstructs human-readable folder names and decrypts selected payloads to a user-controlled destination. A full metadata manifest records object IDs, hierarchy, timestamps, media types, and source versions. It excludes raw keys unless the user explicitly performs a separately protected recovery-key export.

An administrative raw export may preserve the encrypted MiMei tree for disaster recovery. The UI must distinguish this from a normal readable file export.

## 17. Data-model Acceptance Criteria

The contract is ready for implementation when:

1. The same fixture tree can be parsed on web, iOS, and Android.
2. Each client produces byte-compatible encrypted chunks from published test vectors.
3. Rename and move preserve object IDs; copy creates new IDs.
4. A failed upload leaves no committed child.
5. Repeating an idempotent mutation produces one logical result.
6. A stale base version returns a conflict without overwriting data.
7. Trash and restore preserve identity and hierarchy.
8. A cache-free client reconstructs the same object graph from MiMei.
9. Schema validation detects cycles, duplicate sibling names, missing payloads, and malformed envelopes.
10. Commit, publication, and provider protection are independently observable.
11. A missing, revoked, expired, malformed, or out-of-scope grant fails closed before commit.
12. A raw owner key, key path, session token, or unwrapped content key never appears in MiMei or diagnostic exports.
13. An internal catalog record remains associated with the same object after rename and move, and stale derivations are invalidated after payload replacement.
