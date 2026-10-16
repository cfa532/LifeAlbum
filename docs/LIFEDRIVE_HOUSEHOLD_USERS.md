# Multiple users and mobile-led node setup

Status: implemented on MiniPC, with deployment and acceptance boundaries tracked
in [current status](LIFEDRIVE_STATUS.md). The September 9 development build includes
native quota/usage handling, shared video posters and device self-renaming.
See the [session record](LIFEDRIVE_SESSION_2026-09-09.md) for evidence and the
[service guide](../apps/lifedrive-identity/README.md) for operational details.
Date: 2026-09-08, revised 2026-10-07.
The [0.7.69 release](LIFEDRIVE_STATUS.md#pairing-and-installer-release--2026-10-07) adds local account reconnect and a first-use Files guide; pairing is confirmed on Pixel 10a.
Scope: multiple people on one node, mandatory initial mobile pairing, personal drives, user identity files, and management of each user's devices.

## 1. Product decision

A node hosts several independent LifeDrive users, including people outside the operator's household. Invitations do not require a shared address, family relationship, or local network. The `household` names in existing APIs and stored records are retained for compatibility; they do not impose a residency restriction. Each user has a personal drive and a stable user identity. Phones, tablets, and computers bind to that user through separate device credentials. A phone sets up the node and creates the first user; household invitations let additional people create their own users from their phones.

The first user is also the household administrator. Household administration manages membership and node settings; it does not confer access to another member's personal drive through LifeDrive. Each user can see their devices. An active device may rename itself; managing other devices requires device-manager permission. A household-wide shared drive is a later, explicit sharing feature.

The node must have a paired mobile app before becoming ready for normal use. The phone need not remain online for other enrolled devices to use the drive. Removing the last enrolled mobile requires pairing a replacement mobile first. If no device manager remains usable, recovery is directed to the node operator; the local `--recover-device USER` installer command enrolls a replacement phone into the existing account.

This document retains the original architecture and acceptance requirements alongside implementation updates. Proposed operations and future acceptance scenarios below are not all delivered UI or verified runtime behavior. The session record separates implemented source from deployed behavior; the QR-login document separates the new household protocol from legacy passport handoff.

## 2. What the Leither documents establish

Read from the adjacent Leither checkout, revision `1ced531` (2025-10-26):

- [`doc/Pki-en.md`](../../Leither/doc/Pki-en.md): a key pair identifies a user or node; the host key belongs to the node; certificates and passports express identity and access.
- [`api/Auth.md`](../../Leither/api/Auth.md): login returns a SID and UID; `Register` and `SetUserInfo` describe user and passport binding; `Logout` invalidates a SID; `SignPPT` has a documented period in hours. The documented `father`, `newppt`, and `delppt` fields suggest identity relationships, but do not establish independently revocable device sessions on the deployed runtime.
- [`api/MiMei.md`](../../Leither/api/MiMei.md): `MMCreate` supports deterministic marks; `MMSetRight` grants rights to a member; `cur` is mutable and backup advances `last`.
- [`lapi/stub.go`](../../Leither/lapi/stub.go): exposes `LoginWithPPT`, `MMCreate`, `MMSetRight`, and `MMGetRight`. It does not establish a complete device-enrollment or delegation protocol.
- [The project's Leither reference](https://github.com/cfa532/Leither/blob/main/cfa532-docs/reference/LEITHER_AND_MIMEI.md): File-type storage, installed-runtime differences, private-key boundaries, and interpreter restrictions.

The local upstream checkout is older than the deployed runtime. The original design review did not establish current runtime behavior. Subsequent MiniPC diagnostics verified the specific native permission and public HTTP API behavior recorded in sections 11–13 and the service notes; they do not validate every upstream contract.

### Original single-owner implementation findings

| Current behavior | Required change |
|---|---|
| `access_entries.go` uses one `lifeDrive.drivemid` pointer and may create a drive during access checking | Resolve membership first; create drives only during explicit enrollment |
| `common.go` uses one `/appDrive` work root | Isolate staging and mutations by resolved drive MID |
| `DeviceIdentity.swift` imports a terminal-generated private key | Generate the device key on its device; import only setup or binding information |
| QR login gives the browser a passport for the phone UID | Give each browser its own device/session identity |
| Profiles are derived under the calling device's author identity | Resolve a stable per-user identity/profile MID |
| Default drive reads are intentionally permissive | Enforce personal-drive read isolation, including direct content routes |
| `lifeDrive-device.sh` maintains legacy device state | Replace with one authoritative enrollment registry and mobile/device UI |

There is a concrete permission contradiction: `access_entries.go` and the QR design say only the author can commit, while `common.go` documents a successful non-author commit with `DataRight_Operate` (`0x07`). Creation masks and recipient grants are also different; copying `0x07276704` into a recipient grant is not valid evidence of access. The design must not rely on those author-only comments as an authorization boundary.

## 3. Separate the identities

```mermaid
flowchart TD
    N[Household node] --> A[User A identity MiMei]
    N --> B[User B identity MiMei]
    A --> AD[User A Files MiMei]
    A --> AB[User A Backups MiMei]
    B --> BD[User B Files MiMei]
    B --> BB[User B Backups MiMei]
    A --> AP[Phone A: device credential]
    A --> AT[Tablet A: device credential]
    A --> AB[Browser A: device session]
    B --> BP[Phone B: device credential]
```

| Identity | Meaning and authority |
|---|---|
| `node_id` | Leither host identity and routing anchor. Its private key stays on the node. |
| `user_id` | Stable LifeDrive account identifier, assigned once and independent of display name and device keys. |
| `authority_uid` | Separate Leither key identity for that user; authors the user's drive and identity MiMeis. |
| `identity_mid` | Stable File-type MiMei containing the user's identity and device records. |
| `drive_mid` | Stable File-type MiMei containing that user's ordinary file tree. |
| `backup_mid` | Distinct private File-type MiMei containing device/source backups and their own trash. |
| `device_id` / `device_uid` | One enrollment and its own key identity. Removing it affects that device only. |

Do not make a phone's daily device key the permanent MiMei author. Otherwise removing that phone cannot reliably remove its author authority. Do not copy a shared user private key onto every device: those copies would be indistinguishable and independently revoking them would be impossible.

## 4. Authority and implementation boundary

Use a small **node-local identity service** for enrollment, device authorization, sessions, and per-user storage authority. This is implemented as a compiled LifeDrive component, not an existing Leither API. It is installed with LifeDrive and starts in an unpaired state.

On mobile-authorized user creation, the service creates a distinct Leither authority key for that user. It stores the key in a protected local credential store, outside application MiMeis, public bundles, user drive contents, and logs. Mobile devices retain their own keys and a binding to the user; they never need the node host key or the user's storage-authority key for ordinary access.

The service validates a device credential, resolves its active user membership, checks operation permissions, and performs only allowlisted operations under the corresponding user's Leither authority. This allows an authorized tablet or computer to remove the original phone while retaining stable drive ownership. A compromised device cannot use an old raw Leither author SID to bypass removal because author sessions never reach devices.

The published Go MApp must not become a general privileged proxy. Clients cannot supply an authority UID, credential path, arbitrary root CID, author SID, or another user's MID as a way to select authority. The identity service derives these values from authenticated state. Prefer service-owned calls to Leither; any internal MApp bridge needs an authenticated local boundary and must not return privileged handles to clients.

That preference turned out to be a requirement rather than a preference. Leither runs a published application in one `ixgo` interpreter, and a public request occupies it as the `household_request` entry for as long as it waits on the service. A service that answers by asking Leither to run another MApp entry therefore deadlocks against the request that is waiting for it, until a 60-second timeout releases both -- and during that minute no other entry can run, so one stalled operation makes unrelated screens fail. Every allowlisted operation is now served inside the service through native MiMei RPC or local configuration access, which does not enter the interpreter. The final `storage_set_limit` port is deployed on MiniPC; binary and startup health verification passed, and the user has confirmed that the storage limit updates. The request dispatcher rejects missing native handlers instead of calling back into the MApp; only the startup compatibility probe uses `RunMApp`, before requests are accepted. Measured and recorded in the [2026-09-09 session record](LIFEDRIVE_SESSION_2026-09-09.md).

The cost is duplication: the MApp keeps its own copies of these entries for the browser, so two implementations must agree on paths, limits, reserved names, rollback and error codes, with nothing but care enforcing it.

This deliberately adds a trusted local component: documented native delegation is insufficient to promise this behavior today, and the Go interpreter reference records unavailable cryptographic verification imports. Use a compiled service with standard cryptographic libraries, not handwritten verification in the MApp. Native Leither device delegation may later replace this adapter after its exact behavior is established.

The node operator remains trusted with locally stored plaintext and per-user keys. LifeDrive household-admin permission does not expose another user's files, but operating-system administrators can bypass application isolation. Confidentiality from the node operator would require a separate end-to-end encryption design.

## 5. Paste node identity and create the first user

“Node identity” in the UI means a versioned setup invitation, containing the public node identity plus a one-time claim secret. A public `node_id` alone is an address, not permission to claim a node.

1. Installation prepares the application and local identity service without creating a default personal drive. The npm installer displays a QR code at the end of its output when terminal width permits and automatically opens the image if the whole code cannot fit on screen.
2. The full invitation contains `type=lifedrive-node-setup`, version, node ID, application ID, connection and transport-pinning fields, claim ID, expiry, and a random single-use claim secret. The compact QR keeps only the fields required for pairing; expiry is enforced by the server and need not be encoded. Neither form contains a host or publisher private key.
3. On mobile, **Settings → Set up users → Scan QR code** (or **Paste node identity** / **Choose identity file**) validates the format and establishes an encrypted authenticated connection pinned to the setup identity. Reading a public `health.node_id` response is insufficient proof against an active network attacker.
4. The phone generates its own device key in platform-protected storage and proves possession. The user can edit their display name and device name. Android defaults these to localized **Owner** and the phone model. No Internet account or public username is required.
5. The service atomically reserves the claim for that device, creates the user authority, creates separate personal Files, Backups and identity File MiMeis, enrolls the mobile as a device manager, and records the first household administrator.
6. It commits and reads back the initial identity and drive state, and prepares the file catalog. Only then does it activate membership, consume the claim, and mark the node ready.
7. The mobile stores its user binding and opens the personal drive. **My devices** contains **Pair a browser**, **Pair another device**, and, for a node administrator, **Invite another user**. The account list is labeled **People on this node**.

An interrupted claim resumes using the same operation ID and device proof. The service records a reserved invitation and a provisioning user before creating the authority and committing the MiMeis, then activates the user. A second claimant cannot win after reservation, and a retry must not create extra users or drives. A reserved claim can resume on the same phone with its original invitation after the ten-minute expiry. Issuing a new invitation does not reset a reserved claim; do not discard the pending device key.

Unused setup invitations expire after ten minutes and can be regenerated locally before reservation. Claim validation is rate-limited; secrets stay out of URLs, analytics, request logs, and diagnostic exports. The implemented default uses encrypted, device-signed envelopes through Leither's existing endpoint, with the node transport public key pinned by the invitation. The optional dedicated HTTPS mode remains available. An HTTP-delivered browser app retains the risk of active JavaScript replacement; encrypted API envelopes do not remove that delivery limitation. See the service notes for the current transport contract.

## 6. Invite another user

1. A node administrator selects **My devices → Invite another user** from their paired mobile. The person can live anywhere that can reach the node.
2. The node issues a short-lived, single-use invitation scoped to creating one ordinary member, bound to this node and administrator.
3. The other person opens their mobile app, pastes or scans the invitation, names their profile, and proves their new device key.
4. The node creates that person's authority, identity MiMei, Files MiMei and Backups MiMei using the same resumable enrollment process.
5. Their phone opens their own drive and adds the LePan guide to Files (see the user manual). Joining never copies the administrator's device identity or grants access to the administrator's files.

The administrator can list members, invite, suspend membership, and transfer administration to another member. Suspension blocks the member's access to this node; it does not delete files or transfer ownership. Destructive removal and data retention are separate actions. Prevent removal of the last administrator until a replacement is active. Names are labels; duplicate names do not merge people.

## 7. User identity file and binding another device

The requested user identity file has two distinct forms:

- **Authoritative identity:** private `identity.json` in the user's identity File MiMei. It records the stable user ID, node binding, drive MID, profile, devices, and authorization revision. It contains no private key, passport, or reusable session.
- **Portable binding file:** `lifedrive-user.identity.json`, produced on the mobile for **Pair another device** and immediately offered through the system share sheet. AirDrop and compatible messaging/social apps can receive the attachment; saving it to Files is optional. It carries node ID, user ID, identity MID, a binding-request ID, expiry, and public connection information. Opening this file selects the existing user; it does not itself grant access.

A new device imports the binding file or scans its equivalent QR, generates its own key, and sends a proof-of-possession request. An existing device manager sees the target device name, platform, and a matching short verification code, then approves it. The server binds approval to the exact node, user, request ID, and target public key. Enrollment is consumed once, only after a committed registry update and target acknowledgment. A copied or expired file cannot independently enroll a device.

This produces the same user and drive on every device without copying credentials. Ordinary use needs no approval from the phone after enrollment. A user with access to multiple households keeps separate membership bindings; never infer or merge accounts from matching display names.

## 8. My devices

Every enrolled device can list its user's devices. Devices granted `manage_devices` can rename devices, approve enrollment, remove devices, and sign out sessions. Native devices receive this permission by default; a newly signed-in browser starts with file access and can be promoted by an existing manager after fresh confirmation.

The iOS list shows device name, type, approximate last activity, status, and **This device**. Last activity is not a guarantee that a device is online. Active-device actions include **Rename**, **Remove access**, and **Allow device management** where applicable. The list has separate **Pair a browser** and **Pair another device** actions. No member sees another member's device inventory. Node administrators also see **Invite another user** and **People on this node**.

The original design describes removal as `active → revoking → revoked`. The implementation serializes operations under the service lock and records revocation in its protected journal, rather than exposing a separate `revoking` state. Subsequent requests reject revoked credentials; tickets are removed and scratch cleanup is attempted. Revocation during transfers remains an interactive acceptance scenario. Bytes already delivered cannot be recalled.

Keep a tombstone and audit event so restoring an old identity snapshot cannot accidentally re-enable the key. Authorization revisions must advance monotonically in local protected state; file-history restore cannot roll them back. Do not display successful removal while cleanup still permits access. Other devices remain signed in. Self-removal signs out the current client after server acknowledgment, subject to the last-mobile and last-manager rules.

## 9. Browser sign-in

Retain **Scan with LifeDrive mobile**, but replace the current phone-UID passport handoff. Each browser login creates a distinct device/session record bound to a browser-generated session key and a one-time request. The approving device chooses its user and grants that browser access; the node issues a browser-scoped service session encrypted for the waiting browser.

Browser sessions are independent of the approving phone and independently revocable. Phone-approved browser sessions persist in origin-scoped browser storage across restarts and expire after seven days without successful authenticated use, after which a new scan is required. Browser management privileges require an explicit promotion. The browser receives neither a phone-signed self passport nor a user-authority SID.

Old QR-login v1 remains available only on legacy installations. It cannot be advertised as individual browser revocation, and must be disabled after household mode becomes active. The existing public handoff MiMei must not reveal the new private user/device registry.

## 10. Storage and service contracts

All authoritative application records remain File-type MiMeis. No file catalog or Database MiMei is introduced.

| Record | Suggested fields / responsibility |
|---|---|
| Household control File MiMei | node ID, setup status, membership user IDs and identity MIDs, administrator roles, revision; service-controlled |
| User identity File MiMei | schema, user ID, authority UID, node memberships, Files and Backups MIDs, profile, device records, audit events, revision |
| Device record | device ID, verified public key/UID, label, platform, permissions, enrollment approver, state, created/last-seen/revoked timestamps |
| Personal Files File MiMei | Ordinary file tree, Files trash and per-drive metadata |
| Personal Backups File MiMei | Device/source backup trees and separate backup trash |
| Protected local state | User keys, hashed session/claim credentials, pending operations, revocation high-water marks; backed up separately and never published |

New users receive namespaced deterministic creation marks under their own authority, such as `identity:<user_id>` and `drive:<user_id>`, with distinct extensions `lifedrive.user-identity/v1` and `lifedrive.user-drive/v1`, File type `1`, and a runtime-verified private creation policy. Store the returned MIDs; never recreate a missing drive merely because an open failed. Maintain explicit MiMei references for retention where supported; do not assume JSON references alone retain child objects.

Resolve staging to a validated internal root such as `/lifedrive-work/<drive_mid>/`; scope upload handles and locks to user, device, drive, and operation. Build each mutation from the resolved drive's committed root, serialize commits per drive, and reject a stale base version. Identical paths in two users' drives must have no interaction. Service memory locks alone are insufficient if more than one process can write; one service owns all mutations and uses durable recovery state.

Use one documented commit path per MiMei operation, respecting the installed `MFSetCid`/`MMBackup` contract. There is no assumed atomic transaction across MiMeis. Journal changes, commit identity and drive before activating membership, and resume incomplete work after restart. Normal readers use `last`; failed reads must not silently fall back to `cur`.

Proposed logical API operations, exposed by the identity service rather than claimed as Leither APIs:

| Operations | Authorization |
|---|---|
| `setup.claim`, `setup.resume` | Valid one-time setup claim plus bound device proof |
| `household.invite`, `household.members`, `household.suspend` | Active household administrator |
| `member.accept` | Valid member invitation plus new mobile proof |
| `identity.get`, `devices.list` | Active device of the resolved user |
| `devices.request_binding` | Scoped pending invitation plus target proof; grants no file access |
| `devices.approve`, `devices.rename`, `devices.revoke` | Same-user device manager; fresh proof for sensitive actions |
| `devices.forget` | Same-user device manager, and only for a device that already lost access; deletes the record, never the access |
| `sessions.create`, `sessions.refresh`, `sessions.revoke` | Verified device/request, active membership and current authorization revision |
| Existing file/profile/share operations | Active user/device session and explicit operation capability |

Reject foreign user IDs, MIDs, profile IDs, upload handles, and pairing-request IDs even when syntactically valid. Resolve public share links through their own scoped share records, never through a node-wide default drive. Audit events record actor, target, operation, outcome, and time without secrets. Rate-limit unauthenticated binding creation and bound all pending lists.

## 11. Read isolation is a release prerequisite

A private user interface over publicly readable MiMeis is insufficient. New drives and identity records must deny anonymous and unrelated authenticated users through native MiMei access. File delivery must use authenticated service routes. Audit `/mm/`, direct RPC, raw CID/IPFS retrieval, thumbnails, previews, downloads, historical versions, shares, and caches; a hidden MID is not authorization.

If the installed runtime cannot keep raw content private, either restrict those surfaces so only the authenticated service can reach them, or add content encryption before enabling household mode. That is a deployment capability requirement, not a silent downgrade. Existing broad-read masks are not carried into new private drives.

The identity service must own the enforced entry point. Running it alongside still-accessible legacy author sessions or unrestricted content routes does not provide revocation or isolation. Shared links must be deliberate, scoped exceptions; the existing anonymous upload identity also needs review because its application-derived authority can be assumed on other nodes.

**Decision recorded 2026-09-15 (owner).** An approved device browsing its own drive may read committed file bytes by IPFS CID (`/ipfs/<content_id>`), which Leither serves itself with byte ranges, so video streams and seeks without the interpreter. This deliberately relaxes the raw CID/IPFS retrieval requirement above for convenience: a CID is readable by anyone who holds it, and revoking a device does not revoke CIDs it has already seen. Sharing stays scoped: links issue a share token with its own expiry, viewer limit and optional password, and never hand out a raw CID. Files without a CID yet (backups still being prepared on the node) are read through the authenticated ticket route.

## 12. Fresh setup and recovery

The user has explicitly removed preservation of existing uploaded files from this feature's requirements. Household setup starts with a new personal drive for each user, containing only the getting-started guide. It does not import the previous drive tree, profile, share links, or device identities, and does not require a legacy owner passport.

Existing node files are left untouched; this transition does not delete or garbage-collect them. They are not attached to the new household drive. Normal installation upgrades of an already configured household still preserve its users and data. Interrupted household enrollment resumes the same reserved user and deterministic MiMeis rather than resetting an existing household drive.

Activate household membership only after the new drive and identity records are committed and read back. The restricted upstream boundary remains required so legacy endpoints cannot bypass the new access model. Devices bind afresh and client caches remain scoped by `(node_id, user_id, drive_mid)`.

The app no longer offers recovery-backup export or asks users to store a recovery file and secret. Another active device manager can enroll a replacement device. If no device remains usable, the node operator handles recovery locally using the protected node state and existing user authority, preserving the user's drive identity. The operator runs `npx --yes @inoku/lepan@latest --recover-device Owner` on the node, substituting the account's unique name or exact user ID. The installer stops only the managed identity service, issues a private ten-minute invitation, and restores the service before showing the QR. The replacement phone proves its new key and becomes a device manager. Existing device records remain; remove forgotten device access in **My devices** after reconnecting. Ordinary remote invitations still require a paired manager's approval. The existing recovery API/data format remains for compatibility with earlier builds. Node data and authority loss are distinct from loss of a phone.

A suspected user-authority key compromise requires migration to a new authority and potentially a new MID; do not promise in-place author rotation without a verified Leither contract. Suspected node compromise affects all locally held user authorities.

## 13. Implementation sequence and unresolved runtime facts

1. Establish private creation rights, raw-content routing restrictions, key generation/login formats, and author-session behavior for the target Leither version. Pin the authenticated transport and local service boundary.
2. Implement the local identity service, recoverable provisioning, identity records, and per-user drive resolution. Make file operations and caches tenant-aware before exposing additional users.
3. Implement mobile setup, household invitations, binding files, My devices, and independent browser sessions.
4. Implement fresh household setup and interruption/revocation handling; update installer and current product/API documents with the final behavior. Recovery export was implemented earlier but removed from the app in this session. Backend compatibility remains; operator-assisted reconnect is now delivered in 0.7.69.

MiniPC diagnostics confirmed stored private creation rights `0`, authenticated drive readback, and anonymous byte-read/directory-list denial through native MiMei RPC. Anonymous `MMOpen` can still return a handle. The application-asset `/mm/` HTTP status is not a MiMei permission contract and no longer gates setup. Remaining runtime work includes broader raw-content exposure review, revocation effects on open Leither handles, native passport-binding deletion, and native delegation. The selected service architecture avoids reliance on native per-device author delegation.

Future acceptance scenarios: two people using identical paths remain isolated; repeated setup creates one account; two simultaneous claims produce one administrator; a copied binding file cannot self-enroll; a second device opens the same user drive; a device manager can remove the first phone after pairing a replacement; revocation stops refresh and in-flight commit; a browser cannot inherit the phone's authority; fresh household setup creates a drive with only the guide without importing legacy uploads; interrupted enrollment resumes without resetting a household drive; restoring old identity history cannot restore revoked access; direct content routes do not bypass isolation.

On 2026-09-08, the user confirmed successful iPhone household pairing on MiniPC after resuming the reported setup flow. Static builds, live compatibility diagnostics, an identity-service binary update, and MApp publication were performed. This confirms the reported pairing outcome, not every scenario above; no automated test suite was run. The npm 0.7.20 baseline does not contain the later identity-service and installer fixes. See the service notes for deployment details. Legacy public sharing/anonymous delivery, avatar upload, and QR-login v1 are not enabled through the new household boundary; browser enrollment now uses signed QR requests approved by a mobile device manager; other-device enrollment uses shared invitation files.

## Transport revision and planned mobile/source sync

The original dedicated HTTPS deployment described above is superseded for default setup by the direct-node transport in [service notes](../apps/lifedrive-identity/README.md). Node discovery, the shared HTTP browser URL, and the public app MID follow `LIFEDRIVE_REACHING_A_NODE.md`. A loopback identity service receives encrypted device requests through a fixed MApp entry. This retains native persistent device identities and uses temporary browser sessions; it does not copy the phone's authority to a browser.

Future iOS and Android photo/file synchronization uses the user's existing personal drive and independent native device key. Service upload state is resumable by its owning device, but source mapping, commit idempotency, background queues and change cursors are still required before implementing sync. See the service notes for the concrete contract and current limitations.

Future source adapters may cover user-authorized LINE, Messenger, and other social-app content when access is verified. WeChat is excluded after device verification; see the [closed discovery record](LIFEDRIVE_WECHAT_SYNC.md). Each adapter uses the same user drive and device authority while maintaining separate source-account/item identities, checkpoints, metadata, attachment relationships, and capability declarations. Export/import and incremental backup are distinct from bidirectional sync or app restoration. Do not assume access to another app's private storage. See the service notes for source isolation, deduplication, deletion policies, and per-source controls. No Android or social-app sync implementation is included yet.

## Pairing UI follow-up

The two actions in My devices are **Pair a browser** and **Pair another device**. Browser pairing offers a copyable/shareable HTTP node URL and a native QR scanner. Opening that URL generates the browser's signed, expiring QR; phone approval assigns the browser's independent key to the user's existing drive and the browser completes automatically. Invitation files for other devices open the share sheet immediately, with AirDrop, compatible messaging apps, and Save to Files as destinations. Recovery export is removed from the app; access recovery is directed to the node operator. See the service notes for protocol details, build verification, and the remaining interactive acceptance checks.

## Separate Files and Backups containers (2026-09-10)

The native service persists `backup_mid` alongside `drive_mid` in the protected
account journal and identity MiMei. The backup creation mark is `backups:<user_id>`
with extension `lifedrive.user-backups/v1`; it has the same user authority and
verified private rights, but a different container and commit history.
Existing accounts receive it at startup, before serving requests. New accounts
receive both containers during enrollment. No existing contents are migrated.

`storage_area` accepts only `files` (the default) or `backups`. IDs are resolved
server-side. Uploads, upload status, cleanup and file tickets retain the area.
The account's original drive gate serializes writes across both areas and is
also used by device revocation/account suspension. `backup_copy_to_files` copies
from the caller's committed backup tree into Files, refuses overwrites and
verifies the committed content hash; it never removes the backup source.

MiMei roots and histories are separate, not hardware failure domains. Limits
remain node-wide. Independent area quotas and retention controls are future
work. See [implementation and deployment](LIFEDRIVE_STORAGE_AREAS.md).
