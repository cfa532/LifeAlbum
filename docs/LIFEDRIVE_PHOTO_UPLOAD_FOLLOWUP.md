# Photo-change uploads: rollout after Apple approval

The user reported App Store approval/distribution of LePan on 2026-09-25 and
asked to resume auto-backup configuration. This supersedes the September 22
deferral. The approved app excluded the Photos extension, so server setup alone
cannot enable photo-change launches in that installed version: a new signed
app update is required. Build 42 is now installed on cPhone, and a real iOS
background upload to MiniPC was observed on September 26. The App Store
distribution has not been updated.

## Implemented in source

- The main app embeds `LifeDrivePhotos` and shares its separate Photos Keychain
  group. iOS 26.5+, Full Access, enabled photo sync and a successful authenticated
  HTTPS readiness request are still required before registration.
- Each phone obtains its destination from its own paired node's authenticated
  RPC. No common upload origin is hardcoded. Persisted jobs/configuration are
  bound to account/device scope, node, backup root, generation and consent epoch.
- A new app process re-discovers the endpoint. Long-lived controllers recheck
  when services refresh after an hour. A transient failure preserves matching
  existing jobs; configuration changes require a successful readiness check.
- The extension returns `.processing` while uploads are outstanding so it can
  receive completion callbacks without waiting for another photo to be taken.
- The node has a validated `-configure-photo-upload` command that preserves
  existing private configuration, verifies the hostname/certificate/key, and
  saves only the four optional Photos settings. A Photos listener startup
  failure no longer stops ordinary identity/Files/encrypted backup service.
- Certificate renewal is picked up on new TLS handshakes without restarting
  the identity service. ACME issuance/renewal itself remains operator-managed.
- The existing `https://lepan.org` website is PhotoKit's connectivity probe only.
  HTTPS HEAD returned 200 on September 25. No originals, upload permits or
  device proofs go to that probe. Actual uploads use the paired node's origin.
- Older iOS, Limited Access and nodes without HTTPS retain ordinary backup,
  scheduled checks, encrypted background transfers and optional reminders.

## First live node and remaining work

The user accepted `<node-id>.nodes.lepan.org` for internal use. Use a lowercase,
unpadded base32 encoding of the exact 27-character node ID for the label: native
IDs are case-sensitive and may contain underscores, so simple lowercasing is
unsafe. The node command `-photo-upload-hostname -config <path>` derives this
address without changing configuration; `-configure-photo-upload auto` uses it
once the matching DNS and certificate exist. This is deterministic address
selection, not yet automatic DNS registration or ACME issuance.

The user signed into Cloudflare. Its lepan.org zone was active with no DNS
records; the first DNS-only A record is now saved and verified in the dashboard:
`gvkfmtlzizvs2rdtkvedq3s7izsumojsg5huk322knna.nodes.lepan.org` points to MiniPC.
The domain root/deep-link records were not changed.

MiniPC's administrator activation completed on September 26. The updated
identity binary is installed, its dedicated TLS listener is bound to
`127.0.0.1:8443`, and nginx has an exact-host route on `192.168.5.4:443`.
Let's Encrypt issued the matching certificate, expiring December 24, 2026;
Certbot's renewal timer and certificate-copy hook are installed. Leither was
not restarted. The existing identity service and nginx remain active.

The public HTTPS route was independently verified on September 26 after the
operator completed the corrected repair. An unsigned request from outside the
node returns the expected 405, with normal certificate and hostname verification.
The direct backend also returns 405. nginx's upstream verification depth is now
4 for the issued cross-signed chain; certificate verification remains enabled.
nginx and identity are active, and the certificate-renewal timer is enabled.

The first repair had checked immediately after reload, reached an old nginx
worker and rolled back too soon. The corrected repair retries for readiness.
The reusable setup source also checks the complete frontend-to-backend route
with bounded retries rather than checking only the direct backend.

The reusable setup helper also handles the long hostname's nginx hash bucket
and scopes Certbot installation to signed distribution sources when available,
so the unrelated broken Ookla repository does not block setup. Certbot 2.9.0
and six dependencies were installed without upgrading/removing existing packages
or changing system repository configuration. Staged helper checksums match the
local source. Operator backups remain in the node's private setup directories.

A development-signed Release build 42 with the Photos extension has compiled and
passed code-signature verification and was installed on cPhone on September 26.
The device installer reported success for `uk.inoku.lifedrive`. It has not been
submitted to App Store. The paired cPhone reports iOS 26.6.2, meeting the
extension's 26.5 minimum. The build used `CURRENT_PROJECT_VERSION=42` at build
time; the project's default build number remains 41.

