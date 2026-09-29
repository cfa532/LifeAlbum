# LifeDrive Account and Tweet Binding Design

**Status:** Deferred discussion draft; not the current Phase I onboarding model
**Scope:** Local-first onboarding, optional LifeDrive registration, anonymous-drive migration, and optional Tweet account linking  
**Applies to:** LifeDriveServerApp and the LifeDrive web, iOS, and Android clients

## 1. Purpose

LifeDrive must be useful immediately after installation. Registration must not stand between a person and their local files. At the same time, registration should unlock services that require a durable identity, including remote access, trusted devices, revocable sharing, recovery, and cloud or distributed protection.

The existing Tweet system has web, iOS, and Android clients backed by TweetBackendApp. LifeDrive should allow a Tweet identity to be connected without copying Tweet credentials or making TweetBackendApp a permanent dependency for ordinary local file access.

This document records the current design direction. It intentionally leaves several policy choices open for further consideration.

> Current implementation note: the Phase I web app uses one owner with one or more native Leither device-key identities created during terminal setup. The chosen public name is only the default `lepan.org` label, while `--skip-domain` omits only public-address registration. There is no anonymous-drive-to-account migration and no Tweet binding in the current application. The remainder of this document is retained as a possible future model and does not override the implemented contracts in `LIFEDRIVE_DESIGN.md`, `LIFEDRIVE_FUNCTIONAL_REQUIREMENTS.md`, or `LIFEDRIVE_SERVER_APP.md`.

## 2. Design Principles

1. **Local first.** A newly installed LifeDrive is immediately usable without an account or an Internet connection.
2. **Convenience first.** Registration is optional and introduced through useful benefits rather than a blocking screen.
3. **One owner.** A registered LifeDrive has one owner identity, although that owner may use multiple devices and login methods.
4. **Tweet is optional.** A Tweet account may be connected at registration time or later. LifeDrive remains usable when TweetBackendApp is unavailable.
5. **No credential duplication.** LifeDrive never receives or stores the user's Tweet password.
6. **Stable identity.** Storage ownership uses stable identifiers rather than mutable display names or browser-local account state.
7. **No content re-upload during registration.** Migration from the anonymous drive to the registered drive reuses the existing IPFS directory DAG.
8. **No automatic account or drive merge.** Conflicts require an explicit user decision and a separately designed transfer or merge operation.
9. **Recoverability.** Registration, linking, and migration must preserve a rollback path until the new drive has been verified.
10. **Replaceable security adapter.** Interim authorization remains behind SecurityCompat so native Leither rights can replace it later.

## 3. Identity and Ownership Model

LifeDrive has three identity stages:

```text
Unregistered local installation
          |
          | optional LifeDrive registration
          v
Registered LifeDrive owner
          |
          | optional Tweet account linking
          v
One LifeDrive owner with two login identities
```

The LifeDrive account is the owner of the registered drive. A connected Tweet account is an additional way to authenticate as that same owner; it does not become a second LifeDrive user.

"Sole user" means:

- Exactly one owner account controls the LifeDrive.
- The owner may enroll multiple web, iOS, and Android devices.
- A guest using a future share link is not a LifeDrive user.
- Multi-owner folders, household accounts, and general ACLs are outside the initial account model.
- One LifeDrive owner may eventually own multiple LifeDrive instances, such as a home node, a cloud drive, a replacement node, or a VIP system.

TweetWeb may initiate account creation and login, but it is a client. The authoritative Tweet identity is the stable user MiMei ID recognized by TweetBackendApp. A local browser profile, username string, or cached TweetWeb state is not sufficient proof of identity.

## 4. Unregistered Local Mode

After installation, LifeDrive opens the default local File MiMei immediately. The user is not required to create a username or password.

The unregistered experience includes the fundamental local-drive functions:

- Browse root and nested folders.
- Upload and download files.
- Preview supported media, text, and documents.
- Create, rename, move, and copy folders and files.
- Move items to Trash, restore them, and purge them.
- Use the drive over the trusted local network.

The anonymous drive is associated with the LifeDrive installation, not a globally registered person. The current default `lifeDrive` File MiMei can serve this role for the existing installation.

