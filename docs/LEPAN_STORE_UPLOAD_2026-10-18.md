# LePan store uploads — October 18, 2026

Latest confirmed submissions are Apple **0.7.27 (113)**, Waiting for Review at
15:16 Asia/Shanghai, and Google Play **0.1.24 (31)**, Changes in review with
automated quick checks pending. The earlier upload/submission history is retained
below. Production builds and signature verification succeeded; no tests were run.

## Google Play

**0.1.24 (29)** uploaded and saved as a production draft. The Console confirmed
“Changes saved. You can now preview your release before sending it for review.”
The previous production bundle 28 was not included in this draft. Release notes
remain empty. The owner signed the bundle in their own terminal; the verified
upload certificate matches the existing Fireshare / Thomas Hugo SHA-256
`42:B9:90:AF:10:57:F6:2B:14:02:F2:14:BC:C1:F8:87:57:64:FA:AC:9C:8A:15:D2:B7:16:02:77:6B:F2:37:39`.

- Signed bundle: `/private/tmp/LePan-0.1.24-29.aab`
- SHA-256: `1aba6d9b151b728e9e30e42eedfd8c776ec25411ad118618a2942e749e431d42`
- Build log: `/private/tmp/lepan-google-29-build.log`
- Confirmation: `/private/tmp/lepan-google-draft-29-20261018.jpg`
- [Production](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/tracks/production)

Japanese (`ja-JP`) was added to the default listing with the name LePan,
translated short/full descriptions, and the existing Android icon, feature
graphic and screenshots. The Console confirmed the changes were saved as a
draft. No Google Play review submission was made.

- Japanese listing confirmation: `/private/tmp/lepan-google-japanese-listing-20261018.jpg`

## Apple App Store Connect

**0.7.27 (111)** uploaded successfully at **09:46 Asia/Shanghai**. Xcode confirmed
“Uploaded package is processing” and “Upload succeeded.” Processing subsequently
completed, and build 111 was selected for the submission recorded below. The app and all three
extensions have matching version/build values, and archive signature verification
passed.

The first upload required the owner to refresh Xcode's expired account session.
Apple then rejected 0.7.26 because that approved version is closed to new uploads;
the marketing version was advanced to 0.7.27 and rebuilt. Build 111 was retained
because the rejected 0.7.26 upload was not accepted.

