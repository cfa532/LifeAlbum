# LePan store uploads — October 18, 2026

Initially uploaded at the owner's request without submission. The owner later
requested Apple submission; **0.7.27 (111)** was confirmed Waiting for Review at
10:05 Asia/Shanghai. Google Play **0.1.24 (29)** remains a production draft.
Production builds and signature verification succeeded; no tests were run.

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
