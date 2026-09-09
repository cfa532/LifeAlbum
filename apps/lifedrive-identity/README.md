# LifeDrive household identity service

This compiled service implements mobile-led household enrollment and per-user storage authority. It runs beside Leither, outside the distributed MApp. The existing single-owner mode remains available when `lifeDrive.households.json` is absent.

See the [2026-09-08 implementation record](../../docs/LIFEDRIVE_SESSION_2026-09-08.md) for confirmed MiniPC setup, the subsequent version `172` publication and iPhone installation, and activation/release status.

## Implemented

- One-time node claims and household-member invitations, bound to an independently generated mobile key.
- Separate Leither authority, private drive File MiMei, and identity File MiMei per person.
- Signed, replay-protected device requests; no user-authority SID or Leither upload handle reaches a client.
- User identity invitation files, approval codes, device lists, renaming, management permission, and revocation.
- Temporary, per-tab browser keys with server-enforced eight-hour expiry; persistent native keys in iOS Keychain.
- Device-scoped uploads and expiring download tickets, checked again after every bounded file chunk.
- Per-drive staging reconstructed from committed state, serialized mutations, and no fallback to a new empty drive when an existing drive cannot be read.
- Older encrypted recovery APIs and formats remain for compatibility. Recovery export and secret entry are removed from the app; a dedicated node-operator repair command remains future work.
- Fresh household setup with an empty personal drive; no legacy-file migration or old owner credential is required.

## Node discovery and setup

The default transport follows `docs/LIFEDRIVE_REACHING_A_NODE.md`: the browser opens `http://drive.inoku.uk/?n=<node-id>` and the phone resolves the node through `NodeEndpoint`, preferring LAN addresses. The identity service listens only on `127.0.0.1:4811`. Public clients call the fixed `household_request` MApp entry through the node's existing Leither endpoint. The MApp uses `lapi.InitStubByUrl` to call the service directly over Hprose WebSocket at `ws://127.0.0.1:4811/ws3/`. The two data operations are `HouseholdRequest` and `HouseholdFile`; the former carries the existing encrypted envelope and the latter checks the temporary file ticket on every bounded chunk. Calls have a 60-second client timeout, requests and connections are bounded, and `HouseholdClose` releases the connection when the MApp finishes. Abandoned connections close after 90 seconds. No temporary request files or polling are used. No additional public port, household DNS name, certificate, or Tailscale membership is needed.

## The service never calls back into the MApp

This is the rule the whole request path depends on, and breaking it is not a
slow path but a deadlock.

Leither runs a published application's Go code in one `ixgo` interpreter. A
public request arrives as the `household_request` MApp entry, which occupies
that interpreter for as long as it waits on this service. If the service then
asks Leither to run another MApp entry, that entry cannot start until the
request waiting for it has finished, and neither ever does. It breaks only when
the 60-second client timeout fires, and for that whole minute no other entry can
run either -- so one stalled operation makes every unrelated screen look broken.

Measured on MiniPC on 2026-09-09: three nested calls resolved at 10:12:19,
10:12:33 and 10:12:50 and none of them began until 10:13:04.

Every allowlisted operation is therefore served here, against Leither's native
MiMei RPC, which does not enter the interpreter:

| Served natively | Notes |
|---|---|
| `health` | Answered before the session and drive are resolved; needs neither |
| `access_check`, `drive_open`, `drive_list`, `file_get_info`, `file_read`, `trash_list` | Reads |
| `folder_create`, `object_move`, `object_copy`, `object_trash`, `trash_restore`, `object_purge` | Staged under `/lifedrive-work/<drive mid>`, committed with `FilesFlush` then `MFSetCid` |
| `upload_begin`, `upload_write`, `upload_complete`, `upload_abort` | Staged in a scratch MiMei the user's authority creates |
| `storage_get`, `storage_set_limit` | Reads or atomically updates Leither's datastore configuration; usage comes from native `RepoStat` |

`storage_set_limit` now uses the native path in source. It retains the household
administrator check, positive whole-GB and overflow validation, rejection below
reported usage, and the restart-required response. It preserves unrelated config
fields and never restarts Leither. This quota fix was compiled from `28e2827`
and deployed to MiniPC on 2026-09-09. The running binary checksum and service
health were verified, and the user confirmed that the storage limit updates.
Only the identity service was restarted; Leither kept its process. The missing
iOS restart toast is fixed in source and requires an updated phone build.

