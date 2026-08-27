# LifeDrive: Direct File MiMei Cloud Drive Design

**Status:** Phase I implementation baseline

**Client name:** Inoku

**Project name:** LifeDrive
**Storage:** Leither File MiMei

## 1. Product Definition

LifeDrive is a standalone personal and household cloud drive. It stores files and folders on Leither-backed devices and exposes them through web, iOS, and Android clients.

The current household experience creates one native Leither owner during terminal setup. The owner name is also the default public `inoku.uk` subdomain label; public-address registration may be skipped for LAN-only use, but local owner authentication is still required. The server resolves one deterministic drive marked `lifeDrive` for the published application. Delegated sharing, anonymous upload links, and multi-server owner identity remain later upgrades.

## 2. Core Decisions

### 2.1 File Type Exclusively

Authoritative data uses File MiMei type `1`. Database MiMei and database calls are excluded from the storage foundation.

### 2.2 The MiMei Is the Drive

The File MiMei root is the drive root. LifeDrive does not place an object database above it.

```text
MMCreate(authorSid, APP_ID, "lifedrive.app-drive/v1", "lifeDrive", 1, rights)
```

The deterministic mark resolves the same household drive on every call.

### 2.3 Paths Are Relationships

Directory nesting is the authoritative parent-child model. A file at `/Photos/picnic.jpg` is not wrapped in an opaque object directory; it is stored at `/Photos/picnic.jpg`.

### 2.4 No Required JSON Layer

Fundamental folder, upload, list, and download operations do not create JSON. Optional sidecar metadata may be introduced later for a concrete standalone-drive feature, but it cannot replace the filesystem as authority.

### 2.5 Commit Through MiMei Versions

Writers mutate the `/appDrive` Files tree, flush it, and assign its root CID to the File MiMei with `MFSetCid`. Readers use `last`. Publication and distributed provision are separate from local commit.

## 3. Architecture

```text
Vue web | Swift/UIKit iOS | Kotlin Android
                         |
             versioned LifeDrive API
                         |
        LifeDriveServerApp in Leither
validation | compatibility security | paths | transfers
                         |
                    built-in lapi
                         |
       File MiMei marked "lifeDrive"
directories | files | versions | IPFS content
```

The clients express cloud-drive intent. The server owns path validation, Leither sessions, mutation ordering, File-MiMei commits, safe errors, and future authorization.

## 4. Storage Topology

Phase I uses one MiMei:

```text
Drive mark: lifeDrive
Drive ext:  lifedrive.app-drive/v1
Drive type: File (1)
Drive root: /
```

Example:

```text
/
├── Photos/
├── Videos/
├── Documents/
└── Audio/
```

Partitioning by account, collection, or sharing boundary is deferred until it solves a demonstrated scaling or authorization need.

## 5. Server API Shape

Metadata, reads, mutations, and uploads use Hprose `RunMApp(entry, request, args)` against Leither's configured `/webapi/` endpoint. LifeDrive is one flat interpreted Go MApp. Upload chunks travel as binary `args` and use authoritative offsets. The browser starts at 1 MiB, grows fast successful transfers up to 4 MiB, and reduces the next chunk after a slow request; the MApp enforces the 4 MiB ceiling.

Current direct-tree entries:

- `drive_open`: resolve the deterministic File MiMei.
- `drive_list`: walk committed directories and return path-derived objects.
- `folder_create`: create a directory path and back up.
- `upload_begin`, `upload_write`, `upload_complete`, `upload_abort`: primary Leither-only upload path.
- `file_get_info`: inspect a committed path.
- `file_read`: read a committed byte range.

Implemented server entries map rename, move, copy, trash, restore, and purge directly to filesystem operations.

## 6. Workflows

### 6.1 Resolve Drive

1. Obtain the author session.
2. Call deterministic `MMCreate` with mark `lifeDrive` and type `1`.
3. Return the MiMei ID and root path.

The browser must first obtain a native Leither SID for the registered node-local owner. The publisher/host identity resolves the drive; the owner SID must have native MiMei rights to open it.

### 6.2 Create Folder

1. Normalize the parent path and validate the folder name.
2. Resolve `lifeDrive` and the writable `/appDrive` tree.
3. Create missing directory segments.
4. Flush `/appDrive` and commit its root CID with `MFSetCid`.
5. Return the committed canonical path.

