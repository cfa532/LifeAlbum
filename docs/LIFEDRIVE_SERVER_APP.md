# LifeDrive Server Application Design

**Status:** Phase I architecture baseline  
**Component name:** LifeDriveServerApp  
**Runtime:** Leither application server  
**Language:** Go source interpreted by the Leither ixgo MApp runtime
**Dependencies:** No third-party libraries, packages, frameworks, or runtime module loader  
**Storage:** File-type MiMei only

## 1. Purpose

LifeDrive needs a server application between the web, iOS, and Android clients and the Leither storage node. The server is not an optional administrative tool. It is the authoritative foreground-service boundary for Phase I.

LifeDriveServerApp follows the proven structural model of TweetBackendApp:

- One flat package named `lapp` with one exported `RunMApp` dispatcher.
- Each dispatched entry receives Leither-provided `request` and `args` values and returns a JSON-compatible result.
- Binary transfer data travels through `args`; request metadata remains in `request`.
- Server entries call the built-in `lapi` surface directly.
- Entries compose shared Go functions inside the same invocation, avoiding recursive MApp dispatch.
- Logging uses Leither's built-in debug and error facilities.
- Deployment uses the Leither application lifecycle rather than a separate Node.js service.

TweetBackendApp is a structural precedent, not a storage precedent. Its database-style MiMei calls must not be copied into LifeDrive. LifeDriveServerApp uses File-type MiMei and file APIs exclusively for authoritative data.

## 2. Product Boundary

Inoku is designed and presented as a standalone cloud drive. Its user interface must be complete and understandable without referring to another product.

Phase I deliberately keeps the storage model equal to the visible filesystem. Directories express relationships, file names are stored names, and file bytes live at their visible paths. No catalog, per-object JSON, relationship JSON, or separate payload object is required by the fundamental drive.

Future enrichment may track capture time, event candidates, timeline placement, topics, themes, places, and similar signals. Such metadata must remain an optional private sidecar that never becomes necessary for listing, opening, moving, exporting, or recovering the ordinary drive tree.

## 3. System Position

```text
Inoku clients
Vue web | Swift/UIKit iOS | Kotlin Android
                         |
              versioned LifeDrive API
                         |
              LifeDriveServerApp inside Leither
        request validation | native owner authorization
        drive operations | range reads | chunked uploads
                              |
                     built-in Leither operations
                         |
                  built-in lapi
                         |
Leither node
File-type MiMei | versions | local IPFS datastore | private-local policy
```

Clients never invoke privileged Leither operations directly. They express user intent through the LifeDrive API. The server validates the native SID, MiMei right, action, object scope, and request shape before translating that intent into an allowlisted Leither operation. Expected-version and persistent idempotency enforcement remain hardening work where an entry does not already provide natural idempotence.

## 4. Server Responsibilities

LifeDriveServerApp owns:

- API version negotiation and request validation.
- Request IDs, stable error codes, and safe diagnostic logging.
- Native owner SID and MiMei-right authorization, including empty-drive initialization.
- Sign-out through native Leither logout; device proof, refresh, and revocation remain deferred.
- Drive discovery, deterministic creation, and authoritative-node routing.
- Reads from committed `last` state.
- Serialized mutations against `/appDrive`, followed by one flush and `MFSetCid` commit.
- Folder and file operations using normalized canonical paths.
- Streamed-upload validation, bounded temporary storage, length verification, and serialized commit.
- Download information and verified range delivery.
- Trash, restore, purge, and version recovery orchestration.
- Private-local distribution status and owner-managed Leither datastore capacity.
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

### 5.1 Flat Go MApp Only

The deployed server source is one flat Go package named `lapp`, compiled by Leither's ixgo interpreter. It must not require downloaded modules, a native companion process, a web framework, an ORM, or third-party cryptography, validation, logging, or utility packages. Only packages registered by the installed Leither runtime may be imported.

Shared validation, security, routing, and commit helpers are ordinary Go functions. Internal composition stays within one `RunMApp` invocation so it does not pay another interpreter dispatch or create a second authorization surface.