The onboarding interface should make immediate use the primary action. Registration remains visible but optional:

- **Start using LifeDrive**
- **Create a LifeDrive account**
- **Use an existing Tweet account**
- **Learn what registration adds**

## 5. Registration Benefits

Features that depend on a durable identity are suitable for registered users. The initial candidate set is:

- Remote access outside the trusted local network.
- Trusted-device enrollment and removal.
- Revocable and expiring file-sharing links.
- Multi-device synchronization.
- Cloud backup or additional Leither providers.
- Account and device recovery.
- Ownership transfer.
- Tweet media import and cross-application workflows.

Basic local file management should remain available without registration. The exact registered-only feature boundary remains an open product decision.

## 6. Registration Choices

Before creating a LifeDrive account, the application informs the user that an existing Tweet account can be connected.

Supported paths are:

### 6.1 Independent LifeDrive Registration

The user chooses a LifeDrive username, creates the account, and may connect Tweet later.

### 6.2 Tweet-Assisted LifeDrive Registration

The user authenticates with Tweet first. LifeDrive suggests the Tweet username but still asks the user to choose or confirm a LifeDrive username. Registration creates a LifeDrive account and records the Tweet identity as a linked login.

### 6.3 Continue Without Registration

The user dismisses the registration offer and continues using the anonymous local drive. Registration remains available later from Settings.

Tweet-assisted registration must not make the Tweet username or Tweet service the permanent storage authority. The LifeDrive account remains independently identifiable and locally usable.

## 7. Username-Based Registered File MiMei

The registered File MiMei is created deterministically from the canonical LifeDrive username. Conceptually:

```text
MMCreate(
    authorSid,
    LIFEDRIVE_APP_ID,
    LIFEDRIVE_DRIVE_EXT,
    "lifedrive:user:" + canonicalUsername,
    FILE_TYPE,
    rights
)
```

Repeated creation with the same namespace and canonical username resolves the same MiMei according to Leither's deterministic non-auto mark behavior.

### 7.1 Username Requirements

Before implementation, LifeDrive must define:

- Unicode normalization.
- Case folding and comparison rules.
- Allowed characters and length.
- Reserved names.
- Uniqueness scope.
- Whether the storage username can ever change.

The current recommendation is to make the canonical storage username immutable. A separate display name may change without changing the File MiMei identity. If Tweet-assisted registration is used, the Tweet username is only a suggested starting value.

## 8. Anonymous-to-Registered Drive Migration

Registration creates a username-based File MiMei and adopts the existing anonymous drive contents. File bytes must not cross the network or be imported into IPFS again.

The anonymous drive's committed root CID already identifies the complete directory DAG. The new registered MiMei can commit that same root CID:

```text
anonymous File MiMei:last
          |
          | read committed root CID
          v
registered username File MiMei:cur
          |
          | MFSetCid(existingRootCid)
          v
registered username File MiMei:last
```

### 8.1 Migration Procedure

1. Authenticate or complete registration for the intended LifeDrive owner.
2. Briefly serialize mutations against the anonymous drive.
3. Create or resolve the username-based File MiMei.
4. Obtain the anonymous drive's committed root CID and version.
5. Assign that root CID to the new File MiMei and create its initial committed version.
6. Verify the new root CID and reconstruct its directory listing.
7. Atomically change the installation's active-drive pointer to the new MiMei.
8. Resume writes against the registered drive.
9. Retain the anonymous MiMei read-only for a recovery period.
10. After explicit policy approval, delete eligible old MiMei versions and allow Leither repository GC to cleanse loose data.

Because both MiMei versions initially reference the same immutable IPFS DAG, the migration should be fast and require little or no additional content storage.

### 8.2 Migration Failure

If creation, commit, or verification fails, the anonymous MiMei remains active and writable. The application must not report registration migration as complete until the new drive has passed verification and the active-drive pointer has changed successfully.

## 9. Connecting a Tweet Account

Tweet linking is an identity-link operation, not a file migration and not an account merge.

The connection can occur during LifeDrive registration or after both accounts already exist.

### 9.1 Linking Two Existing Registered Accounts

Yes, an existing registered LifeDrive account and an existing registered Tweet account can be linked.

