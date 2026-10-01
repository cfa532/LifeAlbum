# LePan store submission — October 1, 2026

## Source and validation

- Includes `7e2f409` (reuse fullscreen photo previews as Files thumbnails on iOS and Android) and `9826321` (updated hosted support/privacy/deletion links).
- iOS remains version **0.7.26**, with build increased from **45** to **46** for replacement of the developer-rejected submission. All three embedded extensions use the same version/build.
- Android is **0.1.20 (22)**, built with `bundleGooglePlayRelease` and signed with the existing upload key.
- Production archive/bundle builds, iOS signature verification, Android bundle signature verification and static diff checks succeeded. No tests were run.
- The user's thumbnail changes were preserved. No server/npm release or device installation was performed.

## Apple App Store

Build **0.7.26 (46)** uploaded successfully, completed processing, and was submitted at **12:47 Asia/Taipei**. Apple displays **Waiting for Review**. Submission ID: `d727a1c6-78f4-433c-ba9f-78b728930de2`. This replaces the developer-rejected build 45; approval and public availability remain pending.

The encryption answer retains the existing Apple OS-provided cryptography classification.

Updated release notes in English, Simplified Chinese and Traditional Chinese, with support and marketing URLs pointing to lepan.org. Existing reviewer instructions and the private AV1 attachment are preserved. Automatic release to all users after approval remains selected.

[Apple submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/d727a1c6-78f4-433c-ba9f-78b728930de2)

## Google Play

Production **0.1.20 (22)** was submitted; the console displays **Changes in review**. Preliminary automatic checks are still running. Full rollout targets the existing 178 countries/regions; managed publishing remains off. This is submission confirmation, not approval or public availability.

Release notes were updated in English, Simplified Chinese, Hong Kong Chinese and Traditional Chinese. Reviewer access was preserved. Supported devices are unchanged. The R8 mapping file is included; the console shows one nonblocking warning for missing native debug symbols.

[Google publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing)

## Build artifacts

- iOS archive: `/private/tmp/LePan-store-0.7.26-46.xcarchive`.
- iOS upload log: `/private/tmp/lepan-store-46-upload.log`.
- Android bundle: `/private/tmp/LePan-0.1.20-22.aab`.
- Android SHA-256: `4b678860c76b8475b8b57f65203efa0c7926364f57ebd17e97a7f2603b07fbc3`.
- Apple submission screenshot: `/private/tmp/lepan-apple-review-20261001.png`.
- Google submission screenshot: `/private/tmp/lepan-google-review-20261001.png`.

Private identities and signing credentials remain outside the repository and public release files.

## Evening Apple replacement — build 49

At the user's request, build 46 was removed from review; Apple displayed
**Developer Rejected**. Version **0.7.26 (49)** includes the backup-browser
refresh fix and the latest thumbnail changes in `9f3f8ec`. A successful manual
sync refreshes the backup listing within its existing execution grant, including
in the background while iOS permits. Automatic browsing stays cache-only;
photo change tokens, receipt skips and background scheduling are unchanged.

All four iOS targets now use build 49. The Release archive, signature verification
and static diff validation passed; no tests were run. Xcode confirmed upload
success at **22:10 Asia/Taipei**. Processing completed, the existing Apple
OS-provided encryption classification was retained, and build 49 was submitted
at **22:23 Asia/Taipei**. Apple confirmed **Waiting for Review**, with submission
ID `161d4a10-c63e-4e15-8195-251e78b0dfdd`. This is submission confirmation, not
approval or public availability. English, Simplified Chinese and Traditional
Chinese release notes are saved. Existing reviewer access and automatic-release
settings are preserved. Google Play's submission was not changed.

[Build 49 submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/161d4a10-c63e-4e15-8195-251e78b0dfdd)

- Archive: `/private/tmp/LePan-store-0.7.26-49.xcarchive`
- Archive log: `/private/tmp/lepan-store-49-archive.log`
- Upload log: `/private/tmp/lepan-store-49-upload.log`
- Submission screenshot: `/private/tmp/lepan-apple-review-build49-20261001.jpg`