### 5.2 Entry Shape

Every dispatched entry follows one conceptual shape:

```text
RunMApp dispatcher(request, args)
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
  -> query the appId after backup with the same publisher identity
  -> publish that appId with the same identity (`mimei publish --mid <appId>`)
```

The application `appId` is determined by the publisher identity and application directory name and becomes publishable after `lapp backup`. The publish command must query the authoritative `appId` after the successful backup instead of embedding it in the script. Every lifecycle command must use the same publisher identity; omitting a configured key only for publication would switch to the node identity and address a different application.

The browser build is packaged in the same `lifeDrive` directory as the MApp entries, using the TweetWeb-proven top-level-object layout: `index.html` with inline CSS and the separate browser script `lifedrive.js`. LifeDrive does not reuse TweetWeb's exact `index_entry.js` filename because Tahoe V0.24.05 derives the short name `index` from `index.html`, `index_entry.js`, and `index.css`, then rejects the package as a duplicate entry. A Leither-bound domain supplies TweetWeb's provider-selecting bootstrap and exposes the application ID, provider addresses, and selected node through `window.getParam()`. Tahoe's direct LAN URL `/entry?aid=<app-mid>&ver=last` instead returns the application `index.html` without `window.getParam()` or asset rebasing. LifeDrive therefore includes a small inline loader: it prefers the domain bootstrap when present, otherwise reads `aid` and `ver` from the direct URL, selects the current node origin, and loads `/mm/<app-mid>:<version>/lifedrive.js`. The production bundle embeds neither a deployment-specific MID nor a node IP. No node-root route or `/lifeDrive/` URL prefix is needed. The installer calls AV1's fixed registration gateway, while AV1 performs the domain binding with its protected `hostkey.cfg`; local-only setup prints a direct LAN URL instead.

During registration, the user chooses one canonical LifeDrive username and a local password in the node's terminal setup command. AV1 checks the username before the local Leither account is changed. After that account and its drive grant are created, setup immediately sends the same normalized username and the newly published household app MID to AV1 for a final locked recheck, reservation, and `<username>.inoku.uk` binding. The AV1 registry derives a deterministic username MID with its single retained program identity and the fixed tuple `("", "inoku.username/v1", canonicalUsername, 2, 0x07276704)`, plus a reverse binding MID from the app MID using `inoku.app-binding/v1`. Both records are committed locally with `MMBackup` and are never published or provided. A conflicting local record rejects a different registration; repeating the same username and app MID is idempotent so domain binding can recover from a transient failure. The private registry records enforce a one-to-one mapping rather than proving write authority: the LAN publisher identity and owner login still control application and data mutations, while AV1's node identity controls username reservation, domain creation, and rebinding.

The installer keeps the owner password in process memory only. Its availability request sends AV1 only the normalized username; its final self-service registration sends only the username and app MID. AV1 rate-limits requests and runs the serialized registry operation and `mimei setdomain` as its protected program user, without a `-k` argument, so `hostkey.cfg` remains the domain authority. The endpoint cannot accept raw Leither commands, key paths, domains outside `inoku.uk`, or caller-selected MiMei derivation parameters.

Native owner login may precede the drive's first immutable version. In that one state, `access_check` first attempts `last`, verifies the same MiMei right against `cur` when `last` does not exist, and the web client immediately invokes `drive_open`. `drive_open` flushes `/appDrive` once and assigns the resulting CID with `MFSetCid`, establishing the initial `last` before ordinary reads. The fallback never selects a different MID and does not bypass the caller's native right.

Application backup packages the executable server application. It must not be confused with the File-type MiMei backup used later by a running LifeDrive entry to commit a user's drive mutation. The two operations share the word “backup” but have different subjects, identifiers, and correctness boundaries.

Application publication is complete only after upload, application backup, App MID verification, and `mimei publish` all succeed under the same identity. Uploaded files may be visible in application `cur` after a client-side timeout; they are not the active web or MApp release until backup advances `last`. Deployment tooling therefore reports failure and preserves the prior active version instead of claiming that `cur` is deployed.

