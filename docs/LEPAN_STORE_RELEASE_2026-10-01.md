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