Storage usage is the native `RepoStat` total for Leither's repository, including
other applications, rather than a sum of visible LifeDrive files. A follow-up
fixed Hprose's lowercase field names being misread as zero. The shared decoder
now drives displayed usage, the below-usage quota guard and pending-restart
detection. It was deployed to MiniPC and a read-only query through the production
storage handler reported about 184.47 GB used. Missing or malformed statistics
are treated as unavailable.

The request dispatcher rejects entries without a native handler instead of
falling back to `RunMApp`. The only remaining `RunMApp` call is the startup
compatibility probe, before the service accepts requests; it is not nested
inside a waiting `household_request`.

`MMBackup` follows the scratch MiMei's commit, because `MFSetData` writes `cur`
and only a backup makes `last` resolve. It must **not** follow the drive's
commit: `MFSetCid` backs up internally, and a second backup snapshots the
MiMei's own `cur` and overwrites the tree just set.

The MApp keeps its own copies of these entries, which the browser still calls.
The two implementations must agree on paths, limits, reserved names, rollback
and error codes; the service's versions are deliberate ports rather than
rewrites for that reason. Nothing enforces the agreement automatically.

The Hprose service and MApp must be upgraded together from 0.7.19: the new service requires `household_rpc: 1` in application health and refuses an older cached MApp. An already running identity process must be restarted to load its new binary; Leither itself does not need a restart. The 0.7.19 installer uses the previous mailbox implementation; 0.7.20 replaces it with Hprose.

The invitation carries an X25519 node public key. Every request uses a fresh ephemeral key, HKDF-SHA256 and AES-256-GCM; request and response keys are distinct and bound to the node ID and both public keys. The encrypted payload contains the existing Ed25519 device proof and nonce. Native users pin the key from their invitation. Addresses may change without changing this identity. Never put `transport.key` in the MApp or a public archive.

The HTTP web client retains the trust limitations described in the reaching-a-node document: active replacement of the delivered JavaScript is not prevented by an encrypted API. Browser download tickets currently stream through HTTP; do not describe those downloads as encrypted transport. Native media uses authenticated encrypted bounded reads through the existing cache/resource loader, including range requests, instead of an expiring bearer URL.

Direct mode depends on native Leither MiMei rights. It requires creation policy `0`, reads the stored default rights back, and requires anonymous byte reads and directory listings to return Leither’s explicit permission-denied error. `MMOpen` may return a handle without granting either operation. Committed drive and identity data must also be readable through the user authority’s session. The application-asset HTTP route is not a permission API and is not used to gate enrollment. This does not claim encryption at rest or protection against the node administrator or a separately configured raw CID/file export. Existing optional TLS mode retains its explicit upstream-isolation requirement.

The published installer baseline used on MiniPC was:

```bash
npx --yes @inoku/lifedrive@0.7.20 --upgrade --household
```

Successful pairing on 2026-09-08 also required the MiniPC fixes recorded below. Those identity-service and installer fixes are not included in the immutable npm 0.7.20 package; they are now distributed in 0.7.21. The corrected MApp was published under the existing application MID.

The helper discovers the running node's ID and local port, preserves the published app MID, creates private configuration under `<Leither root>/.lifedrive-household/`, and prints a ten-minute setup invitation. On Linux it installs and starts **only** `lifedrive-identity.service` through sudo, under the invoking account. It never restarts Leither. On macOS it prints the foreground start command. The configuration and binary can also be run manually.

On iPhone, open **Settings → Set up users**, paste the invitation and enter the names. Claiming creates an empty personal drive. Existing legacy files are not imported. **My devices → Pair another device** creates a binding invitation and immediately opens the system share sheet. Send it through AirDrop or a compatible messaging/social app; **Save to Files** is one optional destination, not a prerequisite. Import the attachment on the new device and approve the matching code on the existing manager. **Invite another user** uses the same share sheet. Recovery export and recovery-secret entry are removed from the app; users without a working paired device are directed to the node operator. The ordinary browser URL detects household mode through node health after setup.