- Archive: `/private/tmp/LePan-store-0.7.27-111.xcarchive`
- Build log: `/private/tmp/lepan-store-0.7.27-111-archive.log`
- Upload log: `/private/tmp/lepan-store-0.7.27-111-upload.log`
- [TestFlight](https://appstoreconnect.apple.com/apps/6814447480/testflight/ios)

## Subsequent Apple submission

At the owner's explicit request, submitted **0.7.27 (111)** on October 18 at
**10:05 Asia/Shanghai**. Apple confirmed **Waiting for Review**. Submission ID:
`2d84358b-67ed-4957-a725-8a97d0c18e96`.

English, Simplified Chinese, Traditional Chinese and Japanese release notes
describe faster cached startup, simpler Settings/Synced pages, clearer file
requests with four-character generated passwords, Node ID long-press copying,
and updated Japanese store information/screenshots. The eight supplied iPhone
screenshots are saved in the primary listing and inherited by the other three
localizations. Japanese description, keywords, name and subtitle were added.
The existing private reviewer identity and instructions from the Desktop were
reattached as `LePan-App-Review-Access.zip`; no credentials were added to source.
Existing automatic release after approval remains selected. No legal declaration
was requested by Apple during submission. Google Play remains unsubmitted.

- [Submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/2d84358b-67ed-4957-a725-8a97d0c18e96)
- Confirmation: `/private/tmp/lepan-apple-submitted-0.7.27-111-20261018.jpg`

## Afternoon replacement builds

At the owner's request after mobile sync updates, prepared Google Play
**0.1.24 (30)** and Apple **0.7.27 (112)** from source commit `008bc23`, with only
store build-number metadata advanced afterward. No tests were run.

- Android production bundle built successfully. The owner signed it in their own
  terminal; `jarsigner -verify` passed and its upload certificate matches the
  Fireshare / Thomas Hugo SHA-256 recorded above.
- Signed bundle: `/private/tmp/LePan-0.1.24-30.aab`
- Bundle SHA-256: `39302c368c381beabf8d55406e8fae2f86598e8c9b7eb993cbcead8d77b16962`
- Build log: `/private/tmp/lepan-google-30-build.log`
- Draft bundle 29 was removed from the production release and replaced by 30.
  English, Japanese and three Chinese locale release notes were prepared.
  Validation reports only the existing missing-native-symbols warning, with no
  supported-device reductions. Review submission is not yet confirmed while
  Google's automated quick checks run.
- iOS archive: `/private/tmp/LePan-store-0.7.27-112.xcarchive`
- Archive log: `/private/tmp/lepan-store-0.7.27-112-archive.log`
- Upload log: `/private/tmp/lepan-store-0.7.27-112-upload.log`
- Apple confirmed upload success at **14:51 Asia/Shanghai**; build 112 is processing.
  Build 111 remains Waiting for Review until the replacement is ready and the
  owner authorizes removal of the earlier submission.

New release notes describe Auto sync controls, Files folder selection, a
30-minute/user-restart pause, and clearer device/status information. Android notes
also mention Wi-Fi recovery. Auto sync must be disabled to stop future automatic
runs permanently. No store legal declaration was changed.

### Submission paused for info-button adjustment

Build 112 finished processing and became Ready to Submit. The owner explicitly
authorized removing build 111 from review; Apple confirmed the old submission
was removed and version 0.7.27 became Developer Rejected. Updated English notes
were saved. No replacement Apple submission has been completed.

The owner then requested smaller Files-integration information buttons on both
platforms. Replacement Google Play build **31** and Apple build **113** were
prepared to include that adjustment. Before further store submission, the owner
requested installation on Mate30 first. Store submission is paused for that device
check. Google build 30 was still shown as Not yet sent for review at the last
confirmed release-detail inspection; no confirmed Google review submission is
recorded here.

### Approved info-button build replacements

After checking the direct app on Mate30, the owner approved submitting the
updated builds. Android **0.1.24 (31)** was signed by the owner, its signature was
verified against the existing upload certificate, and it replaced discarded
unsubmitted release 30. Apple **0.7.27 (113)** uploaded successfully at **15:11
Asia/Shanghai**. Both include the smaller Files-integration information button.

- Android bundle: `/private/tmp/LePan-0.1.24-31.aab`
- SHA-256: `8797bfead3830096b85688816e7f2570a84b4935f64aaf1d6c4da0a97a792e1f`
- Android build log: `/private/tmp/lepan-google-31-build.log`
- iOS archive: `/private/tmp/LePan-store-0.7.27-113.xcarchive`
- iOS upload log: `/private/tmp/lepan-store-0.7.27-113-upload.log`
- New Apple release notes saved in English, Japanese, Simplified Chinese and
  Traditional Chinese. Existing screenshots, reviewer access attachment and
  automatic release preference retained.
- At this preparation checkpoint, Apple build 113 is processing and Google build
  31 is undergoing automated quick checks. Final review status is recorded below
  only once confirmed by each store.

## Final confirmed afternoon submissions

Both updated builds were submitted after the owner approved the smaller info
button on Mate30 and explicitly asked to submit the replacements.

- **Apple 0.7.27 (113)**: confirmed **Waiting for Review**, submitted October 18,
  2026 at **15:16 Asia/Shanghai**. Submission ID:
  `3f488a30-d5b9-42c9-ac94-cec02d8f7574`.
  [App Review submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/3f488a30-d5b9-42c9-ac94-cec02d8f7574).
  Updated release notes were saved in all four Apple locales. Existing screenshots,
  reviewer attachment and automatic release after approval remain selected. No
  legal declaration was requested or changed. Confirmation screenshot:
  `/private/tmp/lepan-apple-submitted-0.7.27-113-20261018.jpg`.
- **Google Play 0.1.24 (31)**: Publishing overview confirmed **Changes in review**
  for Production / Start full rollout. Automated quick checks are still running;
  Google states the changes will be forwarded for review when those checks pass.
  This is a submitted request, not approval or publication. The older unsubmitted
  release 30 was discarded and build 28 remains the last live release at this
  checkpoint. Release notes are present in all five listing locales. Confirmation:
  `/private/tmp/lepan-google-submitted-31-20261018.jpg`.

Both submissions use the same mobile functionality recorded in source commit
`008bc23`, plus the subsequently approved smaller information buttons and advanced
store build metadata. The owner subsequently requested committing these
source/metadata/log changes; they are included in that follow-up commit. No push
was requested.
