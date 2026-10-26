# LePan store submissions — October 26, 2026

Both stores received a release built from `c4bfd97` plus the version bumps below. The
changes since the October 23 store builds are the six native commits `f3b69a5`,
`c4a9ac6`, `3ec4ce3`, `5218209`, `5b7fa17`/`51c5408` and `56a6e9d`: Trash redesign and
background changes, shared-media browsing, profile pictures, Original/Modified date
sorting, RAW and FLV/M4V recognition, and full-screen transition fixes. Release notes
(owner-approved) are kept in `/private/tmp/LePan-store-notes-2026-10-26.txt`.

## Google Play 0.1.27 (34)

Production was **33 (0.1.26)**, Active, with nothing pending. The `googlePlay` flavor was
raised to **0.1.27 (34)**; the direct flavor stays 0.1.25 (28).

- Unsigned: `/private/tmp/LePan-0.1.27-34-unsigned.aab`
- Signed by the owner: `/private/tmp/LePan-0.1.27-34.aab`, 17,613,847 bytes, SHA-256
  `e5aedc8ed3ad18cbaf8ac3ce664048615bc3150357061b94f937dd02bb8e5b71`; certificate
  O=Fireshare, CN=Thomas Hugo, SHA-256 `42:B9:90:AF:…:37:39`.
- Uploaded by the owner (above the browser tool's 10 MB limit). Release notes in en-US,
  ja-JP, zh-CN, zh-HK, zh-TW (5 of 5).
- Only the known missing-native-debug-symbols warning; no devices lost; 100% rollout,
  managed publishing off. No new foreground-service declaration was requested, although
  `DriveChangeWorker` adds a `dataSync` foreground job for move/trash/restore/delete.
- Submitted 2026-10-26 about 12:47 Asia/Shanghai. Publishing overview read **Changes in
  review**: Production / 34 (0.1.27) / Start full rollout, quick checks running.

## Apple 0.7.29 (116)

0.7.28 (115) was **Ready for Distribution**. All four targets (app, FileProvider, Share,
Photos) were set to **0.7.29 (116)**.

- Archive: `/private/tmp/LePan-0.7.29-116.xcarchive`
- Export: `/private/tmp/lepan-export-0729/LifeDrive.ipa`, 7,357,622 bytes, SHA-256
  `9224ff548f7480165dca9e33af714f23ed032c777a60e7087a53992064798be3`
- Every target signed `Apple Distribution: Chao Fang (96LBXG78A7)`, SHA-1
  `FBE859ADD859DD1819CD82C9C74E09375C908150` (the filed certificate),
  `get-task-allow=false`, `iOS Team Store Provisioning Profile`.
- Uploaded with `xcodebuild -exportArchive` (`destination=upload`) at 12:39; TestFlight
  showed Ready to Submit with no compliance question.
- Version 0.7.29 created; What's New in English, Simplified Chinese, Traditional Chinese
  and Japanese; build 116 attached; automatic release to all users.
- Submitted 2026-10-26 12:49 Asia/Shanghai. App Review: **Waiting for Review**,
  submission ID `9528fb8b-b0d0-47b4-9a2a-7199821680a7`.

Approval and public availability remain pending on both stores. No tests were run.

## Evening replacement: Play 0.1.27 (35), Apple 0.7.29 (117), direct 0.1.27 (29)

At the owner's request both stores received a new build from `26e0d45` plus the version bumps
below. The native changes since the morning builds are `c93be65` (Select all in the Files
selection bar on iOS, "Add Shared Drive") and `26e0d45` (sort orders in one Sort submenu, so the
iOS corner menu fits; Select all drawn as an outline that fills only when everything is
selected). Release notes, owner-approved, are in `/private/tmp/LePan-store-notes-2026-10-26b.txt`:
this morning's items with the new ones on top; the English Play notes were shortened to stay
under 500 characters.

### Apple 0.7.29 (117)

- Archive `/private/tmp/LePan-0.7.29-117.xcarchive`; all four targets read 0.7.29 (117).
- Export `/private/tmp/lepan-export-0729-117/LifeDrive.ipa`, 7,365,606 bytes, SHA-256
  `dfcfcf07f32a4e1e47f5aaa5fc018849f2008adefcd0655a5f6830a8caa3f7f9`. App, FileProvider,
  Share and Photos signed `Apple Distribution: Chao Fang (96LBXG78A7)`, SHA-1
  `FBE859ADD859DD1819CD82C9C74E09375C908150`, `get-task-allow=false`.
- Uploaded at 18:27 (`/private/tmp/lepan-store-117-upload.log`); TestFlight showed Ready to Submit
  with no compliance question.
- On the owner's say-so, 0.7.29 (116) was removed from review (losing its queue place), build 117
  replaced it, the two new What's New lines were added at the top in English, Simplified
  Chinese, Traditional Chinese and Japanese, and the version was submitted.
- App Review: **Waiting for Review**, submitted 2026-10-26 20:30 Asia/Taipei, submission ID
  `1c7679f6-cd0c-4bce-b0b5-53fe47f33f0d`.

### Google Play 0.1.27 (35)

Production 34 (0.1.27) had already been approved and published. The `googlePlay` flavor was
raised to **35**; the version name stays 0.1.27.

- Unsigned `/private/tmp/LePan-0.1.27-35-unsigned.aab`; signed by the owner
  `/private/tmp/LePan-0.1.27-35.aab`, 17,618,804 bytes, SHA-256
  `287b6f9a92e2aefe6404bbeaeafc7ac2cf09625bcefc0c3e3160245ed13ad31c`; certificate
  O=Fireshare, CN=Thomas Hugo, SHA-256 `42:B9:90:AF:…:37:39`. Uploaded by the owner.
- Release notes in en-US, ja-JP, zh-CN, zh-HK, zh-TW. Only the known missing-native-debug-symbols
  warning; no devices lost; full rollout, managed publishing off.
- Submitted 2026-10-26 about 20:35. Publishing overview: **Changes in review**, Production /
  35 (0.1.27) / Start full rollout, quick checks running.

### Direct APK 0.1.27 (29)

The direct flavor was raised from 0.1.25 (28) to **0.1.27 (29)**, so installed direct copies are
offered it.

- `/private/tmp/LePan-direct-0.1.27-29.apk`, 27,450,083 bytes, SHA-256
  `675cd78ae4ad0567ef90330f29ee895a8b605f9604ce337ae78e7d36f045e1c4`, signed with the direct
  certificate `94d9a7dc…268901`.
- On minipc: previous APK kept as `~/tweet/lifeDrive.android-update.apk.0.1.25-28`; IPFS CID
  `QmZUXy7oZ4FQW4vbkTWNwnJYYiDkgVhCEJRbJKdb9CBVf3`; release manifest updated (backup in
  `~/deploy-backups`), app published as version 422; `android_update_publish` returned
  `published: true`; `android_update_info` reports 29 / 0.1.27 with the size and checksum above;
  `/mm/JddQDJa_hCrWIdWoO6tZ48oJ1Zd` serves the APK byte for byte. The same values are in
  `apps/inoku-web-demo/public/lifedrive-release.json` and the server README.

Approval on both stores remains pending. No tests were run.
