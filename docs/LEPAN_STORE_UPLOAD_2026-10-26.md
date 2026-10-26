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
