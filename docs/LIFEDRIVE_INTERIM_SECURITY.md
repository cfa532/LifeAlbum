# LifeDrive Native Owner Security and Future Authorization Layers

**Status:** Current native per-device key baseline with deferred household delegation design
**Applies to:** LifeDrive service, Leither adapter, Vue web, Swift/UIKit iOS, and Kotlin Android  
**Current recovery authority:** The node's retained publisher or host identity
**Current browser credential:** Non-exportable Ed25519 device key, 15-minute PPT, and expiring Leither SID
**Future target:** Household delegation, passkey-gated key use, and multi-server owner identity

## 1. Decision

The current Phase I household build has one stable owner principal and one or more device credentials. Terminal setup uses Leither's `sodiumv2` key, certificate, PPT-signing, and verification commands, creates the deterministic drive MiMei, and grants each approved key UID its native MiMei right. The public Inoku name is an address rather than a credential.

The browser imports its identity file once, converts the private seed into a non-exportable WebCrypto key, and locally signs 15-minute `CertFor=Self` PPTs. It calls `LoginWithPPT`, requires the returned UID to match both the device identity and `GetVar(sid, "userid")`, stores only the expiring SID and public metadata in session storage, and sends that SID with every protected `RunMApp` request. LifeDriveServerApp derives the fixed drive MID and verifies that the SID can open it.

The retained publisher or host identity is recovery authority, not a browser credential. It can issue a replacement device identity from the physically controlled node. Device-specific identities, listing, and native revocation are implemented; delegated household users, anonymous upload capabilities, passkey gating, and multi-server owner identity remain later layers.

## 2. Verified Identity Mechanisms

Leither identities are based on asymmetric keys. The installed CLI exposes the following relevant behavior:

- Global `--key-file` / `-k` selects the key used for a request.
- Global `--ppt` / `-p` accepts a passport where supported.
- `mimei publish` accepts the global key-file option.
- `mimei setright` exists and accepts a MiMei ID, user ID, and numeric right. The right is a packed Linux-style permission bitmask, not an opaque application role number.
- LPki commands expose key, public-key, certificate, passport, session, and service concepts.

The current owner path uses `LoginWithPPT`, SID-to-UID lookup, `MMSetRight`, and SID-authorized `MMOpen`. Device issuance uses locally generated Leither material rather than remote self-registration; household delegation remains outside the current contract.

## 3. Security Boundary

### 3.1 What the publisher or host key means

The current household deployment publishes with the node's retained identity unless an explicit publisher key was selected at first publication and saved by path. A later multi-server or transferable-owner product may require a distinct user key, but the current single-node owner does not receive another key merely to duplicate the node identity. Possession of the publisher or host key authorizes recovery and operations that Leither protects, such as application publication.

The owner key is a signing and authority credential. It is not:

- A file-payload encryption key.
- A session token.
- A key that should be copied into MiMei.
- A credential that may be uploaded by a browser or mobile request.
- A shared service-wide key for multiple users.
- Proof that a remote caller is the owner merely because the server can access the file.

### 3.2 Deferred trusted owner-side executor

This subsection describes a deferred compatibility backend, not the active Phase I owner request path. Such a backend would run beside the trusted Leither node or inside another owner-controlled execution environment, hold only a configured key handle or fixed local path, authenticate a request, check LifeDrive rights, and invoke the corresponding Leither API or CLI operation using that owner's key.

Clients never provide an arbitrary key path. A request identifies an already registered key handle; deployment configuration resolves that handle to the local key file. This prevents path substitution and accidental use of another user's credential.

Device registration is implemented for the current single-owner household phase. Each approved browser receives a separate Leither key generated during trusted node-side enrollment; after one identity-file import, the private key stays non-exportable in browser storage and signs short-lived PPTs. An executor must never “authenticate” a remote caller by signing the caller's challenge with the server-held owner key; that would prove only that the server has the key, not who made the request.

### 3.3 Deferred delegation limitations

The active Phase I release exposes no delegated grants. If a future compatibility backend temporarily proxies delegated operations through an owner-authorized executor, the following limitations apply until native delegated rights are authoritative.

Consequences:

