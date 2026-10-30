# LePan store submissions and direct APK — October 30, 2026

Built from `101be499ea749361b047f7a5d5e2288b1335a09a` plus release-version metadata.
The changes since the October 26 builds add the Mainland China discovery entry
page on both platforms and simplify Android Auto sync settings and prior-error
display. Later parallel China-store/privacy-consent work is excluded from these
binaries. The direct APK's ZIP contents were compared against the original
unsigned build after signing, so signing did not rebuild from the changed checkout.

No tests, device installations, commits, pushes, npm releases, or node-service
restarts were performed by this release task. Production builds, signature checks,
static validation, and publication/download verification passed.

## Apple 0.7.30 (118)

Apple confirmed **Waiting for Review**, submitted October 30 at **20:21
Asia/Shanghai**. Submission ID: `2a5cec73-1fef-4c66-ba41-9a499f79b375`.
[Apple submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/2a5cec73-1fef-4c66-ba41-9a499f79b375).

- Previous 0.7.29 (117) was already Ready for Distribution; no submission was cancelled.
- App, Photos, FileProvider, and Share extensions all use 0.7.30 (118).
- Exported signatures use the filed Apple Distribution certificate, SHA-1
  `FBE859ADD859DD1819CD82C9C74E09375C908150`, with `get-task-allow=false`.
- Archive: `/private/tmp/LePan-0.7.30-118.xcarchive`.
- Local exported IPA: `/private/tmp/lepan-export-0730-118/LifeDrive.ipa`, SHA-256
  `0dd9b9582361554c062c991bb707dd1aca34d8a87ce981c03734f84177d9ecbe`.
- Upload log: `/private/tmp/lepan-store-118-upload.log`; upload succeeded at 19:59.
- English, Simplified Chinese, Traditional Chinese, and Japanese notes were saved.
  Automatic release after approval to all users remains selected. No new legal
  declaration was requested or changed.
- The original reusable reviewer invitation was recovered from its private AV1
  location and attached with the existing repository guide as
  `LePan-App-Review-Access.zip`. It remains outside source control and public assets.
- Confirmation: `/private/tmp/lepan-apple-submitted-0.7.30-118-20261030.jpg`.

The first export failed because Apple's rsync launched an incompatible Homebrew
rsync helper. Export and upload succeeded with `PATH=/usr/bin:/bin:/usr/sbin:/sbin`.
Signature inspection also required normal macOS signature-service access.

## Google Play 0.1.28 (36)

Publishing overview confirmed **Changes in review**, Production / 36 (0.1.28) /
Start full rollout, after quick checks completed. Full rollout targets the existing
178 countries/regions; managed publishing remains off. Approval is pending.
[Google publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing).

- Owner-signed bundle: `/private/tmp/LePan-0.1.28-36.aab`, SHA-256
  `1ed839767789a0fe499a5b959f89119b02269091c73240b03df88559aca6e6b4`.
- Upload certificate matches Fireshare / Thomas Hugo, SHA-256
  `42:B9:90:AF:10:57:F6:2B:14:02:F2:14:BC:C1:F8:87:57:64:FA:AC:9C:8A:15:D2:B7:16:02:77:6B:F2:37:39`.
- Release notes are present in all five configured locales. Supported-device
  counts are unchanged. The only validation warning is missing native debug
  symbols; ReTrace mapping is included.
- Confirmation: `/private/tmp/lepan-google-submitted-36-20261030.jpg`.

## Direct Android 0.1.28 (30)

Published and verified through the updater and the website download.

- APK: `/private/tmp/LePan-direct-0.1.28-30.apk`, **27,450,079 bytes**.
- SHA-256: `2bcb86b921b89367eb39fcd9f6275cdf56abcb91893a685a2baed76fcee91869`.
- CID: `QmZ76hFX1j9wwhokHnew6HUqxUKLtHF1Sn3oHEESTgKkAj`.
- Existing direct signing certificate SHA-256:
  `94d9a7dc084458ea04e79411820ae61a80cb9143ff1c6b8f59075324c9268901`.
- Package MiMei: `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- minipc manifest/package backup:
  `/home/pi/tweet/deploy-backups/android-0.1.28-30-qcorgigy`.
- Shared app publication advanced to version **424**, present locally and on the
  network. `android_update_publish` returned `published: true`; both minipc and
  the public entry report 30 / 0.1.28 with the matching size and checksum.
- Explicit `mimei provide` was needed for package-provider discovery. The live
  provider list then included public `125.229.161.122:8088`. Downloading from that
  public address on AV1 matched the signed APK exactly (1.7 seconds). The local
  Mac-to-minipc HTTP path was slow and hit the initial 90-second download timeout;
  minipc's loopback download and the independent public download both verified.
- The fixed `lepan-android` GitHub release asset `LePan-android.apk` has the same
  size and SHA-256. Downloading `https://lepan.org/download/LePan.apk` matched it.
  [Public direct APK release](https://github.com/cfa532/lifedrive-installer/releases/tag/lepan-android).
- Source manifest and server README contain the matching metadata for future releases.

## Chinese iOS names checked during submission

Installed app: Simplified Chinese **乐盘**, Traditional Chinese **樂盤**.
App Store Connect currently lists **LePan** for Simplified Chinese and **乐盘**
for Traditional Chinese (using simplified characters). Listing names were inspected
but not changed.
