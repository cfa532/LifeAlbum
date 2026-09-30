# LePan store submission — September 30, 2026

Both updates were submitted for store review. This records submission, not
approval or public availability. Both stores retain automatic release after
approval.

## Source

- `dbf5837`: persistent iOS photo changes and bounded idle backup work.
- `d53c86d`: incremental Android photo indexing.
- `6003f03`: Android adaptive launcher icon sizing and version 0.1.19 (21).

## Apple App Store

- Version **0.7.26 (45)**, bundle `uk.inoku.lifedrive`, app `6814447480`.
- Release archive and App Store Connect upload succeeded; build processing
  completed. Build 45 replaced build 43 in the unsubmitted version draft.
- Apple accepted the submission and displayed **1 Item Submitted** followed by
  **Waiting for Review**, September 30 at 22:22 Asia/Taipei.
- Submission ID: `4831bf18-6c09-4391-8098-5418f550fe9c`.
- Updated English, Simplified Chinese and Traditional Chinese release notes.
- Encryption declaration reflects the app's use of Apple-provided cryptography.
- With explicit user approval, attached the existing private AV1 reviewer
  identity and guide. No credentials were added to source control.
- Automatic release to all users after approval remains selected.

[Apple submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/4831bf18-6c09-4391-8098-5418f550fe9c)

## Google Play

- Version **0.1.19 (21)**, package `uk.inoku.lifedrive`.
- Built the **googlePlayRelease** app bundle and signed it with the existing
  upload key. Signature verification succeeded.
- Uploaded and submitted the production release for full rollout to the
  existing 178 countries/regions. Console displayed **Changes in review**.
- Google's preliminary automated checks were still running at the last check;
  Google states the changes proceed to review after those checks succeed.
- Managed publishing remains off, allowing publication after approval.
- Updated release notes in English, Simplified Chinese, Hong Kong Chinese and
  Traditional Chinese. Existing reviewer-access details remain unchanged.
- One non-blocking warning concerned missing native debug symbols. The R8
  mapping file was included. No device-support changes or submission errors
  were reported.

[Google Play publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing)

## Validation and scope

Production iOS archive/export and Android bundle builds succeeded. Static diff
validation passed. No test suites were run. Store names, pricing, privacy
declarations and availability were preserved. No LifeDrive server/npm release
was performed.

Local build artifacts were written under `/private/tmp`; the private reviewer
package must remain outside source control and public hosting.