- A person with direct filesystem, process, CLI, or owner-key access can bypass an application compatibility layer.
- Compromise of the owner key compromises the drive's root authority.
- App-level revocation cannot erase content or keys already copied by a recipient.
- Such a mode must be labeled **Compatibility Security** in diagnostics and deployment documentation, not “fully decentralized authorization.”

## 4. Rights Model

Leither represents a MiMei right as a `uint64` containing packed Linux-style permission groups. Within each permission group, the familiar file-mode bits apply:

| Bit | Value | Meaning |
|---|---:|---|
| `r` | `4` | Read |
| `w` | `2` | Write |
| `x` | `1` | Execute or use the operation represented by that group |

Bits are combined with bitwise OR, so `6` means read and write and `7` means read, write, and execute. `MMSetRight(authorSID, mid, recipientUID, right)` assigns the packed right to the recipient's stable Leither UID for that MiMei. The author SID must itself be authorized to change the MiMei's rights. A later browser login may produce a different, expiring SID; Leither resolves that SID to the same UID when `MMOpen` checks the stored right. `MMGetRight(sid, mid, uid)` reads the current packed value and should be used before a caller changes selected groups while preserving the remaining bits.

The current owner installation grants `0x07276704` to the owner's UID. That value contains multiple packed permission groups; it must not be reduced to a single Unix `rwx` triplet or described merely as an opaque "full access" role. Code that offers narrower rights must map each LifeDrive operation to the appropriate Leither group and bit defined by the active Leither contract.

LifeDrive also defines product-facing rights by meaning so the UI and policy layer do not expose raw numeric masks:

| Right | Allows | Does not allow by itself |
|---|---|---|
| `view` | List authorized objects, read metadata, download/preview content for which decryption entitlement exists | Mutation, publication, deletion, or granting access |
| `modify` | Create folders, upload, rename, move, copy, and restore within scope | Publication, trash/purge, or granting access |
| `publish` | Publish/unpublish authorized MiMei state and request approved provider operations within policy | Content mutation, deletion, or changing provider policy |
| `delete` | Move objects to trash within scope | Permanent purge unless the grant explicitly includes `allow_purge` and fresh authorization succeeds |
| `manage_access` | Create and revoke subordinate grants within owned scope | Root-owner transfer or delegation beyond the issuer's own rights |

The owner implicitly has all rights over the complete drive. `manage_access` is owner-only in the first production release even though the data model supports later constrained redelegation.

### 4.1 Resource scope

A grant targets one of:

- The complete drive.
- A folder and its descendants.
- One file object.
- Publication operations for a named MiMei.

Scopes use stable drive, folder, and file IDs—not display names or client-supplied physical paths. Moving a granted object preserves the grant on that object. A folder-subtree grant follows the folder and its descendants unless policy explicitly freezes membership at a version.

### 4.2 Evaluation rules

1. Root owner authority is evaluated first.
2. A revoked, expired, not-yet-valid, or malformed grant provides no rights.
3. Active matching grants are combined by union.
4. Rights inherited from a folder apply to descendants.
5. There are no negative grants in Phase I; revocation removes a grant rather than creating a conflicting deny rule.
6. `delete` and `manage_access` never follow from `modify`.
7. Permanent purge requires `delete`, `allow_purge`, fresh proof, and policy approval.
8. An unknown action, scope, principal, or policy fails closed.

## 5. Compatibility Data Objects

All persistent compatibility objects are JSON in the primary File-type MiMei:

```text
/.system/access/
├── config.json
├── principals/
│   └── <principal-id>.json
├── grants/
│   └── <grant-id>.json
└── revocations/
    └── <grant-id>.json
```

The files may use the normal LifeDrive metadata-encryption envelope. Relationship authority remains directory based; these records express access policy, not file hierarchy.

### 5.1 Principal

```json
{
  "schema": "lifedrive.security-principal/v1",
  "principal_id": "usr_7fa...",
  "leither_public_identity": "<public-key-derived-id>",
  "authentication_profile": "lifedrive-device-proof/v1",
  "display_name": "Family Member",
  "state": "active",
  "registered_at": "2026-08-21T10:00:00.000Z"
}
```

The principal ID is stable. Display name is not identity evidence.

### 5.2 Grant

