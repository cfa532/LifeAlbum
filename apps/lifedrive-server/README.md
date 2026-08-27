# LifeDriveServerApp

LifeDriveServerApp is the Leither-hosted backend for the Inoku foreground clients. It follows TweetBackendApp's plain JavaScript MApp structure: each callable entry is one self-contained JavaScript file that receives `request` and `args`, calls built-in `lapi` functions, and returns JSON-compatible data.

## Runtime contract

- Plain JavaScript only.
- No Node.js runtime, npm packages, framework, module loader, or third-party library.
- Every entry is wholly self-contained and ends by invoking itself with `(request, args)`. Leither V0.24.02 exposes a `require` function, but every module request fails with `GoError: Invalid module`; repeated helpers across entries are therefore intentional.
- File-type MiMei only for authoritative persistence.
- No database-style `Get`, `Set`, hash, list, set, or sorted-set persistence.
- Normal storage reads use committed `last` or an explicit immutable version.
- Privileged operations pass through `access_check`, require an expiring native Leither SID, and fail closed unless that identity can open the drive with the required MiMei rights.
- Responses use the LifeDrive v1 envelope and never serialize raw exceptions or requests.

Node.js may be used by developers for a syntax-only check. It is not a server dependency and is not deployed with the application.

## Entries

| Entry | Exposure | Purpose |
|---|---|---|
| `health` | Public | Basic service liveness and architecture identity |
| `server_capabilities` | Public | Report the installed JavaScript `lapi` functions required by LifeDrive |
| `access_get_security_mode` | Public | Disclose the active native-security state |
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

`access_check` derives the deterministic drive with the application author identity, then calls `MMOpen` with the browser caller's SID. Views require access to `last`; mutations and deletion require access to `cur`. The caller UID is obtained from that same SID. A missing, expired, or unauthorized session is denied without falling back to an application secret.

## File MiMei layout

The deterministic root is created or resolved with `MMCreate(authorSid, request.aid, "lifedrive.app-drive/v1", "lifeDrive", 1, 0x07276704)`. The application ID comes from the active Leither runtime request, so each publisher's `lifeDrive` application resolves its own household drive. A native node-local account is registered once and granted rights to that MiMei by `lifeDrive-owner.sh`.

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

Each MApp call has the form `RunMApp(entry, request, args)`. The request includes the application ID, `ver: "last"`, LifeDrive API version, request ID, and the SID returned by native `Login(username, password)`. Metadata and ordinary operations use this interface. Large upload bytes use the streamed HTTP companion with the same SID so they cross the LAN once without repeated MApp dispatch.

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

The public npm launcher is the shortest installation path. Run it from the Leither root:

```bash
npx --yes @inoku/lifedrive
```

It accepts the same installer options, including an explicit Leither location:

```bash
npx --yes @inoku/lifedrive --leither-root /path/to/leither
```

The launcher downloads the public GitHub Release bootstrap. A node without npm can invoke that bootstrap directly:

```bash
curl -fLO https://github.com/cfa532/lifedrive-installer/releases/latest/download/lifedrive-install.sh
chmod +x lifedrive-install.sh
./lifedrive-install.sh --leither-root /path/to/leither
```

The private source repository publishes these assets and synchronizes the dependency-free npm launcher to the separate public `cfa532/lifedrive-installer` repository. The release workflow requires a `LIFEDRIVE_RELEASE_TOKEN` repository secret with permission to push source and workflow changes and create releases in that public repository; the source repository's default workflow token cannot publish across repositories.

The npm package is `@inoku/lifedrive`. The public repository's `publish-npm.yml` workflow publishes the package when a LifeDrive release is created. npm trusted publishing must authorize the public repository and that workflow; the workflow requests an OIDC identity and publishes with provenance. The npm scope and first package publication must be established once by the Inoku npm owner before automatic releases can continue.

The registry URL remains configurable until the production AV1 endpoint is provisioned. `--skip-domain` completes a fully usable local installation without a public address. `--recover` resets the saved owner password through the retained node identity and restores the existing drive grant without changing the app MID.

