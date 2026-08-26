# LifeDriveServerApp

LifeDriveServerApp is the Leither-hosted backend for the Inoku foreground clients. It follows TweetBackendApp's plain JavaScript MApp structure: each callable entry is one self-contained JavaScript file that receives `request` and `args`, calls built-in `lapi` functions, and returns JSON-compatible data.

## Runtime contract

- Plain JavaScript only.
- No Node.js runtime, npm packages, framework, module loader, or third-party library.
- Every entry is wholly self-contained and ends by invoking itself with `(request, args)`. Leither V0.24.02 exposes a `require` function, but every module request fails with `GoError: Invalid module`; repeated helpers across entries are therefore intentional.
- File-type MiMei only for authoritative persistence.
- No database-style `Get`, `Set`, hash, list, set, or sorted-set persistence.
- Normal storage reads use committed `last` or an explicit immutable version.
- Privileged operations pass through `access_check` and fail closed while compatibility security is not configured.
- Responses use the LifeDrive v1 envelope and never serialize raw exceptions or requests.

Node.js may be used by developers for a syntax-only check. It is not a server dependency and is not deployed with the application.

## Entries

| Entry | Exposure | Purpose |
|---|---|---|
| `health` | Public | Basic service liveness and architecture identity |
| `server_capabilities` | Public | Report the installed JavaScript `lapi` functions required by LifeDrive |
| `access_get_security_mode` | Public | Disclose the active compatibility-security state |
| `access_check` | Internal | Central fail-closed authorization decision boundary |
| `drive_get_state` | Protected | Read MiMei information and version state after authorization |
| `drive_open` | Development protected | Resolve the deterministic File MiMei marked `lifeDrive` |
| `drive_list` | Development protected | Walk the committed directory tree in `last` |
| `folder_create` | Development protected | Create a directory path in `/appDrive`, flush the tree, and commit its CID |
| `upload_begin` | Legacy development fallback | Validate a destination path and open a temporary upload file |
| `upload_write` | Legacy development fallback | Write a bounded byte range with `MFSetData` |
| `upload_complete` | Legacy development fallback | Attach the verified file under `/appDrive`, flush the tree, and commit its CID to the File MiMei |
| `upload_abort` | Legacy development fallback | Close an abandoned temporary upload |
| `file_get_info` | Development protected | Inspect a committed file by path |
| `file_read` | Development protected | Read a bounded file range from `last` with `MFGetData` |
| `object_move` | Development protected | Rename or move a committed file or directory by canonical path |
| `object_copy` | Development protected | Copy a committed file or directory to a new canonical path |
| `object_trash` | Development protected | Move an item into the hidden drive trash and commit the updated tree |
| `trash_list` | Development protected | List reversible top-level trash entries without a metadata catalog |
| `trash_restore` | Development protected | Restore a trash entry to its original or selected parent |
| `object_purge` | Development protected | Recursively remove one trash entry and commit the updated tree |

`access_check` remains fail closed except for one explicit private-development compatibility grant. That grant is a feature gate rather than a credential: it can view and manage files, including trash and purge, only in the default `lifeDrive`. It cannot publish, delegate rights, or address another MiMei. A future production security backend will replace this development mode.

## File MiMei layout

The deterministic root is created or resolved with `MMCreate(authorSid, request.aid, "lifedrive.app-drive/v1", "lifeDrive", 1, 0x07276704)`. The application ID comes from the active Leither runtime request, so each publisher's `lifeDrive` application resolves its own household drive. The returned MiMei is the household `appDrive`; no registration or user ID is required in Phase I.

The MiMei directory tree is the data model. A visible path such as `/Family photos/picnic.jpg` is the stored file path, and directory nesting is the parent-child relationship. There is no global catalog, per-object JSON, relationship JSON, or separate payload MiMei in the fundamental drive layer.

LifeDrive uses the node Files tree at `/appDrive` as its single mutable assembly surface. Folder creation, upload completion, move, copy, trash, restore, and purge mutate paths below that root, call `FilesFlush` once for the completed mutation, and pass the resulting root CID to `MFSetCid`. These operations do not also call `MMBackup`: direct File-MiMei `cur` mutation plus `MMBackup` is a separate valid Leither workflow, but mixing both commit paths in one drive can commit a stale tree.

Upgrade note: a node that ran an earlier LifeDrive build may already have differences between its committed `last` tree and `/appDrive`, because older folder, move, and copy entries used the separate `cur`/`MMBackup` workflow. Before deploying this revision over real data, the operator must compare those trees and rebuild `/appDrive` from the intended committed version when they differ. The application does not guess which divergent tree should win.