```json
{
  "schema": "lifedrive.security-grant/v1",
  "grant_id": "grt_2pd...",
  "issuer_principal_id": "usr_owner...",
  "subject_principal_id": "usr_7fa...",
  "resource": {
    "kind": "folder_subtree",
    "drive_id": "drv_7m4...",
    "object_id": "fld_2k9..."
  },
  "rights": ["view", "modify"],
  "constraints": {
    "not_before": "2026-08-21T10:00:00.000Z",
    "expires_at": "2027-08-21T10:00:00.000Z",
    "allow_purge": false,
    "allow_redelegate": false
  },
  "policy_version": 1,
  "issued_at": "2026-08-21T10:00:00.000Z",
  "issuer_proof": {
    "profile": "leither-key-signature/v1",
    "signer_identity": "<owner-public-key-derived-id>",
    "value": "<base64-signature>"
  }
}
```

The signature covers a canonical encoding of every field except `issuer_proof.value`. Canonicalization and signature interoperability require published test vectors before implementation. If reliable signing or verification is unavailable in a deployment, delegated grants remain disabled rather than becoming unsigned records.

### 5.3 Revocation

```json
{
  "schema": "lifedrive.security-revocation/v1",
  "grant_id": "grt_2pd...",
  "revoked_by_principal_id": "usr_owner...",
  "revoked_at": "2026-09-01T09:00:00.000Z",
  "reason": "owner_requested",
  "revoker_proof": {
    "profile": "leither-key-signature/v1",
    "signer_identity": "<owner-public-key-derived-id>",
    "value": "<base64-signature>"
  }
}
```

Revocation is append-only and takes precedence over the referenced grant. Deleting a grant file is not a valid revocation.

## 6. Authentication and Session Flow

### 6.1 Implemented owner bootstrap

The implemented Phase I mode is one owner on a physically controlled node:

1. Terminal setup publishes the application under the retained node or selected publisher identity.
2. Leither creates a distinct `sodiumv2` key and self-signed certificate for the primary browser, then signs and verifies the first 15-minute `CertFor=Self` PPT.
3. Setup obtains the PPT's `SignerID`, deterministically resolves the `lifeDrive` File MiMei, and grants that device UID its native MiMei right.
4. The browser imports the App-MID-bound identity once, verifies the private/public key pair, and stores a non-exportable signing key.
5. The browser signs a fresh PPT locally, calls native `LoginWithPPT`, and stores only the returned expiring SID in App-MID-scoped session storage.
6. Every protected request rechecks that SID against the fixed drive MID. A newly granted empty drive verifies `cur` once and commits its first root before normal `last` reads.
7. Sign-out clears the browser session and calls native `Logout`; forgetting the device also deletes the browser key.
8. The retained publisher or host identity can issue a replacement device key, and can revoke an old UID after another device is active.

### 6.2 Delegated mode

Each delegate should own a separate Leither key file and register only its public identity. When interoperable Leither key proof is available, the delegate signs a nonce through a local signer and the private key never travels to LifeDrive.

Before that proof is reliable, the owner may explicitly bind a delegate's claimed Leither public identity to a separate registered application device key. This is labeled **Compatibility Identity** and is only as strong as the owner-approved enrollment. Identity by username, email, device name, bearer token alone, or possession of a copied public key is insufficient.

### 6.3 Application sessions

Compatibility sessions are:

- Short lived and renewable only with valid current proof.
- Bound to a device ID and node profile.
- Stored using Keychain, Android Keystore-backed storage, or secure browser cookie/session mechanisms.
- Revocable by principal, device, or grant change.
- Invalidated on owner-key change, node-identity change, or security-mode change.

Sessions never contain the Leither private key or an unwrapped content key.

## 7. Authorization and Execution Flow

Every privileged operation follows this order:

```text
authenticate principal
  -> normalize action and stable resource IDs
  -> load committed policy and revocation state
  -> authorize requested LifeDrive action
  -> acquire authoritative-writer lock
  -> recheck base version and authorization
  -> execute MiMei mutation or key-authorized network operation
  -> commit operation and audit records
  -> return commit, publication, and protection states separately
```

Authorization is checked twice for long-running mutations: before expensive work begins and immediately before commit. This closes the common window where a right is revoked while an upload is still transferring.

The trusted executor maps conceptual actions to Leither calls. For example, `publish` becomes a Leither publish call with the fixed owner key handle. The mapping is internal; clients cannot submit raw CLI arguments or request arbitrary commands.

