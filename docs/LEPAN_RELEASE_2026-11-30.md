# LePan release — November 30, 2026

Built from `52b2e2b` plus the version changes: Android **0.1.41 (44)** for Google
Play and direct, iOS **0.7.34 (127)**. The headline change is `ledrive.org` share
links (`3175159`); iOS also carries everything since 0.7.33 (126) of November 20.
The China-store flavor stays 0.1.36 (39).

## Release notes (approved by the owner)

Android, Play and direct:

- en-US: Shared links on ledrive.org now open in LePan. The Auto sync screen is simpler.
- ja-JP: ledrive.org の共有リンクが LePan で開くようになりました。自動同期の画面をシンプルにしました。
- zh-CN: ledrive.org 的分享链接现在会在乐盘中打开。自动同步页面更简洁。
- zh-HK, zh-TW: ledrive.org 的分享連結現在會在乐盘中打開。自動同步頁面更簡潔。

iOS What's New (English; Simplified Chinese, Traditional Chinese and Japanese
were saved with the same items):

- Back up LINE chats: turn on Back up LINE in Auto sync and open your LINE chats from there.
- WeChat notes appear as cards, and chats open at newly arrived messages.
- Each chat backup adds a short guide to Files.
- LePan tells you when a shared drive is busy.
- Shared links on ledrive.org open in LePan.
- A simpler Auto sync screen and bug fixes.

## Direct APK

- Signed in the owner's terminal: `/private/tmp/lepan-android-0.1.41-44.4CHLkk/LePan-direct-0.1.41-44.apk`.
  The debug keystore uses the SDK's public default password `android`, now passed
  by the signing script; only the Play upload key asks for a password.
- Size **12,257,658 bytes** (by coincidence the same as 0.1.40), SHA-256
  `4fce5e7967d1b6fba938b08f3cb754798924596a8e098c1eb1407dec841554b6`.
  Certificate `94d9a7dc…268901`, 16 KB aligned, not debuggable.
- CID `QmV1PFyLEDcyzHpAP5h3zpkBDo2nm8vAkx25TqSGwd5e11`, package MiMei
  `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- minipc (`/mnt/tweet/tweet`, node `5TVMyFk-DsUH8n_FeF927OEoZSZ`, server 0.7.100):
  previous APK and manifest kept in `deploy-backups/android-44-20261130.mfJjpe/`.
  `lifeDrive.sh` advanced the app's `last` to **603**; `android_update_publish`
  returned `published: true`; `mimei provide` succeeded. `android_update_info`
  reports 0.1.41 (44) with the new size and checksum, the providers list includes
  public `125.229.161.122:8088`, and `/mm/<package>` serves the same SHA-256.
- `LePan-android.apk` replaced in the fixed-tag `lepan-android` release of
  `cfa532/lifedrive-installer` (GitHub digest matches);
  `https://lepan.org/download/LePan.apk` served the new bytes (hash checked).

## Google Play

- Signed bundle `LePan-0.1.41-44.aab`, 11,292,457 bytes, SHA-256
  `230f7e3be417223d6c4982d117b4d2ec3308fa75712c56421846de1cd67bec56`,
  upload certificate Fireshare / Thomas Hugo `42:B9:90:AF…37:39`. The owner
  uploaded it in Play Console (over the browser tool's 10 MB limit).
- Production release **44 (0.1.41)**, notes in five languages, 100% rollout,
  device support unchanged, only the known missing-debug-symbols warning.
  Submitted November 30; Publishing overview shows **Changes in review**.

## Apple App Store

- Archive `/private/tmp/lepan-apple-0.7.34-127.jZEcQf/LePan.xcarchive`; the app and
  all three extensions (FileProvider, Share, Photos) are 0.7.34 (127);
  `ITSAppUsesNonExemptEncryption = false`. Uploaded with the system-first PATH:
  `Upload succeeded`, `EXPORT SUCCEEDED`. The upload created version 0.7.34.
- What's New saved in English, Simplified Chinese, Traditional Chinese and
  Japanese. `LeDrive` was appended to the keywords in all four localizations
  (Apple rejected LeDrive as an app name on 2026-09-21).
- With the owner's approval, `LePan-App-Review-Access.zip` (AV1 review identity +
  `LEPAN_APP_REVIEW_INSTRUCTIONS.txt`) was attached; every local copy was deleted
  with `rm -P` afterwards.
- Build 127 attached once processed. The submission also carried the owner's
  staged app-info edits (see `LEPAN_CHINA_STORE_SUBMISSION.md`, 2026-11-28): the
  English name back to "LePan" (zh-Hans stays LePan乐盘 for the ICP filing) and
  the privacy-policy / privacy-choices URLs in all four languages (English:
  `https://lepan.org/privacy`, `https://lepan.org/delete-data`). Watch for an
  ICP name-mismatch rejection; the documented fix is the English name LePan乐盘.
- **Submitted November 30, 2026 at 15:07**; App Review shows **0.7.34 (127) —
  Waiting for Review**, submission ID `55180972-1854-4870-8e83-d7b64db8a044`.
  Automatic release after approval is unchanged. The age-rating notice (new
  location-sharing and dating questions, due 2027-01-15) did not block submission.

## Devices

- Mate30: direct 0.1.41 (44) installed in place; `pm get-app-links` shows
  `lepan.org` and `ledrive.org` **verified** (Android 12).
- cPhone (iPhone 13) and cPhone17 (iPhone 17 Pro): Release device build with
  `applinks:lepan.org` and `applinks:ledrive.org` (built as 0.7.33 (126) before the
  version bump; same source).

## Web client

Published on minipc after the store submissions (web-only, runbook section 2):
`npm run build:vue` from `52b2e2b`; six files changed against minipc's 0.7.100
copy (`index.html`, `lifedrive.js`, `en.js`, `ja.js`, `zhHans.js`, `zhHant.js`),
carrying the ledrive.org paste support and `0d99b30` (WeChat notes as cards,
chats open at newly arrived messages). Originals kept in
`deploy-backups/web-20261130.XVcva6/`. `lifeDrive.sh` advanced `last` to **605**;
the served `:last/lifedrive.js` SHA-256 equals the build
(`2db7c6c8…2ce1`). Other nodes sync on their own.

No npm/installer release, node upgrade or restart accompanied this release.