The deployment script and all application entries may be versioned. Private keys, certificates, passports, and other deployment credentials may not be stored in the application directory or source repository.

## 6. File-Type Storage Rules

### 6.1 Mandatory Boundary

LifeDriveServerApp must not create or use database-type MiMei for drives, users, sessions, metadata, operations, search, or queues. Database-oriented `Get`, `Set`, hash, sorted-set, or list calls used by TweetBackendApp are not part of the LifeDrive persistence design. Optional profile presentation fields are stored as a JSON object in a deterministic user-profile File MiMei, not as a user database or a hidden drive-tree entry. Its avatar is an IPFS object referenced from that profile MiMei.

The server uses the File-type operations corresponding to Leither's `mimei` and `files` command families:

- Create and open File-type MiMei.
- Read and list committed files and directories.
- Create directories and attach files to `cur`.
- Copy, move, and remove file-tree entries.
- Back up `cur` to create the next `last` version.
- Inspect, restore, release, and retain versions.
- Keep household drive state local: do not publish, provide, advertise, or synchronize the File MiMei.

Exact Go `lapi` methods and import availability are confirmed against the installed Leither runtime during the server foundation spike. Those names remain inside a small first-party adapter so the public API and business rules do not depend on an unstable low-level symbol.

### 6.2 Read and Write Authority

- Normal reads use `last` or an explicitly requested immutable version.
- Mutations update the authoritative node's `/appDrive` Files tree.
- One server mutation writes every related file before one flush and `MFSetCid` commit.
- The server never exposes an incomplete working-tree CID as committed data.
- The local File-MiMei commit is final for ordinary household storage; no publication or provider advertisement follows it.

### 6.3 Single Writer

One Leither node is the authoritative writer for each drive in Phase I. The server serializes commits per drive. Every mutation carries the expected committed version and an idempotency key.

If the expected version is stale, the server either performs a defined safe rebase or returns a structured conflict. It does not silently overwrite newer state. If a response is lost after backup, a retry resolves the prior operation by idempotency key rather than committing it twice.

## 7. Transfer Design

### 7.1 Upload

1. The client calls `upload_begin` with canonical destination metadata and a declared length.
2. The Go MApp validates the owner SID, path, length, and object scope, then opens a Leither temporary file.
3. The client sends adaptive binary chunks to `upload_write` with explicit offsets. It starts at 1 MiB, may grow to 4 MiB after fast successful requests, and shrinks after slow requests; the complete payload is never buffered in browser or MApp memory.
4. `upload_complete` verifies the assembled length, rejects destination collisions, and attaches the temporary file at `/appDrive/<path>`.
5. It flushes `/appDrive` once and commits the resulting directory CID to the File MiMei.
6. Publication and replica work continue as separate observable states.

An abandoned or corrupt upload remains temporary and never appears in `last`; `upload_abort` closes its handle. The acknowledged offset returned for every chunk supports retrying from the last confirmed range.

### 7.2 Download

The server authorizes the canonical path against a committed version and supports bounded range reads directly from that path. The API provides length, media type, and content disposition separately from the bytes. Decryption occurs on the authorized client whenever the active encryption profile permits it.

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

### Implemented demo vertical slice

The current implementation uses a smaller concrete entry set while the full v1 entry catalog above remains the target contract:

- `drive_open`, `drive_list`
- `folder_create`
- `upload_begin`, `upload_write`, `upload_complete`, `upload_abort` (primary Leither-only upload path)
- `file_get_info`, `file_read`
- `object_move`, `object_copy`
- `object_trash`, `trash_list`, `trash_restore`, `object_purge`

The default household drive is resolved deterministically with File MiMei type `1`, extension `lifedrive.app-drive/v1`, and mark `lifeDrive`. Its node-local owner is registered once and granted native MiMei rights. Normal LAN uploads enter through Leither RPC, assemble in a Leither temporary file, are referenced under `/appDrive`, flushed, and committed to the File MiMei; readers open `last`.

