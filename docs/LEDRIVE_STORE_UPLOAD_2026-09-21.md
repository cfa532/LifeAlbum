# LeDrive / LePan store upload — 2026-09-21

## Store records

- Apple: **LePan**, app ID `6814447480`, bundle ID `uk.inoku.lifedrive`.
  App Store Connect rejected both `LeDrive` and `Le Drive` as unavailable.
  The user selected `LePan` for the Apple listing; the installed app remains
  localized as LeDrive / 乐盘.
- Google Play: **LePan**, app ID `4972427127281417133`, package
  `uk.inoku.lifedrive`.
- Both apps are intended to be free with no in-app purchases, as confirmed by
  the user. Google app creation used the user's explicit confirmation of the
  policy and export declarations.

## Build preparation

- iOS `0.7.25 (32)` archived successfully with the existing Apple team.
- Build 31 was rejected during upload validation for its share activation rule
  and incomplete iPad orientations. Build 32 corrects both issues and includes
  the document-opening declaration requested by Apple's warning.
- Removed the share extension's undocumented sender lookup. Incoming shares
  use `Shared`; existing files and queued sender-specific records are preserved.
- Replaced the unconditional share activation rule with documented file/image/
  movie rules. Apps exposing only proprietary, nonconforming types may need
  Open-In instead of the share extension.
- Added required-reason manifests for app/extension user defaults, elapsed-time
  measurement, and file metadata access. These are API-use declarations, not a
  completed App Store privacy questionnaire.
- Android `0.1.4 (6)` bundle built successfully. At the user's instruction,
  signed with the existing Tweet keystore and verified the bundle signature.
  Credentials and the private key were not copied into this repository.
- No tests were run. Validation consisted of release builds, plist validation,
  signature verification and whitespace checks.

## Upload results

- Apple upload succeeded at 18:58 Asia/Taipei. App Store Connect visibly lists
  `0.7.25 (32)` with status **Processing**. No review submission was made.
- Google accepted and parsed the signed Android bundle as `6 (0.1.4)`, API 29+,
  target SDK 36. A production release draft contains the bundle and English
  release notes. The store-listing draft contains the name, description and icon.
- Apple listing version `0.7.25`, description and keywords were saved.
- Apple reported that user-access settings could not be saved during creation;
  the app was created with access for existing team users.
- Separate Android build-tool upgrades appeared during the session (AGP 9.4.1,
  Gradle 9.6.0). They were preserved; the uploaded bundle was built beforehand
  using the original project build-tool versions.

Local build artifacts (temporary locations):

- `/private/tmp/LeDrive-store-20260921-32.xcarchive`
- `/private/tmp/ledrive-store-assets/LeDrive-0.1.4-6.aab`
- `/private/tmp/ledrive-store-upload-32.log`

Store links:

- https://appstoreconnect.apple.com/apps/6814447480/distribution
- https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/app-dashboard

## Submission prerequisites still needed

- Public privacy-policy and support URLs, support email, and review contact.
- Dedicated reviewer access to a compatible node without personal files.
- Accurate phone/tablet screenshots, and a Google Play feature graphic.
- Store privacy/data-safety, age/content-rating and export-compliance setup.
- Distribution territories, free Apple pricing, and final review submission.

No public release or store approval is implied by a successful binary upload.

## References