The share sheet uses a temporary attachment that is removed when sharing is completed or dismissed; it does not require a persistent copy in iCloud Drive or the user's Files folders. This source change requires an updated iOS app. **Pair a browser** is a separate screen: copy/share the node-hosted HTTP browser URL, open it on the computer, scan the browser QR in LifeDrive, and approve. The browser opens the personal drive automatically. The node-hosted URL loads the published MApp bundle; it does not depend on the separately hosted static browser copy being updated. A LAN address requires the computer to be on the same network.

If an unused invitation expires before a claim is reserved, stop only the identity service and rerun setup. Once a claim is reserved, retry with the original invitation on the same phone: the pending device key and claim can resume after the ten-minute expiry. Do not clear the phone's pending identity or generate a replacement invitation to recover that claim. A completed claim must not be reset; add further devices through My devices. An ordinary npm upgrade preserves configured users; restart only the identity service when its binary changes.

The optional private `app_version` configuration is for staging an explicit published version; normal installations leave it unset and follow `last`. The MApp advertises `household_transport=1` as well as the existing household protocol. Setup refuses an older app and attempts synchronization once. Publishing the same app MID remains the application update mechanism.

## Future iOS, Android, and social-app sync

Sync belongs to the persistent native device identity, never the temporary browser credential. Scope its queue/checkpoints to `(node_id, user_id, drive_mid, device_id)` so changing accounts cannot upload to the previous person's drive. Native credentials have no browser-style expiry; revocation remains effective on every request. Household Keychain items use `AfterFirstUnlockThisDeviceOnly` so future background sync can sign while the phone is locked after its first unlock following a reboot; they do not migrate through an iCloud Keychain backup.

The existing opaque upload records survive identity-service restarts. `upload_status` returns the owning device's acknowledged offset, size and expiry without exposing Leither handles. Successful chunks renew the thirty-minute inactivity window. A client that loses a response should query status before deciding which chunk to resend. The current foreground uploader still aborts on failure: the persistent background queue and resume behavior are future iOS work.

Before implementing automatic sync, add stable source identifiers (Photos asset/resource IDs or file-provider IDs), idempotent begin/commit reconciliation, source modification versions, conflict policy, and a paginated change cursor. An upload record alone cannot reconcile a successful commit whose reply was lost. Preserve originals and Live Photo components explicitly; deletion propagation must be an explicit sync policy. Background scheduling, device-keystore access and source permissions remain platform-specific client concerns on both iOS and Android. No sync engine is implemented in this change.

The same server contract applies to Android: an independent persistent device key, the same personal drive, resumable uploads, revocation, and account-scoped checkpoints. Android should keep its native credential in its platform keystore and implement its own background scheduling and permission handling; it must not reuse the browser session or copy another phone's key.

Treat photo libraries, selected files/folders, WeChat, LINE, Messenger, and future integrations as separate **sync sources** feeding this shared transfer contract. A source adapter discovers authorized content, supplies stable item identifiers and versions, and describes its available operations. The server should not depend on a particular mobile OS or social app.

- Extend queue/checkpoint scope with `(source_type, source_account_id, source_instance_id)`. Keep two accounts in the same app and two phones' copies distinct until an explicit reconciliation rule matches them. Local app identifiers are not assumed to be globally unique.
- Record origin, original name/path, source item ID, modification version, capture/message timestamps where available, content checksum, and relationships between an item and its attachments. Preserve original exports with enough metadata to interpret them; do not flatten conversation context into an unlabeled media folder.
- Model capabilities per adapter: one-time import, repeated export ingestion, incremental backup, or bidirectional sync. Initially prefer additive backup/import with explicit deletion and conflict policies. An export disappearing or a source permission being revoked must not automatically erase the archived copy.
- Use platform-authorized access, user-selected files, supported exports, share actions, or supported APIs. Do not assume LifeDrive can read another app's private storage. Identify supported content and omissions for each integration before implementing it, including whether messages, attachments, edits, and deletions are available.
- Deduplicate retransmissions through scoped item/version identities and checksums. Content deduplication must preserve separate source records and attachment relationships, and must not grant another household user access to the content.
- Surface status and controls per device and per source: enabled/paused, last successful sync, pending items, permission required, and recoverable errors. Pausing one source should leave other sources running; revoking a device stops all of its sources.