Normal rename and move use `FilesMv`; copy uses `FilesCopy`. Trash remains filesystem-native: a root object is moved to `/.lifedrive-trash/<encoded-original-path>`, which preserves folder subtrees and makes the original location reversible without a JSON record. Restore moves that entry back to the original or selected parent, and purge uses recursive `FilesRm`. Each successful logical mutation flushes `/appDrive` and commits its root CID with `MFSetCid`.

## 9. Internal Metadata Tracking

Phase I does not create a JSON catalog or metadata graph. The directory tree and visible files are sufficient for standalone cloud-drive functions. The one exception is the separate optional user-profile File MiMei. Its JSON object and referenced avatar CID cannot determine drive file existence or hierarchy.

If later features require facts that Leither's filesystem does not supply—such as starred state, capture-time correction, or enrichment candidates—they may use a reserved private sidecar area. Sidecars are optional, must be rebuildable or exportable, and must never replace filesystem paths as the authority for file existence or hierarchy.

## 10. Security Boundary

The server is the enforcement point for native Leither owner authentication:

- A configured key handle resolves to the deployment's Leither author key file outside the repository and MiMei.
- A client never supplies a key filename, raw command, passport path, or low-level right value.
- The browser obtains an expiring SID from native username/password `Login` and stores it only in session storage.
- Every protected entry authorizes an allowlisted action by opening the fixed `lifeDrive` resource with that SID.
- Privileged Leither calls are allowlisted by server action.
- Logs and responses exclude keys, key paths, file bytes, and raw exception objects.

The same boundary will later add delegated and anonymous-link rights without changing storage operations.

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

- Package and run a minimal flat Go Leither application dispatcher.
- Confirm request, binary `args`, response, logging, and internal application calls.
- Confirm the Go `lapi` methods corresponding to required File-type MiMei and temporary-file operations.
- Record unsupported runtime capabilities before freezing the adapter.

### Server milestone 1 — Read-only vertical slice

- Implement health, capabilities, session proof, drive open, state, object get, and child listing.
- Read one real File-type MiMei from `last`.
- Return stable response and error envelopes to the Vue client.

### Server milestone 2 — First complete file path

- Implement resumable upload, size verification, direct final-path placement, one `/appDrive` flush plus `MFSetCid` commit, and range download.
- Demonstrate one file traveling from the browser into Leither and back unchanged.

### Server milestone 3 — File management

- Implement folders, rename, move, copy, trash, restore, purge, operation history, idempotency, and conflicts.

### Server milestone 4 — Private storage and recovery

- Implement private-local status, owner-managed `StorageMax`, version inspection, and guarded restore without publishing the drive.

### Server milestone 5 — Multi-client and hardening

- Stabilize the v1 contract for web, iOS, and Android.
- Harden key custody, logging, resource bounds, cleanup, restart recovery, and compatibility-security disclosure.

## 13. Acceptance Criteria

LifeDriveServerApp's Phase I foundation is acceptable when:

- It is deployable as one flat interpreted Go Leither application.
- It has no third-party runtime dependency or package installation step.
- No authoritative path uses database-type MiMei or database-style persistence calls.
- Clients perform privileged storage work only through versioned server entries.
- A large upload is streamed with bounded memory and remains invisible until the complete tree CID is committed.
- A lost response cannot duplicate a committed mutation.
- Reads use committed versions and stale writes never silently overwrite them.
- The same file is visible and downloadable through web, iOS, and Android contracts.
- Optional event, timeline, topic, and theme metadata remains private and independent of the primary UI.
- Clearing every rebuildable cache does not lose the ordinary drive directory tree or file contents.

## 14. Final Server Statement

> LifeDriveServerApp is a dependency-free flat Go MApp interpreted by Leither. It is the authoritative service boundary for Inoku clients, maps cloud-drive operations to one File-type MiMei directory tree marked `lifeDrive`, commits flushed `/appDrive` roots with `MFSetCid`, and keeps unfinished Leither security behind one replaceable compatibility layer.
