# Household users and mobile-led node setup

Status: implementation added on the household feature branch; a direct-node transport revision is in progress, with live-runtime validation outstanding. See [implementation and deployment notes](../apps/lifedrive-identity/README.md) for supported flows and explicit limitations.
Date: 2026-09-08.
Scope: multiple people on one household node, mandatory initial mobile pairing, personal drives, user identity files, and management of each user's devices.

## 1. Product decision

A household node hosts several independent LifeDrive users. Each user has a personal drive and a stable user identity. Phones, tablets, and computers bind to that user through separate device credentials. A phone sets up the node and creates the first user; household invitations let additional people create their own users from their phones.

The first user is also the household administrator. Household administration manages membership and node settings; it does not confer access to another member's personal drive through LifeDrive. Each user can see and manage their own devices from any device authorized for device management. A household-wide shared drive is a later, explicit sharing feature.

The node must have a paired mobile app before becoming ready for normal use. The phone need not remain online for other enrolled devices to use the drive. Removing the last enrolled mobile requires pairing a replacement mobile first. A lost last phone uses recovery enrollment rather than leaving an unrecoverable pairing requirement.

This proposal replaces the one-owner assumptions in the current design, data model, and QR-login documents when implemented. Those documents still describe the deployed version; this file does not claim the new behavior exists.

## 2. What the Leither documents establish

Read from the adjacent Leither checkout, revision `1ced531` (2025-10-26):

