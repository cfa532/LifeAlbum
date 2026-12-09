# LePan release — December 9, 2026

Source: `622d2a5cc3f195915da7fad10eb6f49445890ae5` plus the version and
direct-update metadata changes. Android Play and direct are **0.1.42 (45)**;
iOS and its three extensions are **0.7.35 (128)**. The China-store flavor is
unchanged. This release required no npm release or node-service restart.

## Release notes

- Show file dates in list view; hide unavailable dates.
- Keep the screen awake during video playback.
- Improve recovery when a connection drops.
- Android additionally updates its platform components and libraries.

Google Play notes were saved in English, Japanese, Simplified Chinese, Hong Kong
Chinese and Traditional Chinese. Apple notes were saved in English, Japanese,
Simplified Chinese and Traditional Chinese; its notes omit the Android-only item.

## Direct Android APK — published and verified

- Version **0.1.42 (45)**, non-debuggable `direct` release.
- Size **67,880,183 bytes**; SHA-256
  `9a08031cf69f996fecd376acb2cd6292ecea3cc22f4a20445039f352a2b8e23c`.
- Existing device signing certificate `94d9a7dc…268901`; signature and 16 KB
  alignment verified before publication.
- CID `QmRzrs1SbFh15ZtjCkZAMi8zyyDxGNH8UNDL3oELS3MMQQ`.
- Package MiMei `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- Publishing on minipc advanced the shared application's active version to
  **625**. Its backend remains **0.7.102** and its backend source hashes are
  unchanged. `android_update_info` advertises the matching version, size and
  SHA-256; `android_update_providers` includes public `125.229.161.122:8088`.
- The APK served by the node was hashed and matches the signed build.
- The existing fixed-tag GitHub asset was replaced. GitHub reports the same
  SHA-256, and the website download was streamed and hashed successfully.
- Previous node APK and manifest are retained under
  `deploy-backups/android-45-20261209.y63fl64x` in the discovered minipc root.

[Direct download](https://lepan.org/download/LePan.apk) ·
[GitHub direct release](https://github.com/cfa532/lifedrive-installer/releases/tag/lepan-android)

## Google Play — submitted

- Production release **45 (0.1.42)**, 100% rollout to the existing countries;
  managed publishing remains off.
- The owner signed the bundle in their own terminal. Signature verification
  passed with the existing Fireshare / Thomas Hugo upload certificate
  `42:B9:90:AF…37:39`; the signed application payload matches the unsigned build.
- Bundle size **35,856,984 bytes**; SHA-256
  `243e194e757f15b674e8f1c7c1a75f3a505b93471def2a7ca89766e51b9b2451`.
- Device support is unchanged. Play reported two nonblocking warnings:
  increased download size and missing native debug symbols.
- Publishing overview confirmed **Changes in review**. Quick checks were still
  running at that confirmation; this is not confirmation of public availability.
- Console production release path ends in `releases/25`.

[Publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing)

## Apple App Store — submitted

- Archive and export/upload succeeded. App and all three extensions were
  verified as **0.7.35 (128)**, with valid signatures.
- Build 128 completed processing and was selected in the new 0.7.35 version.
- All four localized release notes are saved. Existing descriptions, reviewer
  instructions, contact information, automatic release after approval, immediate
  rollout and ratings policy are preserved.
- The prior **0.7.34** version is available; no review submission was cancelled.
- With the owner's explicit authorization, the existing dedicated AV1 reviewer
  credential and the repository's review guide were packaged as
  `LePan-App-Review-Access.zip` outside the repository and attached privately to
  Apple App Review. The temporary local ZIP was removed after submission; the
  original AV1 credential is unchanged. Credential contents were not displayed
  or added to source files or public artifacts.
- **Submitted December 9, 2026 at 22:30 Asia/Shanghai.** The receipt confirms
  **0.7.35 (128) — Waiting for Review**. Submission ID:
  `6ee258aa-008b-4cc8-8551-36fb15d05943`. This confirms submission, not approval
  or public availability.

[Apple review receipt](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/6ee258aa-008b-4cc8-8551-36fb15d05943)

## Validation and artifacts

Both Android production builds and the iOS archive succeeded. Signature,
version, artifact-content and direct-download checksum checks passed.
No tests were run.

Build artifacts and logs are outside the repository under
`/private/tmp/lepan-public-20261209-aj9z0cse/`. Signing passphrases and private
review credentials are not included in this record or public artifacts.