### 6.3 Upload File

1. Validate the destination and declared size.
2. Stream the HTTP request body directly to a temporary file on the authoritative node.
3. Verify the received size and add the local file to IPFS.
4. Reference the returned file CID at the final `/appDrive` path.
5. Flush `/appDrive` to obtain the complete directory CID.
6. Commit that CID to the File MiMei.
7. Return the canonical path and committed object.

An existing target path produces a conflict. Replacement will be an explicit later operation.

### 6.4 List and Download

Listings walk the committed `last` directory tree and infer the minimum response metadata from file entries. Downloads open the requested committed path and return bounded byte ranges.

### 6.5 Rename, Move, Copy, and Trash

These operations preserve normal filesystem expectations:

- Rename changes one path component.
- Move changes the parent directory.
- Copy duplicates a file or subtree to a conflict-free destination.
- Trash moves the item into `/.lifedrive-trash/<encoded-original-path>`, preserving its original location without JSON metadata.
- Restore moves it back when the original destination is available.
- Purge removes it recursively and commits the result.

Each logical operation ends by flushing `/appDrive` and calling `MFSetCid` with the resulting root CID.

## 7. Client Responsibilities

### Web

- Vue user interface and local preview cache.
- Hprose calls to the server application.
- Chunked uploads and transfer progress.
- Path-aware folder navigation.

### iOS

- Swift with UIKit for native performance.
- Background URL/session integration when the network contract is stabilized.
- Native preview, share sheet, Files integration, and secure local cache.

### Android

- Kotlin native application.
- WorkManager-based background transfers after the network contract is stabilized.
- Native preview, share intents, document provider integration, and secure local cache.

Clients may keep local item IDs for UI stability, but the Phase I remote identity is the canonical File MiMei path.

## 8. Security

All privileged operations pass through the shared Go authorization boundary. It requires an expiring SID returned by Leither's username/password `Login`, derives the drive with the publisher identity, and verifies the caller's native MiMei rights by opening `last` for views or `cur` for mutations. A newly granted empty drive has no `last` yet, so its first owner check falls back to the same MiMei's `cur` rights and immediately initializes the first committed root through `drive_open`. Every upload chunk is authenticated before it is written.

The username/password key remains on the physically owned node. The browser stores only the SID in session storage. The publisher or node host key is the recovery root and can rerun owner setup to restore a grant; it is never sent to the browser or stored in the application directory.

The local owner name and public subdomain label are one canonical username. Before local account creation, setup asks AV1 to check that name under one fixed registry identity. After the account and drive grant exist, AV1 performs a final locked recheck, reserves the deterministic username MID, and immediately binds `<username>.inoku.uk` to the household app MID. The public username is not derived under each household's publisher identity, because different LifeDrive publishers would otherwise produce separate MIDs for the same name.

A self-hosting owner opens a terminal on the physically controlled Leither node and runs `npx --yes @inoku/lifedrive`. The npm package contains the installer, checksum, and matching LifeDrive bundle, so the post-npm setup does not depend on a second GitHub download. The installer verifies the bundle, discovers the running Leither root, publishes the Go MApp and web app with the retained node identity, creates the native local owner, disables any retired 8011 companion, and asks AV1 for the selected public address. The owner password exists only in setup process memory while `auth.SetUserInfo` runs. A rerun offers to keep the password or replace it; `--recover` goes directly to replacement. After setup, ordinary use moves entirely to the LifeDrive webpage.

Application deployment is versioned separately from drive data. `lapp uploadapp` fills application `cur`; `lapp backup` must succeed before the new application becomes `last`; only then is the unchanged App MID published. A timeout or failure before backup leaves the prior web and MApp version active even if the new files are visible in application `cur`. The File MiMei holding uploaded drive content is never published or provider-advertised by this lifecycle.

AV1 exposes a narrow TLS availability endpoint and self-service registration endpoint backed by its program user. Availability checking is read-only and receives only the username. Final registration contains only the same username and household application MID. AV1 rate-limits requests and serializes deterministic forward and reverse reservations: one username maps to one app MID and one app MID maps to one username. These reservation records remain local, committed AV1 MiMei state and are never published or provided; only domain resolution is public. Repeating the same pair is idempotent and any different pairing is rejected. AV1 keeps `hostkey.cfg` and performs `mimei setdomain` without `-k`, exposing no general node authority. The app MID is not treated as a credential; this simple phase does not prove publisher-key possession, while the separate LifeDrive owner login continues to protect data access. The LifeDrive owner never needs an AV1 account, enrollment code, or console access.