- [`doc/Pki-en.md`](../../Leither/doc/Pki-en.md): a key pair identifies a user or node; the host key belongs to the node; certificates and passports express identity and access.
- [`api/Auth.md`](../../Leither/api/Auth.md): login returns a SID and UID; `Register` and `SetUserInfo` describe user and passport binding; `Logout` invalidates a SID; `SignPPT` has a documented period in hours. The documented `father`, `newppt`, and `delppt` fields suggest identity relationships, but do not establish independently revocable device sessions on the deployed runtime.
- [`api/MiMei.md`](../../Leither/api/MiMei.md): `MMCreate` supports deterministic marks; `MMSetRight` grants rights to a member; `cur` is mutable and backup advances `last`.
- [`lapi/stub.go`](../../Leither/lapi/stub.go): exposes `LoginWithPPT`, `MMCreate`, `MMSetRight`, and `MMGetRight`. It does not establish a complete device-enrollment or delegation protocol.
- [The project's Leither reference](LEITHER_AND_MIMEI.md): File-type storage, installed-runtime differences, private-key boundaries, and interpreter restrictions.

The local upstream checkout is older than the deployed runtime. Attempts to retrieve the upstream web documents during this review failed; no current online verification or live-node experiment was performed. Treat the above as documented architecture, not proof of current runtime behavior.

### Current implementation findings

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
    A --> AD[User A drive MiMei]
    B --> BD[User B drive MiMei]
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
| `device_id` / `device_uid` | One enrollment and its own key identity. Removing it affects that device only. |

Do not make a phone's daily device key the permanent MiMei author. Otherwise removing that phone cannot reliably remove its author authority. Do not copy a shared user private key onto every device: those copies would be indistinguishable and independently revoking them would be impossible.

## 4. Authority and implementation boundary

Use a small **node-local identity service** for enrollment, device authorization, sessions, and per-user storage authority. This is a proposed additional component, not an existing Leither API. It is installed with LifeDrive and starts in an unpaired state.

On mobile-authorized user creation, the service creates a distinct Leither authority key for that user. It stores the key in a protected local credential store, outside application MiMeis, public bundles, user drive contents, and logs. Mobile devices retain their own keys and a binding to the user; they never need the node host key or the user's storage-authority key for ordinary access.

The service validates a device credential, resolves its active user membership, checks operation permissions, and performs only allowlisted operations under the corresponding user's Leither authority. This allows an authorized tablet or computer to remove the original phone while retaining stable drive ownership. A compromised device cannot use an old raw Leither author SID to bypass removal because author sessions never reach devices.

The published Go MApp must not become a general privileged proxy. Clients cannot supply an authority UID, credential path, arbitrary root CID, author SID, or another user's MID as a way to select authority. The identity service derives these values from authenticated state. Prefer service-owned calls to Leither; any internal MApp bridge needs an authenticated local boundary and must not return privileged handles to clients.

This deliberately adds a trusted local component: documented native delegation is insufficient to promise this behavior today, and the Go interpreter reference records unavailable cryptographic verification imports. Use a compiled service with standard cryptographic libraries, not handwritten verification in the MApp. Native Leither device delegation may later replace this adapter after its exact behavior is established.

The node operator remains trusted with locally stored plaintext and per-user keys. LifeDrive household-admin permission does not expose another user's files, but operating-system administrators can bypass application isolation. Confidentiality from the node operator would require a separate end-to-end encryption design.

## 5. Paste node identity and create the first user

“Node identity” in the UI means a versioned setup invitation, containing the public node identity plus a one-time claim secret. A public `node_id` alone is an address, not permission to claim a node.

1. Installation prepares the application and local identity service without creating a default personal drive. It displays **Pair with LifeDrive mobile** and a copyable setup block or QR code.
2. The block contains `type=lifedrive-node-setup`, version, node ID, application ID, endpoint hints, a pinned service public-key fingerprint, claim ID, expiry, and a random single-use claim secret. It contains no host or publisher private key.
3. On mobile, **Set up a household node → Paste node identity** validates the format and establishes an encrypted authenticated connection pinned to the setup identity. Reading a public `health.node_id` response is insufficient proof against an active network attacker.
4. The phone generates its own device key in platform-protected storage and proves possession. The user provides their display name and device name. No Internet account or public username is required.
5. The service atomically reserves the claim for that device, creates the user authority, creates a personal drive File MiMei and a separate identity File MiMei, enrolls the mobile as a device manager, and records the first household administrator.
6. It commits and reads back the initial identity and drive state. Only then does it activate membership, consume the claim, and mark the node ready.
7. The mobile stores its user binding and offers an encrypted recovery export. The user lands in their personal drive, with **Household** and **My devices** available in Settings.

An interrupted claim resumes using the same operation ID and device proof. The service journals provisioning states: `reserved → authority_created → mimeis_committed → active`. A second claimant cannot win after reservation, and a retry must not create extra users or drives. Expired abandoned reservations require deliberate local reset or a renewed invitation; they do not silently make ownership available again.

Default invitations expire after ten minutes and can be regenerated locally. Claim validation is rate-limited; secrets stay out of URLs, analytics, request logs, and diagnostic exports. Transport details must be pinned before implementation: use TLS with authenticated pinning on mobile and a browser-trusted HTTPS endpoint for web clients. Do not send identity-service bearer sessions over the current plain-HTTP route.

## 6. Add another household member

1. A household administrator selects **Household → Invite person** from their paired mobile.
2. The node issues a short-lived, single-use invitation scoped to creating one ordinary member, bound to this node and administrator.
3. The other person opens their mobile app, pastes or scans the invitation, names their profile, and proves their new device key.
4. The node creates that person's authority, identity MiMei, and drive MiMei using the same resumable enrollment process.
5. Their phone opens their own empty drive. Joining never copies the administrator's device identity or grants access to the administrator's files.

The administrator can list members, invite, suspend membership, and transfer administration to another member. Suspension blocks the member's access to this node; it does not delete files or transfer ownership. Destructive removal and data retention are separate actions. Prevent removal of the last administrator until a replacement is active. Names are labels; duplicate names do not merge people.

## 7. User identity file and binding another device

The requested user identity file has two distinct forms:

- **Authoritative identity:** private `identity.json` in the user's identity File MiMei. It records the stable user ID, node binding, drive MID, profile, devices, and authorization revision. It contains no private key, passport, or reusable session.
- **Portable binding file:** `lifedrive-user.identity.json`, produced on the mobile for **Add my device**. It carries node ID, user ID, identity MID, a binding-request ID, expiry, and public connection information. Opening this file selects the existing user; it does not itself grant access.

A new device imports the binding file or scans its equivalent QR, generates its own key, and sends a proof-of-possession request. An existing device manager sees the target device name, platform, and a matching short verification code, then approves it. The server binds approval to the exact node, user, request ID, and target public key. Enrollment is consumed once, only after a committed registry update and target acknowledgment. A copied or expired file cannot independently enroll a device.

This produces the same user and drive on every device without copying credentials. Ordinary use needs no approval from the phone after enrollment. A user with access to multiple households keeps separate membership bindings; never infer or merge accounts from matching display names.

## 8. My devices

Every enrolled device can list its user's devices. Devices granted `manage_devices` can rename devices, approve enrollment, remove devices, and sign out sessions. Native devices receive this permission by default; a newly signed-in browser starts with file access and can be promoted by an existing manager after fresh confirmation.

Each row shows device name, type, added date, approximate last activity, status, and **This device**. Last activity is not a guarantee that a device is online. Actions include **Rename**, **Remove access**, and **Sign out**, plus **Add device** above the list. No member sees another member's device inventory. Household membership screens expose only the information needed to administer the household.

Removal transitions `active → revoking → revoked`. At `revoking`, the service rejects new requests and refreshes, cancels queued operations, and invalidates that device's sessions and pending invitations. Each upload chunk, final commit, download range, and device-management request rechecks the current device state. A serialized authorization check at the commit boundary prevents an already queued mutation from committing after revocation takes effect. Close active streams where feasible; bytes already delivered cannot be recalled.

Keep a tombstone and audit event so restoring an old identity snapshot cannot accidentally re-enable the key. Authorization revisions must advance monotonically in local protected state; file-history restore cannot roll them back. Do not display successful removal while cleanup still permits access. Other devices remain signed in. Self-removal signs out the current client after server acknowledgment, subject to the last-mobile and last-manager rules.

## 9. Browser sign-in

Retain **Scan with LifeDrive mobile**, but replace the current phone-UID passport handoff. Each browser login creates a distinct device/session record bound to a browser-generated ephemeral key and a one-time request. The approving device chooses its user and grants that browser access; the node issues a browser-scoped service session encrypted for the waiting browser.

Browser sessions are independent of the approving phone and independently revocable. Temporary browsers expire and require a new scan; a trusted persistent browser requires explicit enrollment and protected local credential storage. Browser management privileges require an explicit promotion. The browser receives neither a phone-signed self passport nor a user-authority SID.

Old QR-login v1 remains available only on legacy installations. It cannot be advertised as individual browser revocation, and must be disabled after household mode becomes active. The existing public handoff MiMei must not reveal the new private user/device registry.

## 10. Storage and service contracts

All authoritative application records remain File-type MiMeis. No file catalog or Database MiMei is introduced.

| Record | Suggested fields / responsibility |
|---|---|
| Household control File MiMei | node ID, setup status, membership user IDs and identity MIDs, administrator roles, revision; service-controlled |
| User identity File MiMei | schema, user ID, authority UID, node memberships, drive MID, profile, device records, audit events, revision |
| Device record | device ID, verified public key/UID, label, platform, permissions, enrollment approver, state, created/last-seen/revoked timestamps |
| Personal drive File MiMei | Existing ordinary file tree, trash and existing per-drive metadata |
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
| `sessions.create`, `sessions.refresh`, `sessions.revoke` | Verified device/request, active membership and current authorization revision |
| Existing file/profile/share operations | Active user/device session and explicit operation capability |

Reject foreign user IDs, MIDs, profile IDs, upload handles, and pairing-request IDs even when syntactically valid. Resolve public share links through their own scoped share records, never through a node-wide default drive. Audit events record actor, target, operation, outcome, and time without secrets. Rate-limit unauthenticated binding creation and bound all pending lists.

## 11. Read isolation is a release prerequisite

A private user interface over publicly readable MiMeis is insufficient. New drives and identity records must deny anonymous and unrelated authenticated users through native MiMei access. File delivery must use authenticated service routes. Audit `/mm/`, direct RPC, raw CID/IPFS retrieval, thumbnails, previews, downloads, historical versions, shares, and caches; a hidden MID is not authorization.

If the installed runtime cannot keep raw content private, either restrict those surfaces so only the authenticated service can reach them, or add content encryption before enabling household mode. That is a deployment capability requirement, not a silent downgrade. Existing broad-read masks are not carried into new private drives.

The identity service must own the enforced entry point. Running it alongside still-accessible legacy author sessions or unrestricted content routes does not provide revocation or isolation. Shared links must be deliberate, scoped exceptions; the existing anonymous upload identity also needs review because its application-derived authority can be assumed on other nodes.

## 12. Fresh setup and recovery

The user has explicitly removed preservation of existing uploaded files from this feature's requirements. Household setup starts with a new empty personal drive for each user. It does not import the previous drive tree, profile, share links, or device identities, and does not require a legacy owner passport.

Existing node files are left untouched; this transition does not delete or garbage-collect them. They are not attached to the new household drive. Normal installation upgrades of an already configured household still preserve its users and data. Interrupted household enrollment resumes the same reserved user and deterministic MiMeis rather than resetting an existing household drive.

Activate household membership only after the new drive and identity records are committed and read back. The restricted upstream boundary remains required so legacy endpoints cannot bypass the new access model. Devices bind afresh and client caches remain scoped by `(node_id, user_id, drive_mid)`.

Recovery export is a separate encrypted artifact, clearly named **Recovery backup**, not the ordinary binding file. It includes the per-user authority material and required identifiers protected by a high-entropy recovery secret stored separately. Normal phone loss is handled by another device manager enrolling a replacement; loss of all devices uses the recovery artifact and fresh device proof. Recovery invalidates previous device sessions and advances the security revision. Full node recovery also needs the data/identity MiMeis and protected service state; the identity file alone is not a file backup.

A suspected user-authority key compromise requires migration to a new authority and potentially a new MID; do not promise in-place author rotation without a verified Leither contract. Suspected node compromise affects all locally held user authorities.

## 13. Implementation sequence and unresolved runtime facts

1. Establish private creation rights, raw-content routing restrictions, key generation/login formats, and author-session behavior for the target Leither version. Pin the authenticated transport and local service boundary.
2. Implement the local identity service, recoverable provisioning, identity records, and per-user drive resolution. Make file operations and caches tenant-aware before exposing additional users.
3. Implement mobile setup, household invitations, binding files, My devices, and independent browser sessions.
4. Implement fresh household setup, encrypted recovery, and interruption/revocation handling; update installer and current product/API documents with the final behavior.

Runtime facts that remain unverified include private creation masks, raw `/mm/` authentication, revocation effects on open Leither handles, native passport-binding deletion, and native delegation. None is assumed merely because a symbol appears in a document. The selected service architecture avoids reliance on native per-device author delegation, but private data access still must be established.

Future acceptance scenarios: two people using identical paths remain isolated; repeated setup creates one account; two simultaneous claims produce one administrator; a copied binding file cannot self-enroll; a second device opens the same user drive; a device manager can remove the first phone after pairing a replacement; revocation stops refresh and in-flight commit; a browser cannot inherit the phone's authority; fresh household setup creates an empty drive without importing legacy uploads; interrupted enrollment resumes without resetting a household drive; restoring old identity history cannot restore revoked access; direct content routes do not bypass isolation.

These are runtime acceptance criteria. Implementation has been statically compiled; no tests, live probes, node installation changes, or deployment have been performed. Legacy public sharing/anonymous delivery, avatar upload, and QR-login v1 are not enabled through the new household boundary; browser enrollment uses approved identity invitation files.

## Transport revision and planned mobile/source sync

The original dedicated HTTPS deployment described above is superseded for default setup by the direct-node transport in [service notes](../apps/lifedrive-identity/README.md). Node discovery, the shared HTTP browser URL, and the public app MID follow `LIFEDRIVE_REACHING_A_NODE.md`. A loopback identity service receives encrypted device requests through a fixed MApp entry. This retains native persistent device identities and uses temporary browser sessions; it does not copy the phone's authority to a browser.

Future iOS and Android photo/file synchronization uses the user's existing personal drive and independent native device key. Service upload state is resumable by its owning device, but source mapping, commit idempotency, background queues and change cursors are still required before implementing sync. See the service notes for the concrete contract and current limitations.

Future source adapters also cover user-authorized WeChat, LINE, Messenger, and other social-app content. Each adapter uses the same user drive and device authority while maintaining separate source-account/item identities, checkpoints, metadata, attachment relationships, and capability declarations. Export/import and incremental backup are distinct from bidirectional sync or app restoration. Do not assume access to another app's private storage. See the service notes for source isolation, deduplication, deletion policies, and per-source controls. No Android or social-app sync implementation is included yet.