- [Apple public-API requirements](https://developer.apple.com/app-store/review/guidelines/)
- [Apple share-extension activation rules](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/ExtensionScenarios.html)
- [Required-reason API declarations](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)
- [Google Play app signing](https://support.google.com/googleplay/android-developer/answer/9842756)

## Final store names

The maintained naming configuration is in [LePan store naming and setup](LEPAN_STORE_SETUP.md).

The user's final naming choices were saved successfully:

| Store | Default (English) | Simplified Chinese | Traditional Chinese | Hong Kong Chinese |
| --- | --- | --- | --- | --- |
| Apple | LePan | LePan | 乐盘 | Covered by Traditional Chinese |
| Google Play | LePan | 乐盘 | 乐盘 | 乐盘 |

- Apple displayed successful saves for both Chinese locales. Reloading App
  Information and selecting each locale confirmed these persisted names.
- Google displayed successful draft saves for the default and all three
  Chinese locales. Its English description now also uses LePan.
- The exact simplified spelling **乐盘** is retained in Traditional Chinese
  per the user's brand decision. Apple's earlier rejection of **乐盘** in
  Simplified Chinese does not apply to the successfully saved Traditional
  Chinese localization.
- These names were saved before submission. Both apps were subsequently
  submitted on September 21; see the completed submission sections below.
  Saved names and submission do not constitute app-review approval.

## Google Play screenshots

- Saved four user-supplied 1080 × 2340 phone screenshots for Simplified Chinese:
  Files, Synced, photo-backup status, Settings.
- Saved four user-supplied 1080 × 2340 phone screenshots for default English:
  Files, photo folders by year, photo-backup status, Settings.
- Google confirmed both draft saves. No screenshot editing was performed.
- Before submission, replace the English Settings screenshot after its LeDrive
  label is updated to LePan, and replace the English photo-backup screenshot
  after its remaining Chinese status text is corrected.
- Created and saved the required 1024 × 500 feature graphic in the default
  English Google Play draft. Google confirmed the save. The workspace asset is
  `apps/lifedrive-android/store-assets/en-US/feature-graphic.png`; the adjacent
  prompt document records its generation. It uses LePan branding and the copy
  “Your files. Your storage.”

## Later release preparation and AV1 review access

This section supersedes the earlier prerequisite and Android-build status above.

- Android `0.1.5 (7)` was built, signed, accepted by Google Play, and saved in
  the production draft, replacing build 6 in that draft. English and Chinese
  release notes were saved. The app's English branding now uses LePan; backup
  status and upload notifications are localized. Privacy and support links are
  available in Settings. The build used the preserved AGP/Gradle upgrades.
- The public support/privacy/deletion website is deployed at
  https://cfa532.github.io/lepan/ with contact `cfa532@yahoo.com`.
- Google content rating was completed after explicit user acceptance of the
  IARC terms. The Data Safety questionnaire is saved partway through; reviewer
  access, target audience, distribution regions, and final submission still
  require console work. The user selected all available countries/regions.
- Neither store has been submitted for review. The two outdated English
  screenshots described above still need replacement or removal. iOS branding
  changes and final review preparation remain outstanding.

### AV1 reviewer backend

- Connected through `root@av1`. Preserved the existing Leither and gateway
  services; no Leither restart was performed.
- Synchronized the published LifeDrive app and confirmed backend version
  `0.7.40` through its health endpoint.
- Built the identity service for Linux amd64 and installed it under
  `/root/demo/lepan-review-service/`. The enabled `lifedrive-identity.service`
  listens on loopback port 4811; mobile encrypted requests use the existing
  Leither application transport on public port 4801.
- Private configuration/state remain in `/root/demo/.lifedrive-household/`.
- Added explicitly opt-in reviewer enrollment, disabled by default. Issuance
  requires a dedicated demo household with no ordinary or administrator users.
  It creates a new non-administrator account and a reusable invitation; every
  mobile device retains its own signing key. Normal invitations are unchanged.
- The shared demo invitation has no scheduled expiry (`expires: 0`), as required
  for reusable Google reviewer access. The prior one-year expiry was removed
  before Google submission, retaining the same secret. It is stored
  privately on AV1 and as `~/Desktop/LePan-Store-Review.identity.json` (0600).
  Never publish this credential in the website, repository, or release assets.
- Live commissioning through the public app transport confirmed iOS- and
  Android-labelled device enrollment, repeated use of the same invitation,
  independent device keys, the same non-administrator demo account, and readable
  Files and Backups roots after initial catalog migration. This verifies the
  backend protocol, not a hands-on review of either installed mobile UI.
- No test suites were run. Validation used a production cross-build, static
  checks, service health, and the live commissioning steps above.
- Reviewer instructions are in `docs/LEPAN_APP_REVIEW_INSTRUCTIONS.txt` and
  copied alongside the identity as `~/Desktop/LePan-App-Review-Instructions.txt`.
- The backend reviewer-enrollment changes are local source changes deployed to
  AV1 only; no npm installer release or source commit was published for them.

## Google Play submission completed — September 21, 2026

This section supersedes all earlier Google submission prerequisites above.

- Clicked **Submit 14 changes for review** and confirmed **Send changes for
  review**. Google visibly changed the publishing overview to **Changes in
  review**, with the production release `LePan 0.1.5 (7)` included.
- Google's automatic quick checks were still running when submission was
  accepted. The page states that changes go onward for review when those checks
  complete successfully. This is submission confirmation, not approval.
- Managed publishing is off. The production release is configured for full
  rollout after approval in all 176 listed countries/regions plus Rest of World.
- Saved reviewer access privately in Google's Sign in details form. A compact
  JSON identity and precise paste instructions fit its 500-character field.
  The JSON retains every field required by the Android invitation parser; no
  credential was published on the public website. Optional sharing of these
  credentials for feedback testing on Google/trusted partner devices is off.
- Saved target audience 18+, consistent with the existing privacy policy.
  The optional block on under-18 users was not enabled. An audience preference
  question was offered; no reply had arrived before proceeding on this stated
  assumption.
- Completed Data Safety: name, user IDs, device IDs, security-related app
  interactions, optional profile content, files/documents, photos/videos, all
  three audio categories, and optional precise photo-location metadata.
  Declared non-ephemeral processing, appropriate functionality/account/security
  purposes, and no non-exempt third-party sharing. All-data-in-transit encryption
  remains **No** because some routes use HTTP. Deletion URLs remain the public
  LePan deletion page.
- Completed photo/video permission explanations for ongoing, opt-in automatic
  backup. Declared advertising ID **No** after checking source and merged
  manifests. The media-permission and advertising-ID blockers were resolved.
- Removed the English screenshots showing obsolete LeDrive branding and an
  untranslated backup status. The two accurate English screenshots remain;
  the Chinese screenshots and LePan feature graphic are preserved.
- Release validation had no errors. Non-blocking warnings concerned missing
  deobfuscation/debug-symbol files; the release does not enable R8 obfuscation.
- Rebuilt and deployed the dedicated review identity service with no-expiry
  support; normal invitations still expire. Invitation cleanup preserves only
  explicitly flagged no-expiry review invitations. Repeated live commissioning
  confirmed independent iOS/Android device access and readable Files/Backups.
  Updated both Desktop reviewer files. No test suites were run.
- Apple submission remains outstanding and was not changed by this Google task.

Submission status:
https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing

## Apple submission completed — September 21, 2026, 23:19 Asia/Taipei

This section supersedes the earlier outstanding Apple prerequisites.

- App Store Connect accepted **LePan 0.7.25 (34)** and visibly reported
  **1 Item Submitted** and **Waiting for Review**. This is not approval.
- Submission ID: `861aedb5-1931-48c1-bd4c-2b3bee6c0d22`.
- App ID `6814447480`; bundle ID `uk.inoku.lifedrive`. English and Simplified
  Chinese names remain LePan; Traditional Chinese remains 乐盘.
- Completed English, Simplified Chinese and Traditional Chinese descriptions,
  keywords, support/marketing links and localized privacy policy URLs.
- Published the explicitly authorized privacy declaration: name, precise photo
  location metadata, photos/videos, audio, other user content, user ID, device
  ID and product interaction; app functionality, linked to the user, no tracking.
- Free pricing and all 175 available Apple territories configured. Existing
  automatic release after approval retained. User-completed age rating retained.
- Uploaded three iPhone screenshots from the existing minipc-paired iOS 26.5
  simulator, resized from 1206×2622 to 1284×2778 with user authorization.
  Uploaded one native 2064×2752 iPad screenshot. Chinese listings inherit them.
- Attached `LePan-App-Review-Access.zip`, containing the private reusable
  review identity and full guide. Saved detailed sign-in and feature-review
  instructions in App Review Notes plus the user-supplied private contact.
  Never add the identity or ZIP to source control or public hosting.
- Build 34 replaces LeDrive display text with LePan, adds support/privacy/data
  removal links, and avoids administrator-only storage requests for ordinary
  review accounts. Signed simulator commissioning on iPad confirmed pairing to
  AV1, creating a sample folder and opening Settings without an admin error.
- Release archive and App Store upload succeeded. Apple processing completed;
  export-compliance answer reflects Apple OS-provided cryptography only.
- Updated the public support/privacy/deletion website for both iOS and Android
  in `cfa532/lepan` commit `5ea2849`; live privacy content was verified.
- Static diff validation passed; no test suites were run. Existing unrelated
  working-tree changes were preserved. No npm installer release was performed.

Submission details:
https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/861aedb5-1931-48c1-bd4c-2b3bee6c0d22

Local release archive: `/private/tmp/LePan-store-20260921-34.xcarchive`.
Upload log: `/private/tmp/lepan-store-upload-34.log`.
Screenshot upload folders: `/private/tmp/lepan-apple-screenshots/iphone/` and
`/private/tmp/lepan-apple-screenshots/ipad/`.