The existing Inoku registry only reserves web aliases; it does not verify
ownership of a node for DNS/certificate issuance. Before opening automated
registration, implement ownership proof, replay and abuse protection, per-node
DNS/challenge scope and certificate renewal. Never ship the zone-wide Cloudflare
credential to household nodes.

## Observed background upload — September 26, 2026

The user's 08:51 screenshot of Auto sync showed “照片变化备份已启用”
(photo-change backup enabled), Wi-Fi only enabled and reminders off. This status
is shown beneath the Wi-Fi switch, below the Photos and iOS Files sections.
It is set only after authenticated node readiness and PhotoKit registration
succeed.

After the user took a new photo, read-only inspection of MiniPC's nginx access
log found the following sequence. Times are Asia/Taipei (UTC+08:00):

| Time | Observed request | Result |
| --- | --- | --- |
| 08:58:59 | Containing app `LifeDrive/42` → photo control | HTTP 200 |
| 08:59:17 | Photos extension `LifeDrivePhotos/42` → photo control | HTTP 200 |
| 08:59:24 | iOS `assetsd` → photo upload | HTTP 201 |
| 08:59:25 | Photos extension `LifeDrivePhotos/42` → photo control | HTTP 200 |

This establishes that the installed extension and iOS system uploader completed
a photo-resource upload through MiniPC's HTTPS route. It also demonstrates that
the separate `lepan.org` connectivity probe and per-node upload destination work
on this device. The follow-up control request succeeded; the access log alone
does not identify its operation or prove PhotoKit removed the completed job.

The exact asset was not matched against the user's new photo, and the capture
time and containing-app termination state were not independently measured.
Do not turn this single observation into an immediate-wakeup guarantee or a
maximum scheduling delay. Apple schedules work according to network, power and
device activity. Opening LePan and using Sync now remains the manual option.

## Owner-managed domains — source update

The setup helper now accepts `--domain photos.example.com`, discovers an
installed Linux identity service and its nginx IPv4 bind, and provisions that
owner's HTTPS certificate and renewal. It accepts DNS managed by any provider;
no `lepan.org` record or DNS API credential is needed. The old managed-hostname
command remains available. Domain changes retain the old route during issuance
and use separate certificate directories with rollback of the renewal hook.
See the [owner guide](LIFEDRIVE_OWN_DOMAIN_PHOTO_BACKUP.md).

This additional setup path was statically checked, not activated on MiniPC or
validated against another live domain. It is not yet published in npm. MiniPC's
working hostname and cPhone's installed app were not changed for this update.

## Remaining rollout work

1. Publish a signed App Store update containing the Photos extension. Only
   cPhone has received the development-signed 0.7.25 (42) build.
2. With explicit permission for device tests, verify repeated new-photo uploads
   while the app is closed, PhotoKit job acknowledgement, Wi-Fi policy, Live
   Photos, retries, permission changes, stop/sign-out/reset and node/account
   isolation. One successful upload does not establish long-term reliability.
3. General rollout still needs managed per-node DNS/ACME enrollment and a TLS
   pass-through tunnel for restrictive NAT, or an owner-managed HTTPS endpoint.
   Enrollment must be lazy: node installation creates no Cloudflare record. A
   future service may provision a hostname only after an iPhone is paired and
   its user explicitly requests photo sync. PhotoKit background upload remains
   disabled until the paired node confirms HTTPS readiness. PhotoKit sends
   original bytes; a TLS-terminating intermediary can read them.
4. Full-body uploads are implemented; IETF resumability is not. A failed large
   video may need retransmission. The ordinary encrypted chunk path is resumable.

## Validation

The iPhone Release build with the Photos extension, native identity Go build,
and Linux/amd64 cross-build passed. Packaging inspection confirmed the Share and
Files extensions remain present and `Extensions/LifeDrivePhotos.appex` is embedded
with the expected connectivity probe and Keychain group. Plist/localization
syntax, shell syntax and Git diff checks passed. Existing FilesView/AppIntents
warnings remain. No automated tests were run. The user operated the installed
app and took a photo; subsequent read-only server inspection recorded the
successful background upload above. Public TLS, authenticated readiness and one
real system-managed upload are confirmed; the broader device scenarios remain
unverified.

## References

- [Apple: uploading asset resources in the background](https://developer.apple.com/documentation/photokit/uploading-asset-resources-in-the-background)
- [YAIIU connectivity requirement](https://github.com/FawenYo/YAIIU)
- [Developer report about differing destination URLs](https://github.com/immich-app/immich/discussions/23245)
- [Existing direct node discovery](LIFEDRIVE_REACHING_A_NODE.md)
