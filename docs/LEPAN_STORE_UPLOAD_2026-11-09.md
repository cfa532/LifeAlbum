# LePan store submissions and direct APK — November 9, 2026

Built from `5e0ff56b56b77cdfe7ac3cb8ac7eea11e0a31cd1` on `wechat-ingester` plus the
version numbers below. That commit is not on `main`. The native changes since the
October 30 builds add the WeChat backup reader (chats, search, media, links, chat
deletion), instant deleting with Trash's own grid or list setting, faster full-screen
media with progress, and retry-then-Offline connection handling with node address
refresh. This is the first store release to carry the WeChat reader.

Production builds, signature checks and publication/download verification passed. No
tests were run and nothing was installed on a device. No npm release was made and no
node service was restarted. minipc did publish a new application version (486) to carry
the Android manifest; other providers pick it up by themselves.

Owner-approved notes in English, Japanese, Simplified, Hong Kong and Traditional Chinese:
`/private/tmp/LePan-store-notes-2026-11-09.txt`.

## Apple 0.7.31 (123)

Apple confirmed **Waiting for Review**, submitted November 9 at **21:34 Asia/Taipei**.
Submission ID: `70544b39-1cf5-4737-9fa9-5d42014dd993`.
[Apple submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/70544b39-1cf5-4737-9fa9-5d42014dd993).

- 0.7.30 (118) was approved and Ready for Distribution; no submission was cancelled.
- App, Photos, FileProvider and Share extensions all read 0.7.31 (123). The exported
  `.ipa` is signed `Apple Distribution: Chao Fang (96LBXG78A7)` with
  `get-task-allow=false` on all four.
- `ITSAppUsesNonExemptEncryption = false` is unchanged and no compliance prompt appeared.
  New chat-archive code uses CryptoKit and CommonCrypto; no cryptographic library is bundled.
- What's New is saved in English, Simplified Chinese, Traditional Chinese and Japanese.
  Automatic release after approval to all users remains selected.
- The new version started with an **empty review attachment**. The owner attached a
  `LePan-App-Review-Access.zip` rebuilt from AV1's private identity file and
  `LEPAN_APP_REVIEW_INSTRUCTIONS.txt`. The local copy was deleted after submission.
- At the owner's request the review notes gained one line explaining the WeChat switch:
  the demo node has no archive, so the chat reader cannot be opened there.
- Archive: `/private/tmp/LePan-store-0.7.31-123.xcarchive`. Upload log:
  `/private/tmp/lepan-store-123-upload.log` (succeeded 21:13). Local export:
  `/private/tmp/lepan-export-0731-123/LifeDrive.ipa`, SHA-256
  `64deefe7546b3badcfced4bdfa0f8be26e0d998b7b026e4d601c28a8e2174ad9`.

## Google Play 0.1.35 (38)

Publishing overview confirmed **Changes in review**, Production / 38 (0.1.35) / Start
full rollout, with quick checks still running at the last read. Managed publishing
remains off. The previous release, 36 (0.1.28), remains live. Approval is pending.
[Google publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing).

- Owner-signed bundle: `/private/tmp/LePan-0.1.35-38.aab`, 17,942,056 bytes, SHA-256
  `58f5ec32f3685d0d35fb9ce08856cf56d032e198e200a68d6a3a57c9a16f76fb`.
- Upload certificate matches Fireshare / Thomas Hugo, SHA-256
  `42:B9:90:AF:10:57:F6:2B:14:02:F2:14:BC:C1:F8:87:57:64:FA:AC:9C:8A:15:D2:B7:16:02:77:6B:F2:37:39`.
- Release notes are present for all five locales. No device form factor loses support.
  The only validation warning is missing native debug symbols.
- Play's sign-in instructions were **not** changed: the field is at 480 of its 500
  characters, so the WeChat line in Apple's notes has no equivalent here.

## Direct Android 0.1.35 (38)

Published and verified through the updater and the website download.

- APK: `/private/tmp/LePan-direct-0.1.35-38.apk`, **27,679,777 bytes**.
- SHA-256: `35f938504c2ed1dd89b082ab7ea5b21fe87db77a2ba35a80326bbe82cfd62e6c`.
- CID: `QmZCygwFwdSYyXiCDWKZ1keR9fb28WEwM5qyTyBAXsUeAG`.
- Existing direct signing certificate SHA-256:
  `94d9a7dc084458ea04e79411820ae61a80cb9143ff1c6b8f59075324c9268901`.
- Package MiMei: `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- minipc manifest backup: `deploy-backups/android-0.1.35-38-41kyYx` under its Leither
  root; previous APK kept as `lifeDrive.android-update-before-38-20261109.apk`.
- Shared app publication advanced to version **486**, local and network.
  `android_update_publish` returned `published: true` after 85.6 seconds. Its repeated
  60-second client timeouts caused "app busy" answers until the first call finished, so
  give this request a long timeout and do not retry it while one is running.
- `android_update_info` on minipc and `drive.lepan.org` reports 38 / 0.1.35 with the
  matching size and checksum. The provider list includes public `125.229.161.122:8088`,
  and a download from that address on AV1 matched the signed APK exactly.
- The `lepan-android` GitHub release asset has the same size and SHA-256, and
  `https://lepan.org/download/LePan.apk` serves the new size.
- The source manifest and server README carry the same metadata for the next release.
- Mate30 was not connected, so the in-app update was not exercised on a device.

## Not part of this release

- The `china` flavor stays at 0.1.34 (37), and nothing was sent to the China stores.
- Node and web fixes on this branch that are hand-deployed or hand-published since 0.7.90
  still need the next npm installer release.
- AV1's review identity service is still the September 30 build. This app was not run
  against it before submission.
