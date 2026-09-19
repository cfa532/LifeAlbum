# LifeDrive Phase I: Direct File MiMei Data Model

> Storage update (2026-09-19): [Hybrid Storage](LIFEDRIVE_HYBRID_STORAGE.md) is authoritative for household storage: the database catalog, per-request transactions with batched backups, migration and client reconciliation. Conflicting file-tree and roll descriptions below are historical.

**Status:** Phase I baseline

**Storage authority:** One File-type MiMei directory tree

**Default drive mark:** `lifeDrive`
**Local owner:** Required by the current web implementation
**Public address:** Registered by default; `--skip-domain` keeps setup LAN-only

## 1. Purpose

LifeDrive uses Leither's File MiMei as a cloud-drive filesystem. Phase I does not place a database or JSON object graph above that filesystem. Directories, names, and file paths remain the authoritative content model; a separate deterministic File-type MiMei stores the authenticated user's optional JSON profile without becoming a file catalog.

The username and AV1 subdomain are control-plane identity, not part of the drive tree. The deterministic drive remains keyed by the published application ID, extension, fixed mark, type, and publisher identity. Changing or retrying public-address registration never migrates file content or publishes the drive MiMei.

## 2. Default Drive Identity

The household drive is resolved deterministically:

```text
appId:  request.aid supplied by the active Leither application runtime
ext:    lifedrive.app-drive/v1
mark:   lifeDrive
type:   1 (File)
right:  0x07276704 (packed Linux-style MiMei permission groups)
```

Conceptually:

```js
driveMid = MMCreate(authorSid, request.aid, DRIVE_EXT, "lifeDrive", 1, DRIVE_RIGHT)
```

For a non-auto mark, repeated calls with the same creation inputs return the same MiMei ID. `MMCreate` returns the MiMei ID; `MMOpen` returns an operational session for `cur` or `last`.

The right is a `uint64` composed of Linux-style permission groups. Within each group, read is `4`, write is `2`, and execute/use is `1`, and the bits are combined in the same manner as a Unix file mode. The full `0x07276704` value contains multiple groups; it is not equivalent to a single three-bit `rwx` mode. LifeDrive grants this packed value to the owner's stable UID with `MMSetRight` and Leither checks it when an authenticated SID for that UID calls `MMOpen`.

There is no user ID in the initial household configuration. A future account system may derive separate drive MiMeis from stable account IDs without changing the structure of the default drive.

## 3. Canonical Tree

The root of the File MiMei is the root of the user's drive:

```text
/
├── Family photos/
│   ├── picnic.jpg
│   └── 1998 — Summer in Hangzhou.jpg
├── Home videos/
│   └── birthday.mp4
├── Letters & documents/
│   └── passport.pdf
└── Dad's voice — Sunday lunch.m4a
```

The model has no required `catalog.json`, `object.json`, relationship file, or `payload.bin`. The visible file is the stored file. The visible directory is the stored directory.

## 4. Paths and Identity

Phase I uses the normalized absolute path as the remote object identifier:

```text
/Family photos/picnic.jpg
```

The parent identifier is the normalized parent path. The root parent is represented as `root` in API responses and `/` inside the storage adapter.

A rename or move changes the canonical path and therefore changes the Phase I remote identifier. Clients may retain a local UI identifier while associating it with the current remote path.

Path validation rules:

- Paths are absolute within the drive and never address the host filesystem.
- Empty path segments are collapsed.
- `.` and `..` are rejected.
- NUL and backslash are rejected.
- A single file or folder name cannot contain `/`, backslash, or NUL.
- `.lifedrive-trash` is reserved at the drive root and cannot be addressed through normal file APIs.
- The server, not the client, performs final normalization and conflict checks.

## 5. Filesystem Metadata

The server derives fundamental metadata from the File MiMei tree:

- Name from the path basename.
- Parent from the containing directory.
- Folder status from UnixFS entry type.
- Size and content identifier from Leither file information where available.
- Media kind and MIME type from Leither or conservative filename inference.

Creation time, starred state, descriptions, semantic tags, and similar attributes are not required for Phase I storage correctness. If needed later, they may be stored in a reserved private sidecar area. Sidecars must never become the authority for file existence or hierarchy.

## 6. Versions

- `/appDrive` is the writable Leither Files directory used to assemble the next tree.
- `last` is the most recent committed version used by ordinary reads.
- `release` is reserved for an explicitly stabilized public version.
- `MFSetCid` assigns the flushed `/appDrive` root CID to the File MiMei and advances `last`.

An incomplete upload remains in a temporary operating-system file on the authoritative node and is not referenced from `/appDrive`. A file becomes visible to ordinary clients only after the completed tree CID has been assigned to the drive MiMei.

## 7. Upload Transaction

1. Validate the proposed parent path, file name, declared length, and private-development access scope.
2. Stream one HTTP request directly to a temporary file on the authoritative node without buffering the whole payload in application memory.
3. Verify the received length.
4. Add the local temporary path to IPFS and obtain its content CID.
5. Resolve the deterministic `lifeDrive` MiMei and ensure the destination directory exists under `/appDrive`.
6. Reference the file CID at `/appDrive/<final-path>`.
7. Flush `/appDrive` and obtain its directory CID.
8. Assign that root CID to the File MiMei, creating the committed version exposed as `last`.
9. Read the committed file from `last`.

