# LifeDrive household identity service

This compiled service implements mobile-led household enrollment and per-user storage authority. It runs beside Leither, outside the distributed MApp. The existing single-owner mode remains available when `lifeDrive.households.json` is absent.

## Implemented

- One-time node claims and household-member invitations, bound to an independently generated mobile key.
- Separate Leither authority, private drive File MiMei, and identity File MiMei per person.
- Signed, replay-protected device requests; no user-authority SID or Leither upload handle reaches a client.
- User identity invitation files, approval codes, device lists, renaming, management permission, and revocation.
- Temporary, per-tab browser keys with server-enforced eight-hour expiry; persistent native keys in iOS Keychain.
- Device-scoped uploads and expiring download tickets, checked again after every bounded file chunk.
- Per-drive staging reconstructed from committed state, serialized mutations, and no fallback to a new empty drive when an existing drive cannot be read.
- Encrypted per-user recovery export and mobile recovery that revokes previous devices and consumes the recovery secret.
- Fresh household setup with an empty personal drive; no legacy-file migration or old owner credential is required.

## Node discovery and setup

The default transport follows `docs/LIFEDRIVE_REACHING_A_NODE.md`: the browser opens `http://drive.inoku.uk/?n=<node-id>` and the phone resolves the node through `NodeEndpoint`, preferring LAN addresses. The identity service listens only on `127.0.0.1:4811`. Public clients call the fixed `household_request` MApp entry through the node's existing Leither endpoint. No additional public port, household DNS name, certificate, or Tailscale membership is needed.

The invitation carries an X25519 node public key. Every request uses a fresh ephemeral key, HKDF-SHA256 and AES-256-GCM; request and response keys are distinct and bound to the node ID and both public keys. The encrypted payload contains the existing Ed25519 device proof and nonce. Native users pin the key from their invitation. Addresses may change without changing this identity. Never put `transport.key` in the MApp or a public archive.

The HTTP web client retains the trust limitations described in the reaching-a-node document: active replacement of the delivered JavaScript is not prevented by an encrypted API. Browser download tickets currently stream through HTTP; do not describe those downloads as encrypted transport. Native media uses authenticated encrypted bounded reads through the existing cache/resource loader, including range requests, instead of an expiring bearer URL.

Direct mode depends on native Leither MiMei rights. It requires creation policy `0`, rejects anonymous `MMOpen`, and checks the raw `/mm` routes for the new drive and committed identity before activating enrollment. An unavailable or ambiguous raw-route result stops activation. This does not claim encryption at rest or protection against the node administrator or a separately configured raw CID/file export. Existing optional TLS mode retains its explicit upstream-isolation requirement.

After this candidate is released, the setup command is:

```bash
npx --yes @inoku/lifedrive@<matching-version> --upgrade --household
```

The helper discovers the running node's ID and local port, preserves the published app MID, creates private configuration under `<Leither root>/.lifedrive-household/`, and prints a ten-minute setup invitation. On Linux it installs and starts **only** `lifedrive-identity.service` through sudo, under the invoking account. It never restarts Leither. On macOS it prints the foreground start command. The configuration and binary can also be run manually.

On iPhone, open **Settings → Set up household users**, paste the invitation and enter the names. Claiming creates an empty personal drive. Existing legacy files are not imported. **My devices → Add my device** exports a binding invitation for another native device or browser; approve the matching code on the existing manager. The ordinary browser URL detects household mode through node health after setup.

If the initial invitation expires before pairing, stop only the identity service and rerun setup. A reserved or completed user claim cannot be reset by issuing another invitation: resume the original claim instead. An ordinary npm upgrade preserves configured users; restart only the identity service when its binary changes.

The MApp advertises `household_transport=1` as well as the existing household protocol. Setup refuses an older app and attempts synchronization once. Publishing the same app MID remains the application update mechanism.

## Future iOS photo and file sync

Sync belongs to the persistent native device identity, never the temporary browser credential. Scope its queue/checkpoints to `(node_id, user_id, drive_mid, device_id)` so changing accounts cannot upload to the previous person's drive. Native credentials have no browser-style expiry; revocation remains effective on every request. Household Keychain items use `AfterFirstUnlockThisDeviceOnly` so future background sync can sign while the phone is locked after its first unlock following a reboot; they do not migrate through an iCloud Keychain backup.

