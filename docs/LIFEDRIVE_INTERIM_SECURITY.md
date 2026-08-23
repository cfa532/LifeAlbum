# LifeDrive Interim Security and Authorization Compatibility Layer

**Status:** Future production-compatibility design; current Phase I remains registration-free private development
**Applies to:** LifeDrive service, Leither adapter, Vue web, Swift/UIKit iOS, and Kotlin Android  
**Current root credential:** One deployment-configured Leither author key file; the filename is arbitrary (`gen8.key` is only one local example)
**Replacement target:** Native Leither identity, passport, session, and MiMei-right enforcement when production-ready

## 1. Decision

Leither's intended key, certificate, passport, session, and MiMei-right model is the long-term security foundation. That complete authentication and authorization path is still under development and is not yet a production dependency for LifeDrive.

The current Phase I household build has no account, username, device registration, or delegated-access flow. LifeDriveServerApp places an application-owned **Security Compatibility Layer**, called `SecurityCompat`, around privileged Leither operations and discloses that it is a private-development feature gate rather than authentication. Foreground clients do not invoke privileged `lapi` operations directly.

The longer-term contract described in the remainder of this document has two replaceable backends:

1. **Compatibility backend:** Uses the user's configured Leither private-key file for owner-authorized operations and enforces delegated rights in LifeDrive.
2. **Native backend:** Will use production Leither passports, sessions, and MiMei rights without changing client behavior or LifeDrive business rules.

The compatibility backend is a temporary enforcement layer, not a substitute for completed Leither security.

## 2. Verified Current Mechanism

Leither identities are based on asymmetric keys. The installed CLI exposes the following relevant behavior:

- Global `--key-file` / `-k` selects the key used for a request.
- Global `--ppt` / `-p` accepts a passport where supported.
- `mimei publish` accepts the global key-file option.
- `mimei setright` exists and accepts a MiMei ID, user ID, and numeric right.
- LPki commands expose key, public-key, certificate, passport, session, and service concepts.

These commands demonstrate the intended security model, but LifeDrive must not assume that all related enforcement, remote authentication, delegation, revocation, and client interoperability are production-ready.

## 3. Security Boundary

### 3.1 What the owner key means

The current household deployment has one configured Leither author key file. A later multi-owner product must give each owner a distinct key file whose public identity binds that owner to a drive. Possession of the private key authorizes operations that Leither currently protects, such as publication.

The owner key is a signing and authority credential. It is not:

- A file-payload encryption key.
- A session token.
- A key that should be copied into MiMei.
- A credential that may be uploaded by a browser or mobile request.
- A shared service-wide key for multiple users.
- Proof that a remote caller is the owner merely because the server can access the file.

### 3.2 Trusted owner-side executor

The compatibility backend runs beside the trusted Leither node or inside another owner-controlled execution environment. It holds only a configured key handle or fixed local path. After authenticating a request and checking LifeDrive rights, it invokes the corresponding Leither API or CLI operation using that owner's key.

Clients never provide an arbitrary key path. A request identifies an already registered key handle; deployment configuration resolves that handle to the local key file. This prevents path substitution and accidental use of another user's credential.

Device registration is not implemented in the registration-free household phase. When production client authentication is introduced, it should use a separate application device key registered during trusted owner enrollment. The device private key stays in the platform's protected storage and signs session challenges. The executor must never “authenticate” a remote caller by signing the caller's challenge with the server-held owner key; that would prove only that the server has the key, not who made the request.

### 3.3 Current limitation

Delegated rights are enforced by the LifeDrive service before it performs an owner-authorized Leither operation. Until native Leither rights are ready, the underlying Leither node does not independently prove every LifeDrive grant.

Consequences:

- A person with direct filesystem, process, CLI, or owner-key access can bypass `SecurityCompat`.
- Compromise of the owner key compromises the drive's root authority.
- App-level revocation cannot erase content or keys already copied by a recipient.
- This mode must be labeled **Compatibility Security** in diagnostics and deployment documentation, not “fully decentralized authorization.”

## 4. Rights Model

Phase I defines rights by meaning rather than by temporary Leither numeric values.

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

### 6.1 Owner bootstrap and device enrollment

The minimum safe Phase I mode is one owner using a trusted node on which the key file is already configured:

1. A local trusted setup action resolves the configured Leither private-key file, derives its public identity, and confirms that it matches the drive owner.
2. Setup registers the first application's device public key while local owner authority is present.
3. The device stores its private key in Keychain, Android Keystore-backed storage, or a protected non-exportable web credential facility.
4. For normal login, `SecurityCompat` sends a fresh challenge to the device.
5. The device signs the challenge; the service verifies it against the committed device binding and issues a short-lived application session bound to principal, device, node, and owner-key identity.
6. A new device requires approval by an active owner device or another local owner bootstrap action.
7. Every request re-evaluates current device, grant, and owner state; a session is not a cached authorization decision.

This separation is deliberate: the configured owner key file authorizes Leither operations, while the registered application device key authenticates the remote client during compatibility mode.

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
- Diagnostics show **Compatibility Security** while the temporary backend is active.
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

## 15. Phase I Release Boundary

### Required

- One configured key handle per owner.
- Trusted owner bootstrap, registered application device proof, and short-lived LifeDrive sessions.
- Allowlisted privileged execution using the correct owner key.
- Fail-closed rights checks on every request and immediately before commit.
- Rights vocabulary and persistent grant/revocation schemas.
- Complete audit trail without secrets.
- Clear Compatibility Security status.

### Feature-flagged until proven

- Delegated key-proof authentication.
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
