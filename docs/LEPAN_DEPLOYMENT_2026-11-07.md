# LePan 0.7.89 deployment — November 7, 2026

This record covers the shared-drive media performance release: installer
publication, shared-app activation, and the verified minipc/gen8 upgrades.
The repeatable steps are the [npm release runbook](LIFEDRIVE_NPM_INSTALLER_RELEASE.md)
and the [node deployment procedure](LEPAN_AFTER_RELEASE_RUNBOOK.md#1-upgrading-nodes).

## Release and source

- Source commit: `a8e5f7582db32f0ecb33123d82aab145f6c75ecc` on `wechat-ingester`,
  fast-forwarded onto `main`; both branches identical at release.
- Annotated source tag: `lifedrive-v0.7.89`, pushed after the release commit
  reached `main`.
- Version choice: tag `lifedrive-v0.7.88` already existed from a web-only
  publication whose workflow was cancelled (npm never published 0.7.88), so
  this release is 0.7.89 per the "not on npm and not a source tag" rule.
- Private build/publish workflow run 42366955279: success.
- Public trusted npm workflow run 42367517803: success.
- Public release: final, neither draft nor prerelease, exactly the six
  expected assets.
- npm: `@inoku/lepan@0.7.89`; `latest` points to 0.7.89; integrity
  `sha512-G46x2XH2fbzifi8zD+U+7fbLtkJk+TrQHIIJUPsgabzhEHFd/qmOw+t+km10TaVZojrusOFB6I79PaoyO5w3Lw==`.
  The version appeared on the registry a few minutes after the workflow
  succeeded; propagation lag is normal, not a publish failure.
- Release identity binary SHA-256 (linux-amd64, from the audited archive):
  `a2a02d7af65e7d3f3daaa04b424bfb364a2b31fdfb176643b485bcb8658e02c8`.

## What the release contains

All of it developed and live-validated on gen8 during November 7 through
several direct binary hotfixes, then folded into this release:

- **Pooled SMB sessions** (`apps/lifedrive-identity/network_smb_pool.go`): shared-drive
  reads, browses and cover jobs share up to six mounted sessions per drive with
  idle preference, instead of dialing and signing in per request. Removal evicts
  the drive's sessions; idle sessions close after two minutes; a failed reused
  session is retried once on a fresh connection.
- **Cover lanes and pacing**: three queues drained in order — the screen a
  client named (web pages carry a `page_id`; a changed page drops the previous
  page's unfinished covers), the viewport or page ahead (`warm=1`, never
  dropped), and the server's folder-listing warm behind both. Two workers draw
  the lanes with one cover starting every 500 ms. Pending screen covers
  re-ask after one second, so RAW folders fill as a steady stream.
- **Foreground yield**: any foreground SMB operation holds covers for one
  second; a read of file bytes holds them for three, so a fullscreen original's
  chunk sequence is never queued behind cover generation.
- **Read-request state coalescing**: read-only household requests persist
  nonce consumption at most once per five seconds instead of fsyncing ahead of
  every chunk.
- **Clients**: iOS and Android warm one viewport ahead in the scroll direction
  (photos only) with the batch cap raised to 128; the web warms the next page,
  scrolls the list to its heading on page changes, and retries pending covers
  after one second. All three clients dropped the old three-second pending
  re-ask floor.

Measured on gen8: one cover worker ran RAW jobs in ~1.1 s, four in ~2.8 s
each and six in ~4.5 s each while fullscreen reads slowed alongside — the
share serializes reads, so two workers with pacing is the deliberate
ceiling (~1–1.5 covers/second on this NAS).

## Node upgrades

- **minipc** (publishing node): shared app published from the checksum-verified
  release bundle (`Backup ok ver: 452`, `MiMeiPublish ok`); the pinned
  installer then reported `LePan 0.7.89 is active` and provided version 454.
  `:last` and `:454/lifedrive-release.json` both serve 0.7.89 on loopback
  8088. Identity service restarted by the installer; running executable
  compares equal to the release binary.
- **gen8**: the installer needs `PATH=$HOME/.nvm/versions/node/v26.12.1/bin:$PATH`
  under non-interactive SSH (the runbook's generic nvm note; the installed
  version is recorded here). The installer replaced local files and asked for
  a manual identity restart because a same-day direct hotfix binary was still
  running; after restarting only `lifedrive-identity`, the running executable
  matches the release binary, health answers `ReyCUFHHZmk0N5w_wxUeEuoY5Xr`
  and the interpreter health entry is OK on loopback 8002. Leither was never
  restarted on either node. Same-day rollback binaries (`.before-*`) remain
  beside the installed binary for recovery.
- **AV1**: shared app syncs automatically; its native identity service was
  not upgraded and remains one release behind until someone runs the pinned
  installer there.

## Devices and channels not covered

- cPhone runs the new iOS code as a development-signed build (same-day Xcode
  install); no TestFlight or App Store submission was made.
- Mate30 runs the Android `direct` flavor APK (versionCode 36, debug
  certificate `94d9a7dc…268901`) installed over USB. The in-app update
  channel was **not** published: `lifeDrive.android-update.apk` and the
  manifest's `androidUpdate` fields still describe the previous package, and
  `versionCode` was not raised. Publishing the in-app update and any store
  submission remain separate, explicitly requested actions.
- The hosted Inoku demo was not republished.

## Verification evidence

- npm `latest` = 0.7.89 with non-empty integrity; public release final with
  six assets; annotated tag present on the remote; working tree clean at
  `a8e5f75` with `origin/main` identical.
- Both upgraded nodes: `systemctl is-active lifedrive-identity` = active, zero
  automatic restarts, `/proc/<pid>/exe` equal to the installed release binary,
  loopback `/health` answering the node's own identity, interpreter health
  entry OK, and node IDs unchanged by the upgrade.
