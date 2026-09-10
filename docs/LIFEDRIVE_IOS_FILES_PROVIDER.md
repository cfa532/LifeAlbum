# LifeDrive iOS Files integration

Development implementation: 2026-09-10. The signed app and extension were
installed on cPhone (iPhone 13), with the matching native identity service on
MiniPC. The user enabled LifeDrive in Files and confirmed browsing. At
17:21:48 Taipei time, synthetic upload (256 KiB), replacement (512 KiB) and
node-created download (256 KiB) passed byte-for-byte in
`LifeDrive Files check E0A7EB75`.

The provider remains a general-purpose Files integration. The WeChat project
was closed and its dedicated source removed after the user confirmed rejection
of both folders and root and supplied WeChat's explicit requirement for
storage connected to the charging port. See the
[discovery record](LIFEDRIVE_WECHAT_SYNC.md). No further WeChat acceptance or
workaround is planned.

## Implemented scope

- Household Settings has an independent, initially disabled **Files
  integration → Show LifeDrive in Files** control. Legacy identities are not
  exposed by the extension.
- One `NSFileProviderDomain` identifies the app/node/user/drive/device tuple.
  The domain exposes ordinary Files storage, excluding device backup trees, using Apple's
  [replicated File Provider API](https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension).
  iOS manages local replicas and invokes uploads outside the foreground app.
- Root/folder enumeration and the working set derive from complete drive
  listings filtered through the shared Files/backup area rules. Initial pages contain at most 100 entries; pages share a fixed
  snapshot. Persistent, domain-scoped snapshots support update/deletion
  enumeration; unavailable anchors trigger a full rescan. An offline or
  truncated listing fails rather than claiming that files disappeared.
- Files download in 1 MiB spans through the existing household ticket route.
  The provider checks the remote content identity again before delivering the
  local file. New files stage on disk and use the existing adaptive chunked
  upload path. Uploads are serialized within the provider domain, while the
  host app and other devices retain their existing mutation behavior.
- A repeated file creation is acknowledged only after comparing all local and
  remote bytes and confirming the remote object still matches. A different
  file with the same name produces a filename collision. Folder replay merges
  only when iOS supplies `mayAlreadyExist`.
- Cancellation reaches transfer tasks and upload-abort cleanup. Access is
  checked before requests and between transfer chunks. A commit already sent
  can finish after cancellation or revocation.
- Disabling Files, forgetting the identity, or starting replacement pairing
  revokes the shared credential before asking iOS to remove the domain.
  Removal errors are surfaced. Folder selection rejects this app's own Files
  domains as Auto sync sources to prevent recursive backup copies.

## File updates and compatibility

The native household service now accepts `expected_content_id` on
`upload_complete`. Under the existing per-drive mutation lock, it rebuilds
unpublished staging from the committed tree and rejects a changed or missing
base file. Replacement bytes are staged completely, then published by one
`MFSetCid` commit. Failure cleanup reconstructs staging from the actual `last`
version, including when the commit succeeded but its reply was lost. All native
tree mutations now reconstruct staging before editing, so failed work cannot
leak into a later operation.

The service advertises `file_provider_writes: 1` in authenticated health.
Enabling Files checks this capability. Existing files advertise writing;
content updates send the expected content ID. A stale local version stops
with a conflict error, unless a full byte comparison confirms a replay of an
already-completed save. Creating an empty file and later writing its contents
is supported. Rename, move and deletion through the provider remain unavailable;
these operations are still available in the main app. Original filenames are
preserved; Auto sync's digest suffixes do not apply to the Files location.

The Files provider is not a WeChat backup integration. Generic transfer
success does not establish compatibility with an app's backup destination
requirements.

## Credentials, signing and local storage