The archive is not automatically a restorable backup of the originating social app. Restoration and bidirectional updates require explicit support from that app and a separately defined adapter contract. These are design requirements, not claims that Android sync or any social-app integration is implemented.

## State and failure handling

`state.json` is the protected local authorization journal, including monotonically advancing user revisions, revoked-device records, used nonces, and recovery-secret digests. `authorities/<user-id>/` holds Leither keys and certificates. `uploads.json` keeps device ownership of resource handles across identity-service restarts. The process takes an exclusive OS file lock, fsyncs atomic replacements, and stops serving mutations after a local persistence failure. Back up this protected directory together with the MiMeis; never copy it into an application or public release.

The identity MiMei mirrors each user's identity/device state. Authorization is taken from the current protected journal, not from a user-selected historical MiMei snapshot. A failed mirror does not restore revoked access. Device-manager/profile changes retry synchronization on later management operations. This is a single service with a global serialization lock, not a multi-process/high-throughput write coordinator.

An upload retains an opaque service ID; clients cannot supply a Leither handle, scratch MID, or target belonging to another device. Unfinished uploads expire after thirty minutes; the next upload admission cleans expired scratch objects. A restarted Leither may invalidate its old handles, in which case the transfer must restart. Revocation removes tickets and attempts scratch cleanup. Revocation acknowledgments follow prior serialized operations; subsequent requests cannot commit under that device.

Downloaded local copies cannot be recalled. iOS caches are scoped by user and drive, and browser household mode does not reuse legacy drive caches. A ticket lasts five minutes; a preview kept open longer may need reopening to obtain a new ticket. File transfer and media behavior against the installed runtime still require live validation.

## Fresh setup and recovery

Household setup creates a new empty personal drive and profile. Preserving previous uploaded files is not a requirement. The service does not read or adopt the legacy drive pointer, request a legacy owner passport, or copy old profiles, shares, or device identities. Existing files on the node are left untouched and are not attached to the new household. This does not change the preservation of data during upgrades of an already configured household.

On a paired legacy phone, **Settings → Set up users** accepts the new node invitation. Other devices enroll again using a new user invitation. Public share links, anonymous delivery, avatar uploads, and QR-login v1 remain refused by the household service until they have a scoped private-service adapter. The legacy installation path retains its existing behavior. The household browser uses QR approval by a mobile device manager; other native devices retain invitation-file approval.

Recovery is an operator-assisted task on the node when no existing device manager can enroll a replacement. The app no longer exports a recovery file or asks for a recovery secret. Existing recovery endpoints and formats remain for compatibility, but a dedicated local repair command is not added by this UI change. Any future repair command must explicitly identify the user, bind a fresh device key, preserve the existing personal-drive MID, and revoke lost device access.

## Validation status

On 2026-09-08, the user confirmed successful iPhone household pairing on MiniPC after the fixes below. This records completion of the reported setup flow, including its provisioning interruption; it is not acceptance of every recovery scenario or additional-device flow. MiniPC remains the deployment target until the user directs otherwise.

- Fixed the generated systemd unit's `WorkingDirectory` quoting and made setup verify service readiness before displaying the invitation.
- Replaced the incorrect assumption that anonymous `MMOpen` must fail. With private rights `0`, MiniPC returns a handle but denies both `MFGetData` and `MFReaddir` with `1101:Permission denied`, through loopback and public RPC. Setup reads back stored rights and verifies owner access to committed drive and identity data.
- Removed the application-asset `/mm/` HTTP status check from enrollment. A generic HTTP 500 does not establish MiMei read permissions; use the native MiMei operations instead.
- Made first-run drive initialization inspect `mmversions` before resolving `last`. The exact cause of the earlier slow `RunMApp` failure was not established; the service now identifies the failing operation and distinguishes recognized timeouts.
- Installed the corrected identity binary and published the MApp as MiMei version `170`, preserving the application MID. The interpreted app loaded successfully without restarting Leither. Loading a replaced identity binary requires restarting only `lifedrive-identity.service`.

The transport check also confirmed that public clients and the identity service's upstream calls use Hprose HTTP `/webapi/`. Only the MApp-to-identity-service connection uses the exported `lapi.InitStubByUrl` WebSocket helper. Public outbound HTTP methods `Proxyget` and `Proxypost` are listed by MiniPC; an anonymous `Proxyget` call was refused with `5006:Insufficient permissions Run as administrator`. See [the API distinction](../../docs/LEITHER_AND_MIMEI.md#94-browser-rpc-and-binary-arguments).