The Phase I web client sends file bytes through the dependency-free `LifeDriveStreamServer` companion on the same gen8 node. One HTTP request streams into a temporary operating-system file. After length verification, the companion adds that local path to IPFS, references its CID at `/appDrive/<path>`, flushes `/appDrive`, and assigns the resulting root CID to the File MiMei. Ordinary lists and reads therefore never expose an unfinished upload. The MApp chunk entries remain as a compatibility fallback, not the preferred LAN transport.

Trash is implemented without JSON metadata. Each trashed root is moved to `/.lifedrive-trash/<encoded-original-path>`. The encoded name makes the original path reversible, keeps trashed folder subtrees intact, and prevents the hidden trash directory from appearing in normal drive listings.

## Private development client

When served through a Leither-bound domain, the web client reads the application ID and provider addresses from the bootstrap page's `window.getParam()` block. The node that served the page is used for `/webapi/`, and the companion upload service is reached on that host's configured stream port.

Local development falls back to the current gen8 private-network target:

```text
RPC endpoint: http://192.168.99.1:8002/webapi/
Application:  FKI2uZtAp6ZjUeecxQ4PvBq4bvK
Version:      last
RPC method:   RunMApp
```

Each MApp call has the form `RunMApp(entry, request, args)`. The request includes the application ID, `ver: "last"`, LifeDrive API version, request ID, and the temporary private-development compatibility grant. Metadata and ordinary operations use this interface. Large upload bytes use the streamed HTTP companion so they cross the LAN once without repeated MApp dispatch.

This private address is intentionally temporary. It is reachable only from a network that can route to gen8 and cannot be called by a normal public HTTPS page because of browser mixed-content and private-network restrictions.

## Leither API mapping

The capability entry recognizes the installed API families verified in the local Leither source:

- MiMei lifecycle: `MMCreate`, `MMOpen`, `MMClose`, `MMBackup`, `MMRelease`, `MMRestore`, `MMDelVers`.
- File sessions: `MMOpenUrl` for committed `mm://<mid>:last/...` reads. Streamed uploads use local `ipfs add`, `files cp`, `files flush`, and `mimei setcid`; the legacy MApp fallback uses `MFOpenTempFile`, `MFSetData`, `MFTemp2Files`, `FilesFlush`, and `MFSetCid`.
- File data: `MFSetData`, `MFGetData`, `MFGetSize`, `MFStat`, `MFGetMimeType`, and `MFReaddir`.
- Mutable file tree: current `Files*` names and legacy `FS*` names are detected separately so the adapter can be frozen against the installed runtime.
- Distribution: `MiMeiPublish`, `MiMeiProvide`, `MiMeiFindProvs`, `MiMeiSync`, `MiMeiIsProvider`, `MiMeiUnprovide`, and `MiMeiUnpublish` are probed independently. LifeDrive does not yet expose synchronization to clients. Any future synchronization entry must resolve the owner/provider first and skip `MiMeiSync` when the MiMei is owned by the same node; V0.24.02 can panic when self-sync has no other provider.

File-type MiMei uses the runtime data-type value `1`. This constant will be used only inside the future Leither adapter and will never be accepted from a client request.

## Deployment

The deployed Leither application name is `lifeDrive`. On the current node, the Leither root is `/home/pi/demo`, the application source directory is `/home/pi/demo/lifeDrive`, and the operator script is `/home/pi/demo/lifeDrive.sh`.

Deployment follows this order:

1. Request the MiMei service required by the target node.
2. Upload the `lifeDrive` application directory with `lapp uploadapp`.
3. Back up the uploaded application with `lapp backup -a lifeDrive`.
4. Query `lapp showapp --json` with the same publisher identity and extract the authoritative `app_id`.
5. Publish that `app_id` with the same publisher identity using `mimei publish --mid <appId>`.

The application `appId` is determined by the publisher identity and application directory name and becomes publishable after backup. The value passed to `mimei publish --mid` must therefore be queried after the successful backup; it must not be hardcoded or copied from another publisher's application.

The included `lifeDrive.sh` implements this sequence. It defaults to the node identity from `hostkey.cfg`; an existing installation created with a separate publisher key can set `LIFEDRIVE_PUBLISHER_KEY` and `LIFEDRIVE_PUBLISHER_CERT`. Domain binding is intentionally absent because `*.inoku.uk` bindings are administered separately on AV1 using AV1's node identity.

This application-package backup is separate from the File-type MiMei backups used as commit boundaries for users' drive data.

A private key or passport used for deployment must remain outside the application directory and repository. The deployment script may refer to a configured key basename or path, but key and certificate material must never be copied into this directory or committed, regardless of filename.

## Current limitation

This revision implements direct folder creation, upload, list, read, rename, move, copy, trash, restore, and permanent deletion for the isolated private-network development drive. Quotas, persisted resumable sessions, production authentication, delegated access, and publication remain future work. The compatibility grant must not be reused for production data or exposed through an unrestricted public node endpoint.
