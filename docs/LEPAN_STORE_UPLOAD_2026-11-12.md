# LePan store submissions, direct APK and installer — November 12, 2026

The phone apps were built from `658d64a` (system file sharing beside share links,
chat media refinements, the iOS chat-list Keychain stall fix, and the version
numbers below). The npm installer, shared app and web client were released from
`8d4f8a1` as LifeDrive **0.7.91**. Release notes are a single owner-directed line
everywhere: `UI bugs fixed.` / `修复了界面问题。` / `修正了介面問題。` /
`UIの不具合を修正しました。` — no feature detail. Owner-approved notes file:
`/private/tmp/LePan-store-notes-2026-11-12.txt` (temporary).

## Apple 0.7.32 (124)

Submitted by the owner on November 12 through App Store Connect in Chrome; the
submission ID was not recorded. 0.7.31 (123) had been approved first, so no
submission was cancelled and no queue position was lost.

- The build was uploaded with `xcodebuild -exportArchive`
  (`method=app-store-connect`, `destination=upload`, team `96LBXG78A7`).
  **The upload carried no dSYMs** — see the rsync diagnosis below.
- All four targets read 0.7.32 (124); the archive is
  `/private/tmp/LePan-store-0.7.32-124.xcarchive`.
- `ITSAppUsesNonExemptEncryption = false` is unchanged; no compliance prompt was
  reported.
- What's New was entered in English, Simplified Chinese, Traditional Chinese and
  Japanese as the one-line note above.
- The review attachment `LePan-App-Review-Access.zip` was rebuilt from AV1's
  `/root/lepan-review/LePan-Store-Review.identity.json` (reached through minipc;
  identity SHA-256 verified equal to the server copy) plus
  `docs/LEPAN_APP_REVIEW_INSTRUCTIONS.txt`, staged at `/private/tmp` for the
  owner to attach, and deleted afterwards.

### The missing-dSYM incident and its fix

The first export with `uploadSymbols=true` failed at
`IDEDistributionCreateIPAStep` with `exportArchive Copy failed`. The pipeline
log shows Xcode running `/usr/bin/rsync '-8aPhhE' … --link-dest …` and rsync
answering `on remote machine: --extended-attributes: unknown option …
[server=3.5.1]`. Cause: `/usr/bin/rsync` is Apple's openrsync, and openrsync
spawns its server subprocess by resolving `rsync` through `PATH`. Under a
Homebrew-first PATH the server is Homebrew's real rsync, which does not know
Apple's `--extended-attributes` extension. Reproduced standalone both ways.

Build 124 was therefore uploaded with `uploadSymbols=false` to make the release
window. The validated fix — confirmed by a clean local export
(`destination=export`, `uploadSymbols=true`) — is to run the export under a
system-first PATH:

```bash
PATH=/usr/bin:/bin:/usr/sbin:/sbin xcodebuild -exportArchive …
```

The runbook's Apple section now carries this requirement. A processed build
cannot be re-uploaded, so 0.7.32's crash reports will stay unsymbolicated; every
later iOS build uploads symbols normally.

## Google Play 0.1.36 (39)

Submitted by the owner on November 12 (release created and sent for review from
Chrome). Publishing overview and submission ID were not recorded here.

- Owner-signed bundle: `/private/tmp/LePan-0.1.36-39.aab`, 17,962,926 bytes,
  built from the same unsigned bundle staged at
  `/private/tmp/LePan-0.1.36-39-unsigned.aab` (SHA-256
  `4c919b41ef531dd46b9667441e7aa069d4ee1977f4c9d3c846ce47d0d2d6cc0b`).
- Upload certificate verified before upload: Fireshare / Thomas Hugo, SHA-256
  `42:B9:90:AF:10:57:F6:2B:14:02:F2:14:BC:C1:F8:87:57:64:FA:AC:9C:8A:15:D2:B7:16:02:77:6B:F2:37:39`,
  identical to the live bundle's.
- Release notes are the one-line note in en-US, zh-CN, zh-HK, zh-TW and ja.

### The two edge-to-edge advisories, investigated

