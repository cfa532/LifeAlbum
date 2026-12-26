# LePan release — December 20, 2026

Source: `fc67f4b8` plus the version changes. Android Play and direct are
**0.1.43 (46)**; iOS and its three extensions are **0.7.36 (129)**. The
China-store flavor stays 0.1.36 (39). The app changes since 0.1.42 / 0.7.35 are
`95ef371b`, `02c990cf` and `7ed29f26`, plus translation text for web features.

## Release notes

- Reconnects faster when your node's address changes or a connection fails.
- WeChat chats appear right away; profile pictures load afterwards.
- WeChat and LINE chat lists refresh when you return to the app.

Google Play has them in English, Japanese, Simplified Chinese, Hong Kong Chinese
and Traditional Chinese; Apple in English, Japanese, Simplified Chinese and
Traditional Chinese.

## Apple App Store — submitted

- Archive, export and upload succeeded. The app, FileProvider, Share and Photos
  extensions are all 0.7.36 (129), signed `Apple Distribution: Chao Fang
  (96LBXG78A7)` with `get-task-allow=false`.
- Automatic release after approval, immediate rollout, existing ratings kept.
- With the owner's approval, `LePan-App-Review-Access.zip` was rebuilt from AV1's
  review identity and the repository's review guide and attached. The local
  copies were deleted after submission; the AV1 original is unchanged. Sign-in
  with it was not tested.
- **Submitted December 20, 2026 at 20:43 (GMT+8)**; the receipt shows **Waiting
  for Review**. Submission ID `b021f78c-954b-402a-90b0-1ddd7a0a88fb`.
- Apple asks for new age-rating answers (location sharing and dating) by
  January 15, 2027. They were not needed for this update and are the owner's to give.

## Google Play — submitted

- Production release **46 (0.1.43)**, 100% rollout to the existing countries;
  managed publishing off. Console release path ends in `releases/26`.
- The owner signed and uploaded the bundle: 35,867,591 bytes, SHA-256
  `4c57151a1268eb140bdb518020b35e9aa856912442b0b4f07dcfbd1bddbefce6`,
  upload certificate Fireshare / Thomas Hugo `42:B9:90:AF…37:39`; contents match
  the unsigned build.
- No change in supported devices. One nonblocking warning: missing native debug
  symbols.
- Publishing overview shows **Changes in review**. Google's quick checks were
  still running then; it starts the review once they pass.

Both entries record submission, not approval or public availability.

## Direct APK — published

- Version **0.1.43 (46)**, 67,906,254 bytes, SHA-256
  `9879db2210cb1bf4a2455fe0eef80b9bd07569c2ebfc3028802ee9aba95aaffb`,
  certificate `94d9a7dc…268901`, 16 KB aligned.
- CID `QmTSRiYMUsLpKCK6FPbJMUiznHUEmUuR4NzqgVhLhNjCSV`, package MiMei
  `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- Publishing on minipc advanced the shared application's `last` to **637**. Its
  backend stays 0.7.103, with source identical to `fc67f4b8`; Leither was not
  restarted. `android_update_publish` returned `published: true`, and
  `mimei provide` succeeded.
- `android_update_info` reports 0.1.43 (46) with the new size and checksum on
  minipc and through `drive.lepan.org`; the providers include public
  `125.229.161.122:8088`.
- `LePan-android.apk` was replaced in the fixed-tag `lepan-android` release of
  `cfa532/lifedrive-installer`; `lifedrive-v0.7.103` is still the latest release.
- Downloads from minipc's public address, GitHub and
  `https://lepan.org/download/LePan.apk` were hashed and match the signed APK.
- The previous APK and manifest are in
  `deploy-backups/android-46-20261220.bUkMMf` in the minipc root.

## Validation

Both Android release builds and the iOS archive succeeded; versions, signatures
and contents were checked. No tests were run, and these builds were not run on a
phone.
