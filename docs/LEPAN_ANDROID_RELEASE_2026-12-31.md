# LePan Android release — December 31, 2026

Built from `56121353` (main) plus the china/googlePlay/default version bumps
and the MPG/VOB fix commit `b33602f9`. Google Play, direct and 应用宝 are all
**0.1.45 (versionCode 48)**. The release carries the MPEG-PS family fix
(mpg/mpeg/vob playback via libVLC and node-side conversion) plus everything
since the 0.1.36 china build: VLC-based video playback with node-side MP4
conversion, the unified copy/move folder sheet, chat-backup robustness,
upload-link drops and queued deliveries, modified dates in file lists,
keep-screen-awake video, reconnect/retry, 8 GB cache management, and the
Gradle/AGP/Kotlin/API 37.1 toolchain update.

## 应用宝 (Tencent Yingyongbao)

Submitted December 31 (see `LEPAN_CHINA_STORE_SUBMISSION.md` for the full
record): 64-bit slot **0.1.45 (48)**, 64.75M, signature MD5 matches the
filing; 32-bit slot stays 不上传. Status at end of day: 审核中, 隐私合规
「检测中」.

## Direct APK

- Signed release APK:
  `/private/tmp/lepan-android-0.1.45-48.F8ZYkg/LePan-direct-0.1.45-48.apk`.
- Size: **67,906,254 bytes**. SHA-256:
  `c0213f0dac2800fd138fad24616caccc1f91e250b26c2629c6e53722460c9318`.
- Signed by the owner with the debug certificate (store/key password is the
  public Android SDK default; the first attempt failed because the release
  keystore's passphrase was typed). Certificate SHA-256:
  `94d9a7dc084458ea04e79411820ae61a80cb9143ff1c6b8f59075324c9268901`.
  APK signature verification and 16 KB ZIP alignment passed.
- CID: `QmdUGKtU9AeHffCt2yLNwCBLLrp5PnV39xF61qHSYNn1VA`.
  Package MiMei: `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- Discovered minipc's running Leither directory as `/mnt/tweet/tweet` and
  verified its node identity `5TVMyFk-DsUH8n_FeF927OEoZSZ`. Previous APK and
  manifest retained in
  `/mnt/tweet/tweet/deploy-backups/android-48-20261231.aZDnbJ/`.
- Updated the manifest's `androidUpdate` on the node and published through
  the existing publisher; `last` advanced to **655**. `android_update_publish`
  answered "app busy" for a few minutes (expected while it imports), then the
  update feed advertised 48 / 0.1.45 with the correct size and checksum.
  Advertised the package with `mimei provide`.
- Verified the complete package served from `/mm/JddQDJa_hCrWIdWoO6tZ48oJ1Zd`
  is byte-for-byte the signed APK, and that public provider
  `125.229.161.122:8088` serves it with HTTP 206 range support.
- Replaced `LePan-android.apk` on the fixed-tag
  [direct Android release](https://github.com/cfa532/lifedrive-installer/releases/tag/lepan-android).
  The official download `https://lepan.org/download/LePan.apk` returned the
  new size (67,906,254) with `application/vnd.android.package-archive`.
- The source manifest (`apps/inoku-web-demo/public/lifedrive-release.json`)
  carries the same size, SHA-256 and CID so the next installer release keeps
  this APK.
- **Mate30: not yet installed — the device was not connected (no USB, no
  wireless adb). Install 48 in place when it is next connected.**

## Google Play

- Signed bundle:
  `/private/tmp/lepan-android-0.1.45-48.F8ZYkg/LePan-0.1.45-48.aab`,
  **35,867,915 bytes**, SHA-256
  `942f889f1b246fa9da17e4799e5e823984203d68c43e94bc7c1723ce26db1cc8`.
- The owner signed with the Fireshare / Thomas Hugo upload key (alias key0);
  `keytool -printcert` shows the production upload certificate
  `42:B9:90:AF:10:57:F6:2B:14:02:F2:14:BC:C1:F8:87:57:64:FA:AC:9C:8A:15:D2:B7:16:02:77:6B:F2:37:39`.
- The owner uploaded and submitted the release in their own Chrome (the
  automation browser cannot control the user's Chrome, and the in-app browser
  had no Google session). Release notes were provided in en-US, ja-JP,
  zh-CN, zh-HK and zh-TW; R8 mapping path was provided for the deobfuscation
  upload. The "in review" state is per the developer's confirmation, not an
  independent console read this round.

## iOS

- cPhone17 (iPhone 17 Pro): Release device build installed as **0.7.38
  (131)** from main, carrying the MPG/VOB fix ahead of the next store
  submission. In place over the previous build (data retained). Not launched
  remotely — the device was locked.

## Validation and scope

Both production builds, signature checks, alignment checks, the web bundle
build, and server/identity Go builds passed. No tests ran. The publisher's
raw log was filtered and shredded.

No server/npm release, node upgrade, or Leither restart accompanied this
Android release; the node-side mpg/vob conversion support committed in
`video_convert.go` ships with the next identity-service release. The server
version remains 0.7.104 in the manifest.
