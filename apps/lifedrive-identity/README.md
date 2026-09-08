# LifeDrive household identity service

This compiled service implements mobile-led household enrollment and per-user storage authority. It runs beside Leither, outside the distributed MApp. The existing single-owner mode remains available when `lifeDrive.households.json` is absent.

## Implemented

- One-time node claims and household-member invitations, bound to an independently generated mobile key.
- Separate Leither authority, private drive File MiMei, and identity File MiMei per person.
- Signed, replay-protected device requests; no user-authority SID or Leither upload handle reaches a client.
- User identity invitation files, approval codes, device lists, renaming, management permission, and revocation.
- Independent browser credentials stored as non-extractable keys in IndexedDB; native keys in iOS Keychain.
- Device-scoped uploads and expiring download tickets, checked again after every bounded file chunk.
- Per-drive staging reconstructed from committed state, serialized mutations, and no fallback to a new empty drive when an existing drive cannot be read.
- Encrypted per-user recovery export and mobile recovery that revokes previous devices and consumes the recovery secret.
- Fresh household setup with an empty personal drive; no legacy-file migration or old owner credential is required.

## Deployment boundary

Do not expose Leither's raw RPC, `/entry`, `/mm`, IPFS, or node administration routes to household clients. Restrict those listeners/routes using the deployment's network policy so clients can reach only this service. Setting `isolated_upstream` acknowledges an established boundary; the service cannot prove the absence of an external reverse proxy or firewall bypass. It refuses startup unless this value is true and the configured upstream is loopback HTTP.

TLS is mandatory. iOS pins the leaf certificate fingerprint from the setup invitation; the browser uses the normal browser-trusted HTTPS certificate. Certificate changes require a new authenticated connection binding; there is no silent unpinned fallback. Use a stable certificate lifecycle and plan re-pairing before replacing a pin. The service serves only the allowlisted built web files, not a general-purpose Leither proxy.

`private_right` is a Leither creation policy, not a recipient grant. The example uses `0`; the exact suitable mask must be established for the installed runtime. Enrollment refuses activation if an anonymous `MMOpen` succeeds. This check alone does not establish confidentiality on raw content endpoints; upstream isolation is still required. The service also requires `household_protocol=1` from the matching LifeDrive MApp. It will try synchronizing the configured application when that contract is unavailable, then stop if it remains unavailable.

The operating-system/node administrator remains trusted with locally stored plaintext and per-user authority keys. This service does not provide end-to-end encryption against the node operator.

## Build and install

Build locally with `go build -o /private/tmp/lifedrive-identity .`. Release packaging builds separate Linux and macOS arm64/amd64 binaries under the archive's `identity/` directory. These binaries never go inside the published `lifeDrive/` MApp.

1. Install the matching LifeDrive application, establish the restricted upstream boundary, and obtain a TLS certificate trusted by the browsers that will use the node.
2. Copy `config.example.json` to a private configuration path. Set the actual node/application IDs, Leither directory, state directory, web bundle directory, listener, HTTPS origin, certificate paths, and verified private-right policy. Keep the state directory outside any publicly served tree; run as the Leither service's unprivileged account with a `0077` umask.
3. Install the distribution with `lifedrive-install.sh --household-config /absolute/path/identity.json`, or run the packaged `identity/install.sh` with that configuration path. This creates the one-time setup block. It does not restart Leither.
4. Start the selected platform binary with `-config /absolute/path/identity.json`. The included systemd unit is a template: set its binary architecture, account, and paths before enabling it. The installer prints the exact foreground command; it does not silently install a machine-wide service or change a firewall.
5. Paste the block into LifeDrive mobile. Setup expires after ten minutes. If the node has no users or reserved claim, `-issue-setup` creates a replacement invitation while the service is stopped. Interrupted claims resume with the original phone's persisted key and invitation.
6. Open the configured HTTPS origin for the browser client. The service selects household mode automatically. On mobile, use Settings → My devices → Add my device, import the exported file in the browser, and approve its displayed code on the phone. New browsers can access their files; an existing manager can promote them to device management.

The ordinary app installation/upgrade path does not automatically switch existing nodes into household mode. Once household routes exist, the installer preserves household state and avoids regenerating a legacy owner identity. Upgrading the service binary requires restarting **only the identity service** through its manager; active file tickets expire and clients request new ones.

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

The browser bundle is read from the configured public application MID at `last` through the private Leither connection. Publishing that MID updates the browser and interpreted application through Leither. The compiled identity service remains a system component: changes to it require an npm upgrade and an identity-service restart. Mobile application updates are installed separately.