The flow is:

1. The user authenticates to the registered LifeDrive account.
2. The user selects **Connect Tweet account**.
3. The user authenticates or confirms an active session in TweetWeb or another Tweet client.
4. TweetBackendApp issues a short-lived, single-use linking assertion.
5. LifeDriveServerApp verifies and consumes the assertion directly with TweetBackendApp.
6. LifeDrive records the stable Tweet user MiMei ID as a linked login identity for the existing LifeDrive owner.
7. Both systems show a confirmation naming the two accounts that were connected.

The registered LifeDrive File MiMei remains unchanged. No file migration occurs merely because a Tweet identity was added.

### 9.2 Conceptual Linking Assertion

A linking assertion contains at least:

```text
Tweet application identity
stable Tweet user MiMei ID
LifeDrive account or binding request ID
random nonce
issued time
expiration time
single-use identifier
```

The browser may carry the assertion between applications, but it cannot validate its own claim. LifeDriveServerApp must verify it through a trusted TweetBackendApp contract or a future verifiable signature mechanism.

Tweet passwords, raw server keys, and reusable Tweet sessions are never transferred to LifeDrive.

## 10. Linked Login and Offline Use

Tweet linking must not violate local-first availability.

After a successful Tweet-backed login or device enrollment, LifeDrive issues its own device-scoped session or trusted-device credential. The owner can continue using the local drive when the Internet or TweetBackendApp is unavailable.

TweetBackendApp is contacted again only when required, such as:

- Connecting or replacing a Tweet identity.
- Enrolling a new device through Tweet authentication.
- Recovering an account.
- Confirming a sensitive account change.
- Refreshing an assertion when the local trust policy requires it.

Ordinary local browsing and file operations do not depend on a live Tweet service.

## 11. Binding State

Ownership and identity-link state must not live under the user-visible `/appDrive` hierarchy. It belongs in a separate private control File MiMei or an equivalent future native Leither security facility.

A minimal control record contains:

```text
LifeDrive account ID
canonical LifeDrive username
active drive MiMei ID
installation or drive instance ID
linked Tweet application ID
linked Tweet user MiMei ID
binding status
binding epoch
created and modified times
recovery policy identifier
```

This record contains no password, private key, reusable session, or raw one-time assertion. JSON is acceptable here because identity linking is control metadata that cannot be represented by the user's directory hierarchy. It is not a file catalog.

## 12. Authorization Model

For the interim implementation, SecurityCompat resolves a verified identity into a LifeDrive principal:

```text
LifeDrive credential ─┐
                      ├─> same sole LifeDrive owner principal
linked Tweet identity ┘
```

Only that principal receives owner operations such as view, modify, delete, publish, device management, or account management according to policy.

The protected server-side Leither key performs the authorized storage operation. Clients never receive the key or supply its path. When native Leither authorization becomes production-ready, it can replace SecurityCompat without changing the account-linking experience.

## 13. Conflict and Uniqueness Rules

Linking fails safely when:

- The Tweet identity is already linked to another LifeDrive account.
- The LifeDrive account is already linked to a different Tweet identity.
- Either account cannot prove current control.
- The assertion is expired, malformed, replayed, or issued for another binding request.
- The target LifeDrive is already owned by another LifeDrive account.

The first release should use a one-to-one link between a LifeDrive account and a Tweet account. A conflict is resolved through an explicit unlink or ownership-transfer flow, not an automatic merge.

Unlinking a Tweet identity does not delete either account or any files. Before unlinking, LifeDrive must ensure that the owner retains a valid LifeDrive credential and recovery path.

## 14. Recovery and Ownership Transfer

A lifetime archive must not become inaccessible solely because the Tweet account, Internet connection, or external account service is unavailable.

Recovery should combine:

- Physical or administrative access to the LifeDrive node.
- A recovery secret or key kept outside the repository and normal drive contents.
- Explicit confirmation of the target LifeDrive account.

Recovery may attach the existing drive to a replacement LifeDrive identity without re-uploading its files. Ordinary Tweet authentication must never replace an existing LifeDrive owner.

Ownership transfer is distinct from recovery and Tweet linking. It requires a deliberate future workflow with clear consequences, confirmation from the current owner when available, audit information, and a rollback policy.