The deployed Leither application name is `lifeDrive`. On the current node, the Leither root is `/home/pi/demo`, the application source directory is `/home/pi/demo/lifeDrive`, and the operator script is `/home/pi/demo/lifeDrive.sh`.

Deployment follows this order:

1. Request the MiMei service required by the target node.
2. Upload the `lifeDrive` application directory with `lapp uploadapp`.
3. Back up the uploaded application with `lapp backup -a lifeDrive`.
4. Query `lapp showapp --json` with the same publisher identity and extract the authoritative `app_id`.
5. Publish that `app_id` with the same publisher identity using `mimei publish --mid <appId>`.

The application `appId` is determined by the publisher identity and application directory name and becomes publishable after backup. The value passed to `mimei publish --mid` must therefore be queried after the successful backup; it must not be hardcoded or copied from another publisher's application.

The included `lifeDrive.sh` implements this sequence. It defaults to the node identity from `hostkey.cfg`; an existing installation created with a separate publisher key can set `LIFEDRIVE_PUBLISHER_KEY` and `LIFEDRIVE_PUBLISHER_CERT`. After a successful keyed publication, the script saves only the key path in the protected `lifeDrive.publisher-key` state file. Publication and owner recovery automatically reuse that path. If the selected identity's derived app MID disagrees with the saved app MID, publication stops before upload instead of creating an accidental second application.

`@inoku/lifedrive` is a small Node.js launcher that downloads and runs `lifedrive-install.sh`, the public GitHub Release bootstrap. The bootstrap verifies the release bundle SHA-256 before installing the application and stream companion beneath the Leither root. `lifeDrive-setup.sh` then publishes the app, invokes `lifeDrive-owner.sh`, installs the persistent stream service, and optionally invokes `lifeDrive-register.sh`. Setup and recovery are terminal operations on the physically controlled node; there is no temporary web setup service.

Globally unique username reservation and domain binding still execute on AV1 under AV1's retained program identity. The CLI registration step sends AV1 only the normalized username, published app MID, and a provisioning enrollment code. It never sends the owner password, SID, UID, publisher key, or node host key. If AV1 is unavailable, the local owner remains usable and only the public-address step is retried.

`lifeDrive-owner.sh` does not assume that an interactive shell loaded NVM. It checks `LIFEDRIVE_NODE_PATH`, then the executable `node` on `PATH`, then installed NVM versions in the operating-system account's real home directory. This remains correct when the Leither work directory is a mounted volume or symlink, and keeps setup working from SSH and system services. An unusual installation can set `LIFEDRIVE_NODE_PATH` explicitly.

On Leither V0.24.04, native account creation uses `auth.SetUserInfo(authorSid, {newname, newpass})`. This binds the login to the node identity, so the helper obtains that UID with `lapi.GetVar(authorSid, "userid")`; the Lua `auth` module does not expose `Login`. The CLI wraps the Lua return value under `data.result`; the helper validates that envelope and reports a safe native error before saving owner state. It must not silently treat a JSON error envelope as a successful command.

`lpki runscript -r` consumes semicolon-delimited `key=value` fields rather than JSON or URL query encoding. Because a password may itself contain semicolons, equals signs, spaces, or Unicode, the helper converts all user-controlled values to hexadecimal fields and decodes their UTF-8 bytes inside Lua. This preserves the owner's unrestricted password choice while keeping it separate from Leither's injected SID.

LifeDrive does not impose a password-length rule. The owner controls the physical node and chooses the local account password, including accepting the consequences of a short or empty value. If the installed Leither runtime has its own credential constraint, owner setup reports that native error rather than substituting a LifeDrive policy.

This application-package backup is separate from the File-type MiMei backups used as commit boundaries for users' drive data.

A private key or passport used for deployment must remain outside the application directory and repository. The deployment script may refer to a configured key basename or path, but key and certificate material must never be copied into this directory or committed, regardless of filename.

## Current limitation

This revision implements native owner login and direct folder creation, upload, list, read, rename, move, copy, trash, restore, and permanent deletion. Quotas, persisted resumable uploads, delegated sharing, anonymous upload links, and multi-server owner identity remain future work. Losing the browser session or password does not make data unreadable; the physically owned node and its publisher/host key can rerun owner setup to recover the grant.