The existing opaque upload records survive identity-service restarts. `upload_status` returns the owning device's acknowledged offset, size and expiry without exposing Leither handles. Successful chunks renew the thirty-minute inactivity window. A client that loses a response should query status before deciding which chunk to resend. The current foreground uploader still aborts on failure: the persistent background queue and resume behavior are future iOS work.

Before implementing automatic sync, add stable source identifiers (Photos asset/resource IDs or file-provider IDs), idempotent begin/commit reconciliation, source modification versions, conflict policy, and a paginated change cursor. An upload record alone cannot reconcile a successful commit whose reply was lost. Preserve originals and Live Photo components explicitly; deletion propagation must be an explicit sync policy. iOS background scheduling and file-access permissions remain client concerns. No sync engine is implemented in this change.

## State and failure handling

`state.json` is the protected local authorization journal, including monotonically advancing user revisions, revoked-device records, used nonces, and recovery-secret digests. `authorities/<user-id>/` holds Leither keys and certificates. `uploads.json` keeps device ownership of resource handles across identity-service restarts. The process takes an exclusive OS file lock, fsyncs atomic replacements, and stops serving mutations after a local persistence failure. Back up this protected directory together with the MiMeis; never copy it into an application or public release.

The identity MiMei mirrors each user's identity/device state. Authorization is taken from the current protected journal, not from a user-selected historical MiMei snapshot. A failed mirror does not restore revoked access. Device-manager/profile changes retry synchronization on later management operations. This is a single service with a global serialization lock, not a multi-process/high-throughput write coordinator.

An upload retains an opaque service ID; clients cannot supply a Leither handle, scratch MID, or target belonging to another device. Unfinished uploads expire after thirty minutes; the next upload admission cleans expired scratch objects. A restarted Leither may invalidate its old handles, in which case the transfer must restart. Revocation removes tickets and attempts scratch cleanup. Revocation acknowledgments follow prior serialized operations; subsequent requests cannot commit under that device.

Downloaded local copies cannot be recalled. iOS caches are scoped by user and drive, and browser household mode does not reuse legacy drive caches. A ticket lasts five minutes; a preview kept open longer may need reopening to obtain a new ticket. File transfer and media behavior against the installed runtime still require live validation.

## Fresh setup and recovery

Household setup creates a new empty personal drive and profile. Preserving previous uploaded files is not a requirement. The service does not read or adopt the legacy drive pointer, request a legacy owner passport, or copy old profiles, shares, or device identities. Existing files on the node are left untouched and are not attached to the new household. This does not change the preservation of data during upgrades of an already configured household.

On a paired legacy phone, Settings → Set up household users accepts the new node invitation. Other devices enroll again using a new user invitation. Public share links, anonymous delivery, avatar uploads, and QR-login v1 remain refused by the household service until they have a scoped private-service adapter. The legacy installation path retains its existing behavior. The new browser uses invitation-file approval.

Use My devices → Export recovery backup to save the encrypted file and its separately displayed recovery secret. A new export replaces the previous secret. Importing that recovery file in mobile with its secret creates a new mobile credential and revokes existing devices. Recovery restores access on the current node from its latest protected journal; it never imports an old device list. Loss of the entire node requires an operator restore of the protected service directory and MiMei data. An authority-key compromise requires a separately planned key/drive migration.

## Validation status

The source is implemented for static compilation and review. No live Leither capability check, node data change, or automated test suite was run during implementation. Before release, explicitly authorize the runtime acceptance checks listed in `docs/LIFEDRIVE_HOUSEHOLD_USERS.md`, especially private rights, multi-user file isolation, revocation during upload/download, interrupted enrollment, and fresh setup. Do not describe a successful compiler build as proof of those runtime properties.

The shared browser and interpreted app still use the same public application MID. The compiled identity service remains a system component: its updates require npm and an identity-service restart. Mobile application updates are installed separately.