Key files remain outside the source tree and Git repository regardless of filename.

## 9. Concurrency and Failure Handling

Phase I assumes one authoritative writer. Upload bytes remain temporary until completion. A failed mutation does not update the File MiMei CID; ordinary readers continue using the previous `last` tree.

SSH installation is a resumable local-first sequence: release installed, application published, local owner ready, retired stream service disabled, public address registered. Loss of internet or AV1 stops only the public-address step. The local owner and drive remain ready, and the address can be retried without changing the deterministic app or drive identity.

Later hardening adds per-drive commit serialization, expected-version checks, persistent idempotency keys, restart-safe upload sessions, quotas, and integrity verification.

## 10. Private Storage and Recovery

`MFSetCid` is the final household File-MiMei commit boundary after `/appDrive` has been flushed. LifeDrive does not publish that drive MiMei, register it as a provider, or advertise uploaded files. Publishing the application package so browsers can open LifeDrive is a separate deployment operation and does not publish the owner's drive data.

The owner-only Settings screen reads the running node's `ds/config` `Datastore.StorageMax` value and can replace it with a whole decimal-gigabyte limit. `StorageMax` applies to the complete Leither datastore, including LifeDrive and any other local Leither data; it is not a per-drive quota. The MApp derives the configuration location from the running Leither process, never accepts a path from the browser, changes only that JSON value with an atomic local replacement, and never returns the path or configuration contents. After a change, LifeDrive tells the physical node owner to restart the Leither service through its existing service manager, or restart the server. A browser request never attempts either action.

Version recovery uses Leither's MiMei version and restore functions. The direct filesystem model makes an exported or restored version understandable without a catalog rebuild.

## 11. Development Stages

### Stage 1 — Direct Storage Vertical Slice

- Resolve deterministic `lifeDrive` File MiMei.
- Create folders directly.
- Upload one file to a visible path.
- List the tree from `last`.
- Read the same bytes back.

### Stage 2 — File Management Vertical Slice

- Rename, move, and copy mutate canonical paths below the `/appDrive` Files work root, then flush and commit with `MFSetCid`.
- Trash, restore, and purge use the hidden path-preserving trash directory.
- The web client applies path conflict UX and batch operations through the server entries.
- Native-client parity and concurrency hardening remain subsequent work.

### Stage 3 — Native Clients

- Implement the stable server contract in UIKit/Swift and Kotlin.
- Add background transfer and native preview integrations.

### Stage 4 — Reliability

- Commit serialization, idempotency, restart recovery, capacity management, quotas, and integrity checks.
- Private-local health, client refresh, and guarded restore; drive publication remains disabled.

### Stage 5 — Accounts and Sharing

- Optional registration and per-account deterministic drive marks.
- Device identity, delegated rights, revocation, and auditable sharing.

### Stage 6 — Optional Metadata

- Add only metadata required by standalone LifeDrive features.
- Keep event, timeline, topic, and theme tracking private and outside the fundamental filesystem contract.

## 12. Initial Non-Goals

- Database MiMei persistence.
- A mandatory JSON catalog or object wrapper.
- Public anonymous access to the gen8 Leither API.
- Multi-writer conflict-free replication.
- Fine-grained production sharing before Leither security is ready.
- LifeAlbum-specific concepts in the standalone drive UI.

## 13. Acceptance Criteria

- The server application remains a dependency-free flat Go MApp interpreted by Leither.
- The default drive is resolved with mark `lifeDrive` and File type `1`.
- A registered node-local owner can log in, while an absent, expired, or unauthorized SID is denied.
- A folder maps to a real directory path.
- A file maps to a real file path.
- Upload, File-MiMei commit, listing, and download work without JSON catalogs.
- Ordinary reads use committed `last` state.
- The web, iOS, and Android contracts can express the same paths and byte ranges.
- Keys remain outside the repository.

## 14. Final Architecture Statement

> LifeDrive is a direct filesystem service over one deterministic Leither File MiMei. The MiMei is the drive, directories are relationships, visible files are stored files, and a flushed `/appDrive` root committed with `MFSetCid` is the File-MiMei commit boundary.
