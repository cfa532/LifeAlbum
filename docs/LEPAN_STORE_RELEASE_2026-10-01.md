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

## October 2 — build 49 withdrawn; local rollback

The user confirmed rejecting build 49. Their iOS battery screenshot showed
LePan with 3 hours 24 minutes of background activity and 21% of recorded battery
use overnight, with no new photos reported. The previous static checks and
successful compilation did not validate idle power consumption.

Build 50 restores `AppModel.swift` and `Core/AutoSync.swift` exactly to the
pre-build-49 source in `9f3f8ec`. This removes the awaited full backup listing
inside the manual sync execution grant and its background-transition exception.
Existing finite manual backup sessions, photo change tokens, receipt handling,
idle scheduling and thumbnail improvements are retained. This is a conservative
rollback; the screenshot alone does not establish the precise operation that
ran overnight. The original stale backup-list issue remains unresolved.

Build 50's Release build, signature verification and static diff check passed.
It was installed over build 49 on cPhone without deleting app data. The build log
is `/private/tmp/lepan-rollback-build50.log`. The compiler still reports the
existing weak-capture warning in `FilesView.swift`.

Build 50 has not been submitted to Apple. Overnight battery behavior has not
been measured, and no tests have been run.

## October 2 — build 51 local listing-marker candidate

Following the Android comparison, photo receipts now retain the identity of the
latest confirmed backup in completion order. Repeated acknowledgment does not
change it. The browser saves the marker with its cached rows and compares it
locally before an automatic foreground refresh. Legacy receipts trigger one
reconciliation. Manual refresh still bypasses the cache and has no app-phase
cancellation guard. No sync loop, background grant, scheduler or polling
interval was changed from the rollback; AutoSync only exposes a local getter.
Failed/pending resources retain the existing durable queue and receipts.

The Release build and static diff check passed. The build log is
`/private/tmp/lepan-listing-marker-build51.log`; existing FilesView weak-capture
and AppIntents metadata warnings remain. No tests or power measurements were
run. At the user's request, build 51 subsequently passed signature verification
and was installed over build 50 on cPhone. It has not been submitted to Apple.

Reinspection corrected the earlier missing-photo diagnosis: the saved October 1
diagnostic already contained the exact original file hash under
`/Phone sync f948e1fdc3e51a80/Photos/2026/09`, with all ancestor folders present.
The user reported Android copies under `2006/09`. A stale cache alone is
therefore not established as the explanation for this particular photo. The
listing marker addresses the extension-to-browser cache gap. The user later
confirmed that the photo had appeared after the earlier fix, supporting a stale
displayed-list explanation without conclusively tracing the original event.
Build 51's runtime behavior and overnight power consumption remain unverified.