## 15. Client Experience

The binding protocol is server-defined and shared by all clients. TweetWeb and the LifeDrive web client can implement it first, but it must not depend on browser-only state.

Expected client forms are:

- **Web:** Redirect or popup confirmation followed by a one-time assertion exchange.
- **iOS and Android:** Universal link, app link, or system browser authentication returning to LifeDrive.
- **Local appliance fallback:** Pairing code or QR code tied to a short-lived nonce.

Every client presents the same conceptual choices and results. A user who registered through the web can later sign in from iOS or Android without creating another drive.

## 16. Account and Drive Scenarios

| Starting state | User action | Result |
|---|---|---|
| New installation, no accounts | Continue locally | Anonymous installation drive remains active |
| Anonymous drive, no Tweet account | Create LifeDrive account | Username MiMei is created and anonymous root CID is adopted |
| Anonymous drive, existing Tweet account | Register using Tweet | User confirms a LifeDrive username; drive migrates and Tweet is linked |
| Registered LifeDrive, no Tweet link | Connect existing Tweet | Identity link is added; drive remains unchanged |
| Registered Tweet and registered LifeDrive | Prove both accounts and connect | Existing accounts are linked; no content migration |
| Tweet already linked elsewhere | Attempt another link | Operation stops and requires explicit unlink or transfer |
| Registered owner temporarily offline | Use trusted local device | Local drive remains available without TweetBackendApp |
| Registration migration fails | Return to local use | Anonymous drive remains authoritative |

## 17. Implementation Stages

### Stage 1: Identity Contract

- Define canonical LifeDrive usernames and uniqueness.
- Define stable LifeDrive account identifiers.
- Define the Tweet identity assertion and verification contract.
- Define control-MiMei ownership state and state transitions.

### Stage 2: Local Registration and Migration

- Register a LifeDrive username.
- Create the username-based File MiMei.
- Adopt the anonymous drive root CID.
- Verify and atomically switch the active drive.
- Preserve rollback state.

### Stage 3: TweetWeb Linking

- Inform users about Tweet linking before registration.
- Support Tweet-assisted LifeDrive registration.
- Link two already-registered accounts.
- Enforce replay, expiry, and uniqueness rules.

### Stage 4: Owner Sessions

- Replace unrestricted compatibility access with the sole-owner principal.
- Issue local trusted-device sessions.
- Preserve offline local access.
- Add unlink and device removal.

### Stage 5: Native Client Parity

- Implement the same registration and linking protocol on iOS and Android.
- Add deep-link and pairing-code flows.
- Verify that every client resolves the same registered drive.

### Stage 6: Recovery and Registered Services

- Implement recovery and deliberate ownership transfer.
- Add registered-only remote access, sharing, backup, and synchronization features.
- Replace SecurityCompat with native Leither rights when they are ready.

## 18. Open Decisions

The following decisions remain intentionally unresolved:

1. What exact local features remain available forever without registration?
2. Which features provide the clearest reason to register first?
3. Is the canonical LifeDrive username globally unique or unique within a deployment or account service?
4. Is the canonical storage username permanently immutable?
5. Can one LifeDrive account link more than one Tweet identity in a later release?
6. Can one Tweet identity own or authenticate multiple LifeDrive accounts?
7. What is the anonymous-drive rollback retention period after migration?
8. What proof is required to remove or replace a linked Tweet account?
9. Where will the authoritative LifeDrive account registry run in local, cloud, and VIP configurations?
10. How will remote registration and recovery work when the LifeDrive node is reachable only through a private LAN?
11. Which parts of the interim identity state move into native Leither authorization later?
12. What user-visible language best distinguishes account linking, drive migration, recovery, and ownership transfer?

## 19. Current Direction

The current preferred direction is:

> LifeDrive starts as an immediately usable anonymous local drive. Registration creates a deterministic username-based File MiMei and adopts the existing drive's root CID without re-uploading content. The registered LifeDrive account becomes the sole owner. A Tweet account may be connected during registration or later—including when both accounts already exist—and acts as an additional login identity rather than another owner. Local access remains available without a live dependency on TweetBackendApp.