Both targets declare `group.uk.inoku.lifedrive` and the shared Keychain group
`$(AppIdentifierPrefix)uk.inoku.lifedrive.files`. The app additionally retains
its original `$(AppIdentifierPrefix)uk.inoku.lifedrive` Keychain group first,
so updating the build does not migrate or orphan existing pairings.
The extension cannot read that original app-only group. Opting in stores only
the current household credential in the shared group, protected with
`AfterFirstUnlockThisDeviceOnly`; no signing key is written into App Group
files or defaults. The App Group contains protected listing metadata only.

For a physical-device build, the signing team must provision the app and
`uk.inoku.lifedrive.files` extension with the declared App Group and Keychain
access. A simulator compile cannot verify those provisioning profiles.
The resolved shared Keychain group is also supplied through each target's
Info.plist. The extension is embedded by an explicit Xcode target dependency.

Files transfers are independent of Auto sync's Wi-Fi-only switch and may
use cellular data. Large transfers need local disk space, including iOS's
replica plus an upload staging copy. Interrupted uploads retry from the
system-managed content; this implementation does not persist server upload
sessions across extension termination. Completed system-managed downloads
may remain locally available; revoking node access cannot recall files already
exported into another app.

This is a direct test deployment of the native household identity service.
The MApp, npm installer version and hosted website were not republished.
Leither was not restarted. The public installer remains 0.7.22.
There is no push subscription; changes are detected during enumeration and
signaled when the foreground LifeDrive app refreshes its listing.

## Remaining device verification

1. Verify nested/empty folder creation, new empty and large file saves,
   readback, an identical retry and a different-content name collision.
2. Verify cancellation, offline recovery, local-space exhaustion, extension
   termination, identity removal and device revocation during transfers.

## Validation and test installation

- Signed physical-device build succeeds for cPhone, and the app plus embedded
  extension were installed without deleting the existing pairing.
- `go test ./...` passes in `apps/lifedrive-identity`, including 11 replacement
  scenarios: success, stale base, truncated upload, directory refusal, create
  collision, scratch/copy/flush/commit failures, lost commit reply and stale
  working-tree recovery. Successful responses also assert the committed content
  ID using the lowercase `hash` field returned by real `FilesStat` RPCs.
- MiniPC binary SHA-256:
  `4fcd7e7cd7cbe3772a28dd1cbafea399de8ae77403e16780e34f371131a65667`.
- Rollback binary:
  `/mnt/tweet/tweet/lifedrive-identity/files-provider-upgrade.NNSbDk/lifedrive-identity-linux-amd64.previous`.
  Only `lifedrive-identity.service` was restarted; its health endpoint passed.
- A DEBUG-only `--files-integration-check` launch creates synthetic files in a
  unique `LifeDrive Files check <id>` folder, verifies upload and replacement
  bytes on the paired node, and checks downloading a node-created file through
  Files. Its non-secret result is written to
  `Documents/files-integration-check.json` in the app container. Normal app
  launches never invoke this diagnostic. Test files are retained for inspection. Earlier failed runs still show
  upload errors in Files and must not be confused with a WeChat backup. The
  final synthetic run passed all three transfers on the installed build.
- First physical-device result: shared credential/domain registration succeeded;
  iOS returned “Sync is not enabled for LifeDrive” before file creation.
  The user subsequently enabled LifeDrive and confirmed browsing. Initial uploads
  passed, but replacement exposed an upload-response bug: `FilesStat` returns
  `hash`, while the code read `Hash`. The service now accepts the actual field
  and preserves the uppercase fallback. This fix is installed on MiniPC.

The WeChat-specific source and UI were subsequently removed. General Files
provider and Photos/Files sync remain in the project. Development changes
remain uncommitted.

## Separate ordinary storage from device backups

The system Files location uses only the account's ordinary `drive_mid`.
Photos and iOS Files backups use a different private `backup_mid` and are shown
in the app's Synced tab. Both containers have their own root and trash.
Provider enumeration, downloads and uploads therefore require no folder-name
filtering or protected `BackupScopes` metadata. A regular folder called
`Photos`, `Files` or `Phone sync …` is simply a regular folder.

See [storage separation record](LIFEDRIVE_STORAGE_AREAS.md).