## 8. Stable Compatibility-library Contract

The following are conceptual service boundaries, not source-code definitions:

| Component | Responsibility |
|---|---|
| `KeyProvider` | Register fixed local owner-key handles, expose public identity, invoke permitted Leither signing/authority operations, and never expose private bytes |
| `Authenticator` | Enroll application device keys, create challenges, verify device or supported Leither-key proof, and issue/revoke short sessions |
| `PolicyStore` | Read committed principals, grants, revocations, and policy version |
| `Authorizer` | Decide whether a principal may perform an action on stable resources |
| `PrivilegedExecutor` | Invoke only allowlisted Leither operations with the configured owner key |
| `AuditRecorder` | Record actor, device, grant, action, targets, result, and MiMei version without secrets |
| `CapabilityDetector` | Report whether compatibility or native Leither enforcement is available |

Clients depend on application capabilities such as authenticate, check rights, list grants, grant, revoke, and execute an object operation. They do not depend on temporary passport fields, numeric Leither right values, key-file paths, or CLI syntax.

## 9. Key Custody Requirements

### 9.1 Local protection

- One key per user; never reuse one shared key across customers.
- Key files remain outside the repository, MiMei tree, upload staging, logs, diagnostics, and backups of ordinary content; they must never be committed or pushed to Git hosting.
- On POSIX systems, require file mode `0600` and a non-shared parent directory; refuse privileged startup when the file is broadly readable unless an explicit development override is active.
- Configure a fixed absolute path or opaque key handle at deployment time.
- Never accept a key-file path, key bytes, or shell fragment from a network request.
- Do not use the owner signing key directly as a payload-encryption key.
- Zero temporary private-key buffers where the underlying API exposes them.

### 9.2 Recovery

The owner should keep at least one encrypted offline backup of the key and recovery instructions separate from the LifeDrive data it authorizes. Loss of the only key may mean irreversible loss of owner-level mutation or publication authority.

Until native Leither recovery and key rotation are proven, LifeDrive must not promise automatic owner-key recovery. Rotation that changes the public identity may also affect deterministic MiMei ownership and therefore requires an explicit migration procedure.

### 9.3 Cloud deployment

Preferred custody keeps the owner key on an owner-controlled Leither node or appliance. If a cloud deployment stores the key, it becomes a custodial service and must use per-user encrypted key storage, isolated execution, access logging, and a production secret manager or HSM-backed design. A plain key file in a shared application container is not acceptable for production.

## 10. Content Encryption and View Rights

Authorization to view an object and the ability to decrypt it are separate controls.

- `view` allows the request at the policy layer.
- The recipient must also receive a file-key envelope usable by an authorized recipient/device encryption key, or use an explicitly trusted owner-side decryption service.
- A Leither signing identity must not be assumed to support encryption-key agreement.
- End-to-end delegated viewing remains disabled until recipient key wrapping, revocation behavior, and recovery are defined and tested.
- Service-side decryption must be disclosed as a different privacy mode.

This distinction prevents the application from claiming secure sharing merely because a JSON grant exists.

## 11. Audit Requirements

Every allow or deny decision records:

- Request and operation ID.
- Principal and device ID.
- Security backend and backend version.
- Grant IDs used in the decision.
- Normalized action and stable resource IDs.
- Policy version and MiMei base/result version when applicable.
- Allow/deny result and stable reason code.
- Timestamp supplied by the authoritative service.

Audit records exclude private keys, raw signatures used as bearer material, session tokens, decrypted filenames when policy marks them sensitive, plaintext content, and unwrapped data keys.

## 12. Failure Behavior

The layer fails closed when:

- The key file is missing, unreadable, has unsafe permissions, or identifies the wrong owner.
- Node identity changes unexpectedly.
- A signature, grant, revocation, or policy file is invalid.
- The current security backend cannot verify the requested proof.
- The action-to-Leither mapping is unknown.
- The grant expires or is revoked before commit.
- The authoritative version changes and scope cannot be re-evaluated safely.
- Audit persistence required for a privileged operation fails.

A failure before MiMei backup leaves no committed data change. An uncertain result after dispatch is reconciled by operation ID and current MiMei version before retry.

## 13. UI Rules