Multi-user file isolation, additional household device enrollment, revocation during upload/download, and comprehensive interrupted-enrollment recovery remain acceptance work. Go compilation and live compatibility diagnostics were performed; no automated test suite was run. iOS/Android automatic sync and social-app adapters remain future work.

The shared browser and interpreted app still use the same public application MID. The compiled identity service remains a system component: its updates require npm and an identity-service restart. Mobile application updates are installed separately.

## Browser QR pairing and responsive invitation sharing

The source now separates **Pair a browser** from **Pair another device**. The latter presents an attachment-backed system share sheet instead of a Boolean presentation flag with a separately loaded payload, avoiding an empty first presentation. Invitation creation displays progress and supports cancellation; it does not silently disable the screen while waiting for the node.

For browser pairing, `household_info` returns only the node ID, app ID, public transport key, and protocol capability. The browser generates an ephemeral Ed25519 key and a random request ID, then signs a ten-minute QR request bound to the node, application, key, expiry, and browser label. The native scanner checks the signature and compares the QR's node transport key with the phone's pinned key. After explicit approval, `devices.pair_browser` assigns that browser key to the approving user's personal drive; `devices.browser_status` requires the browser's signed proof to collect its binding. The service grants an eight-hour, revocable, non-manager browser device. Retries of the same approved request do not create another device. No phone key, user-authority key, or Leither author session is transferred.

The iOS resolver no longer contacts `gw.inoku.uk`, and discards old gateway cache entries. It reads Leither entry-page addresses, asks public HTTP `GetVar` for `ips`, and verifies direct candidates using `GetVar("", "hostid")`. It avoids loading the interpreted MApp merely to identify an address. Application refusals and cancellation no longer discard a working route. After a transport failure, the client first checks the node identity through the public API: a responsive node with a stalled MApp keeps its address and gets a distinct error; an unreachable node is resolved again. Browser signing/encryption continues to use libraries compatible with direct HTTP, without `crypto.subtle`.

These follow-up changes have passed iOS simulator compilation, Go builds, and the web production build. Interactive share-sheet and household QR acceptance are still required. During the reported failure, MiniPC's identity-service health replied while interpreted app health timed out locally; the underlying application delay was not resolved or attributed to gateway routing. The earlier successful iPhone enrollment remains the confirmed runtime result. Activating the new QR API requires the matching identity-service binary and MApp; installing the new iOS build is a separate step. No automated tests were run.

The initial MiniPC activation of this follow-up was not completed: the publishing helper stalled while resolving the application, before upload. The pending helper was stopped and the backed-up installed application and identity binary were restored; the running services were not restarted. This was the initial attempt only: the successful 0.7.21 deployment below supersedes it. The new QR API and browser UI are now live on MiniPC and remain absent from the immutable npm 0.7.20 baseline.

## People invited to this node

The app says **Invite another user** and **People on this node**. An invited person receives a separate identity and private drive regardless of where they live. Node-administrator approval and network reachability still apply; shared residency is not an authorization rule. Internal `household.*` operation names and saved fields remain compatible with existing installations. The app's recovery-export action, secret display/input, and associated Files exporter have been removed; device invitations continue to open the share sheet.

## 0.7.21 deployment follow-up

The subsequent deployment successfully published the MApp as version `172`; explicit-version health reports `0.7.21` and the served web assets match the build. The earlier publication stall did not recur. The updated iOS app is installed on the connected iPhone. MiniPC’s matching identity service restarted successfully; `household_info` reports `browser_pairing: 1`. The `last` response now reports `0.7.21` without a Leither restart, and the browser QR screen loads on the LAN. npm `0.7.21` is published as `latest`. The private synchronization token remains unconfigured; the documented fallback and public trusted-publishing workflow completed the release. See the session record for remaining interactive acceptance.

The user has confirmed the identity-service restart and will perform the interactive pairing/sharing checks. Results are pending; see the [user test handoff](../../docs/LIFEDRIVE_SESSION_2026-09-08.md#user-test-handoff) for the exact steps and expected outcomes.