Play recommended two user-experience actions for the artifact:
"Edge-to-edge may not display for all users" and "Your app uses deprecated APIs
or parameters for edge-to-edge". Investigation result:

- The app's own code calls none of the deprecated APIs, and the theme XML sets
  no bar colours. `MainActivity` calls `enableEdgeToEdge()` before `setContent`,
  and screens apply insets correctly.
- The three deprecated references in the dex (`setStatusBarColor`,
  `setNavigationBarColor`, `setSystemUiVisibility`) all come from
  `androidx.activity`'s `enableEdgeToEdge()` API-level ladder
  (`EdgeToEdgeApi29/35` survived R8), which must call them to colour the system
  bars on Android 10–14 (`minSdk 29`).
- `activity-compose` is already the latest stable (1.13.0), and the just
  published `1.14.0-alpha03` still contains the same calls. No upgrade removes
  them; the only exits are dropping Android 10–14 support or hand-writing the
  identical calls.
- Decision (owner): keep the submission. The advisories are non-blocking, like
  the long-standing missing-native-debug-symbols advisory.

## Direct Android 0.1.36 (39)

Published and verified through the updater and the website download.

- APK: `/private/tmp/LePan-direct-0.1.36-39.apk`, **27,696,161 bytes**,
  SHA-256 `2561ce788da403ba40ce82964b039cf17af1582693270fb238963fe176ba5755`,
  signed with the existing direct certificate
  `94d9a7dc084458ea04e79411820ae61a80cb9143ff1c6b8f59075324c9268901`.
- CID: `QmUCcN3aL8A3bNmKP9rpVFBdetQ24qBswABsSQGwSTNmZB`.
  Package MiMei: `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- minipc (root `/mnt/tweet/tweet`, node verified): previous APK kept as
  `lifeDrive.android-update-before-39-20261109.apk` naming scheme
  (`…-before-39-20261112.apk`), manifest backup under `deploy-backups/`,
  `android_update_publish` returned `published: true` after 80.6 s, and
  `mimei provide` advertised the package.
- `android_update_info` on minipc and `drive.lepan.org` reports 39 / 0.1.36 with
  the matching size and checksum; the provider list includes the public
  `125.229.161.122:8088`; bytes served from `/mm/JddQDJa…` verified identical to
  the signed APK on the node. Publisher log shredded.
- The `lepan-android` GitHub release asset and `https://lepan.org/download/LePan.apk`
  serve the same size; the source manifest and server README carry the same
  metadata.

## LifeDrive 0.7.91 (npm installer, shared app, web)

Released from `8d4f8a1` (tag `lifedrive-v0.7.91`) carrying the new web zoomable
image viewer, settings/trash/thumbnail refinements, `storage_entries.go`
changes, and the 0.1.36 (39) Android update metadata. No backend import changed,
so no interpreter staging was required.

- Go build and `build:vue` passed; the release commit was pushed to `main` and
  the annotated tag pushed; the private workflow completed successfully and the
  public `publish-npm.yml` completed with a signed provenance statement.
- npm: `@inoku/lepan@0.7.91` live, `dist-tags.latest` = 0.7.91, non-empty
  integrity. The 73 MB package took some minutes to appear on the registry after
  the successful publish — propagation, not a failure.
- Public release `lifedrive-v0.7.91` in `cfa532/lifedrive-installer` is final
  with exactly the six expected assets.
- The verified bundle was downloaded, checksum-checked and audited (no
  `lifeDrive.sh`, no `lifeDrive/inoku/`), then published on minipc with a
  directory backup; the publisher exited zero. Local `:last` manifest reads
  0.7.91 and health is OK. `drive.lepan.org` follows when AV1 finishes its own
  sync; nothing is done for that by hand.
- Pinned upgrade command: `npx --yes @inoku/lepan@0.7.91 --upgrade`.

## Not part of this pass

- gen8's node upgrade to 0.7.91 was not run; AV1's identity service is still the
  September 30 build.
- The `china` flavor was not built or submitted anywhere.
- The Mate30 did not exercise the in-app 39 update on-device.
- Apple submission IDs (Apple and Play) are unrecorded; paste them into this
  file when convenient.
