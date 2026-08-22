# LifeDriveServerApp

LifeDriveServerApp is the Leither-hosted backend for the Inoku foreground clients. It follows TweetBackendApp's plain JavaScript MApp structure: each callable entry is one self-contained JavaScript file that receives `request` and `args`, calls built-in `lapi` functions, and returns JSON-compatible data.

## Runtime contract

- Plain JavaScript only.
- No Node.js runtime, npm packages, framework, module loader, or third-party library.
- File-type MiMei only for authoritative persistence.
- No database-style `Get`, `Set`, hash, list, set, or sorted-set persistence.
- Normal storage reads use committed `last` or an explicit immutable version.
- Privileged operations pass through `access_check` and fail closed while compatibility security is not configured.
- Responses use the LifeDrive v1 envelope and never serialize raw exceptions or requests.

Node.js may be used by developers for a syntax-only check. It is not a server dependency and is not deployed with the application.

## Initial entries

| Entry | Exposure | Purpose |
|---|---|---|
| `health` | Public | Basic service liveness and architecture identity |
| `server_capabilities` | Public | Report the installed JavaScript `lapi` functions required by LifeDrive |
| `access_get_security_mode` | Public | Disclose the active compatibility-security state |
| `access_check` | Internal | Central fail-closed authorization decision boundary |
| `drive_get_state` | Protected | Read MiMei information and version state after authorization |

`access_check` deliberately denies protected operations in this foundation revision. It must not be changed to trust a client-provided username, device ID, token, key path, or boolean. The next security milestone will verify a registered device challenge against committed File-type MiMei records.

## Leither API mapping

The capability entry recognizes the installed API families verified in the local Leither source:

- MiMei lifecycle: `MMCreate`, `MMOpen`, `MMClose`, `MMBackup`, `MMRelease`, `MMRestore`, `MMDelVers`.
- File sessions: `MFOpenByPath`, `MFClose`, `MFOpenTempFile`, `MFTemp2MacFile`.
- File data: `MFSetObject`, `MFGetObject`, `MFSetData`, `MFGetData`, `MFGetSize`, `MFStat`, `MFIsExist`, `MFReaddir`, `MFTruncate`.
- Mutable file tree: current `Files*` names and legacy `FS*` names are detected separately so the adapter can be frozen against the installed runtime.
- Distribution: `MiMeiPublish`, `MiMeiProvide`, `MiMeiFindProvs`, `MiMeiSync`.

File-type MiMei uses the runtime data-type value `1`. This constant will be used only inside the future Leither adapter and will never be accepted from a client request.

## Deployment

The deployed Leither application name is `lifeDrive`. On the current node, the Leither root is `/home/pi/demo`, the application source directory is `/home/pi/demo/lifeDrive`, and the operator script is `/home/pi/demo/lifeDrive.sh`.

Deployment follows this order:

1. Request the MiMei service required by the target node.
2. Upload the `lifeDrive` application directory with `lapp uploadapp`.
3. Back up the uploaded application with `lapp backup -a lifeDrive`.
4. Record the `appId` created and returned by the application-backup step.
5. Publish that `appId` with `mimei publish --mid <appId>`.

The application `appId` does not exist merely because the source directory was copied or uploaded. It is created when the application is backed up. The value passed to `mimei publish --mid` must therefore come from the successful `lapp backup` result; it must not be guessed or copied from another application.

This application-package backup is separate from the File-type MiMei backups used as commit boundaries for users' drive data.

A private key or passport used for deployment must remain outside the application directory and repository. The deployment script may refer to a configured key basename or path, but key and certificate material must never be copied into this directory or committed, regardless of filename.

## Current limitation

This revision establishes the callable server boundary and read-only runtime discovery. It does not yet create drives or accept file bytes. Those operations depend on the next two foundations:

1. Registered device proof and short-lived compatibility sessions.
2. A runtime-confirmed File-type directory adapter for coherent multi-file `cur` mutations and one `MMBackup` boundary.
