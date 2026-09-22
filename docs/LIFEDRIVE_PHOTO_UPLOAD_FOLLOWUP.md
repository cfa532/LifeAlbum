# Photo-change uploads: follow up after Apple approval

Decision recorded 2026-09-22: the user wants the app approved by Apple before
continuing work on general photo-change uploads and node connectivity. Keep
this work deferred; this note is not authorization to deploy it or change DNS.

## Current release boundary

- `LifeDrivePhotos` and the optional native Photos upload listener are saved
  prototypes. The extension is **not a dependency of, or embedded in, the normal
  LifeDrive app target**. Its independent Xcode target remains available.
- `PhotoBackupController.isAvailable` is `false`. Its configuration, shared
  receipt reads/writes, node calls and Photos-specific status UI are inactive.
- The main app does not request the prototype's Photos Keychain access group.
- Normal opt-in Photos/Files backup, user-started continued processing,
  scheduled backup checks, encrypted background URLSession transfers and
  optional local reminders remain available. None needs lepan.org routing.
- Existing node configuration is unchanged. The optional listener does not
  open a port without its four explicit configuration fields.
- No DNS, certificate, installed app, running node or App Store submission was
  changed as part of saving this work. No release/version bump was requested.

## Required architecture

The general product model is **each user owns their own node**. Each phone must
upload to its paired owner's node. Do not direct all users' originals to one
shared LePan node, and do not require each user to edit the lepan.org DNS record.

`lepan.org` is registered at Cloudflare and is intended for deep links. The
prototype mistakenly uses it as a fixed upload destination. Its hardcoded
`PhotoBackupStore.origin`, controller equality check, and server setup example
must be replaced before the extension is enabled for general use.

After Apple approval:

1. Verify PhotoKit's `BackgroundUploadURLBase` behavior on supported physical
   iPhones. Apple calls it network-access validation; the YAIIU author reports
   that it can be a fixed connectivity address while actual upload jobs use
   user-selected servers. Treat that as implementation evidence, not an Apple
   guarantee. Do not assume wildcard domains or redirects are supported.
2. Obtain the node's upload destination through the existing authenticated
   pairing/discovery connection. Bind persisted jobs, credentials, receipts
   and retries to that node, account, device and content generation.
3. Design automatic trusted HTTPS provisioning and renewal. Possible choices
   include an owner-supplied domain or managed per-node subdomains. No DNS or
   certificate infrastructure has been implemented for this yet.
4. Resolve reachability for dynamic addresses, LAN operation and restrictive
   NAT. Any proposed tunnel should preserve TLS to the owner's node. PhotoKit
   uploads original resource bodies: the current encrypted RPC envelope cannot
   simply be substituted, and a TLS-terminating intermediary can read originals.
5. Verify job completion/acknowledgement scheduling, expiration and retry,
   duplicate suppression, Wi-Fi policy, Live Photos, large-video interruption,
   permission changes, sign-out, Stop sync, resets and account isolation. The
   current receiver supports full-body uploads; IETF resumability is unfinished.
6. Re-enable deliberately: restore the main target's Photos dependency and
   `Embed Foundation Extensions` phase; restore the Photos Keychain access
   group and `LifeDrivePhotosKeychainGroup` Info.plist entry; provision/sign the
   extension; enable the controller gate only after node wiring is ready.

Device execution and regression tests require a separate explicit user request
under this repository's workflow. Compile success does not establish PhotoKit
scheduling reliability, production routing, or Apple acceptance.

## References

Validation when saving this decision: a clean Release build for the iPhone
target (`CODE_SIGNING_ALLOWED=NO`) and the native identity-service Go build
passed. Inspection of the resulting app confirmed only the existing Share and
Files extensions were embedded, with no Photos Keychain configuration. Plist,
localization and Git diff checks passed. No tests, device installation or runtime
verification were performed; these checks are not a no-regressions guarantee.

- [Apple: uploading asset resources in the background](https://developer.apple.com/documentation/photokit/uploading-asset-resources-in-the-background)
- [YAIIU implementation and connectivity requirement](https://github.com/FawenYo/YAIIU)
- [Developer's report about differing destination URLs](https://github.com/immich-app/immich/discussions/23245)
- [Existing direct node discovery](LIFEDRIVE_REACHING_A_NODE.md)