The older `MFOpenTempFile`/`MFSetData` MApp sequence remains available as a compatibility path. It is not used for normal LAN uploads because repeated `RunMApp` calls impose avoidable per-chunk latency.

The initial contract returns a conflict when the final path already exists. Explicit replacement semantics will be added separately so an upload never silently overwrites an existing file.

## 8. Folder Operations

Creating a folder resolves the drive, creates each missing directory segment under `/appDrive`, flushes the tree, and assigns its new CID to the drive MiMei. Repeating creation for an existing directory is treated as an idempotent success at the application layer.

Rename and move use `FilesMv`; copy uses `FilesCopy`. Each successful logical operation flushes `/appDrive` and commits its root CID with `MFSetCid`.

Trash is a hidden direct-filesystem convention:

```text
/.lifedrive-trash/<percent-encoded-original-absolute-path>
```

Moving `/Family photos/picnic.jpg` to trash creates one entry named from the reversible encoding of that full original path. A trashed directory keeps its subtree under that entry. Normal drive listing hides `.lifedrive-trash`; the dedicated trash listing decodes each top-level entry to recover its original path and display name. Restore uses `FilesMv` to the original or selected destination, and purge uses recursive `FilesRm`. No trash database or JSON record is required.

## 9. Listing and Reading

Listing walks `mm://<drive-mid>:last/<path>` with `FilesLs`. Recursive listing builds API objects directly from directory entries. Reading opens the committed path with `MMOpenUrl`, determines its size, and returns bounded ranges with `MFGetData`.

The client may cache bytes and UI state locally, but cache deletion must not affect the authoritative File MiMei tree.

## 10. Concurrency and Recovery

Phase I assumes one authoritative writer for the household drive. Server-side commit serialization is required before multi-device concurrent mutation is enabled.

If a mutation fails before `MFSetCid`, the prior File-MiMei `last` version remains authoritative. A later hardening milestone will add persistent idempotency keys, expected-version checks, and restart-safe upload session records.

## 11. Security Boundary

The server obtains its author session from Leither and never accepts key filenames from clients. Each caller supplies an expiring native Leither SID; `access_check` requires that identity to open the deterministic `lifeDrive` MiMei with the rights appropriate to the operation.

The drive key and deployment keys remain outside the repository regardless of filename.

## 12. Optional Future Metadata

The current owner profile is a dedicated deterministic File-type MiMei derived from the application ID, extension `lifedrive.user-profile/v1`, and stable mark `owner-profile`. It is shared by all approved owner devices rather than derived from a device UID. The resulting profile MiMei MID is LifeDrive's application-level owner-profile identifier. Its content is one JSON object containing the schema version, its own MID, display name, profile content, optional avatar CID and media type, and update time. Device UIDs remain internal to Leither authentication and rights assignment; the public name, private key, PPT, SID, and access rights are not stored in this JSON object.

Avatar bytes follow TweetWeb's proven temporary-file upload sequence: `MFOpenTempFile` → chunked `MFSetData` → `MFTemp2Ipfs`. When replacing an avatar, the profile mutation calls `MMDelRef` for the prior CID before attaching the new CID with `MMAddRef`; `MMBackup` then advances `last`. Removing an avatar calls only `MMDelRef`. The profile MiMei is private-local and is not published, provided, or advertised.

Optional metadata is allowed only for capabilities that the filesystem cannot express, such as:

- Starred or favorite state.
- A user-written description.
- Corrected capture time.
- Sharing policy finer than the whole MiMei.
- Private enrichment candidates.

Such data should be added only when a product feature requires it. It is not part of the fundamental upload, list, folder, or download path.

## 13. Invariants

- The authoritative drive is File MiMei type `1`.
- The deterministic mark is exactly `lifeDrive` in Phase I.
- The directory tree is the parent-child relationship model.
- Visible file bytes live at the visible file path.
- Ordinary reads use `last`.
- Completed logical mutations end by flushing `/appDrive` and committing its root CID with `MFSetCid`.
- No fundamental drive operation depends on Database MiMei or JSON catalogs; the optional user-profile File MiMei is not a drive catalog.
- Paths cannot escape the drive root.
- Private keys are never stored in the drive or repository.

## 14. Acceptance Criteria

The data model is ready for the Phase I vertical slice when:

1. Repeated drive resolution returns the same MiMei ID.
2. A folder created under `/appDrive` appears in `last` after its flushed root CID is committed.
3. A file can be uploaded to a visible path and read back unchanged.
4. Directory listing alone reconstructs the visible hierarchy.
5. No catalog or object JSON is required to locate the file.
6. An incomplete upload is absent from `last`.
7. A conflicting path is rejected rather than overwritten silently.
8. Rename, move, and copy update the committed tree directly.
9. Trash hides an item from normal listing, restore recovers it, and purge removes the trash entry without a metadata catalog.