- Normal owner workflows say **Unlock**, **Authorize**, and **Access**, not “enter private key.”
- The UI never asks the user to paste a private key into a form.
- A local key-file picker, if needed for setup, imports into protected configuration and never uploads the file.
- Settings show the public key identity and key status, never private key content.
- Diagnostics show the versioned native owner-security backend; a future compatibility backend must label itself separately.
- Grant UI exposes View, Modify, Publish, and Delete independently.
- Permanent purge and access delegation require fresh owner proof.
- Delegated sharing remains labeled experimental until both authorization and content-key delivery are enforced.

## 14. Migration to Native Leither Security

Migration occurs behind the same `SecurityCompat` contract:

1. Detect a versioned native Leither security capability set.
2. Define an explicit mapping from LifeDrive rights to stable Leither rights; never copy temporary numeric constants by assumption.
3. Translate active grants into native rights, passports, or capability objects.
4. Run a dual-decision observation period and report mismatches without broadening access.
5. Make native Leither enforcement authoritative after conformance and revocation tests pass.
6. Stop proxying delegated operations through the owner's key.
7. Retain compatibility grant and audit records for migration evidence and rollback.

Migration is complete only when owner, delegate, expiry, revocation, device loss, node replacement, and recovery scenarios behave consistently across Vue, iOS, Android, the LifeDrive service, and Leither.

## 15. Current Phase I Release Boundary

### Required

- One native local owner per household node.
- Terminal bootstrap using the retained publisher or host identity.
- Native `sodiumv2` device identities, `LoginWithPPT`, expiring SID storage, and native `Logout`.
- Deterministic drive grant and fail-closed MiMei-right checks on every protected request.
- Allowlisted privileged execution with no client-supplied command, session, or key path.
- Secret-free setup and application logs.
- Clear native owner-security and private-local distribution status.

### Feature-flagged until proven

- Delegated household-user key proof.
- Passkey or platform-user-presence gating for locally stored device keys.
- Delegated View, Modify, Publish, and Delete grants.
- Recipient content-key wrapping.
- Access-management UI.
- Mapping to native Leither `setright`, passports, and sessions.

### Explicitly unsupported

- Uploading a private key from a web or mobile request.
- A shared root key for multiple users.
- Unsigned delegated grants.
- Identity based only on a username or claimed user ID.
- Silent fallback from failed native authorization to permissive compatibility behavior.
- Claims that app-level policy prevents a node administrator or owner-key holder from bypassing it.

## 16. Acceptance Gates

Before compatibility security is enabled outside development:

1. The correct public identity is derived from each configured key without exposing private content.
2. A mismatched, missing, or broadly readable key fails privileged startup.
3. A client cannot select a different key path through request data.
4. Possession of the server-side owner key alone cannot create a client session; the caller must prove a registered device key or another approved caller credential.
5. Every protected action has exactly one allowlisted mapping and required right.
6. View, Modify, Publish, Delete, and Manage Access are tested as independent rights.
7. Grant expiry and revocation take effect before the next protected request and before commit.
8. An upload whose right is revoked during transfer cannot commit.
9. Retrying an uncertain privileged operation cannot duplicate the logical mutation.
10. Logs and diagnostics contain no key bytes, sessions, unwrapped keys, or plaintext content.
11. The UI and documentation accurately identify compatibility mode and its limitations.

## Shared links

A share link is the node's own committed-read URL for an item:

```text
<node>/mm/<drive-mid>:last/<path>
```

Reading a committed version needs no session. Verified on Leither V0.24.12 that
`mfls("", "mm://<drive-mid>:last/")` and `MMOpenUrl("", ...)` both succeed with an
empty SID, and that the same URL fetched over plain HTTP returns file bytes and a
browsable directory index. That is why a shared link opens in any browser without
pairing a device.

It also means a shared link is a locator, not a key. The underlying object is
already readable by anyone who can reach the node and knows the drive MID and
path, so:

- Sharing grants no access that did not already exist.
- A link cannot be revoked. Removing the share record changes nothing; only
  deleting or moving the item does.
- The expiry, download limit and password recorded when a link is created are
  local bookkeeping in the creating browser. The node does not see or enforce
  them, and they must not be described to users as access control.

Anything stronger requires the drive to stop being publicly readable, which means
changing the MiMei right and re-verifying that an empty-SID read is refused.
