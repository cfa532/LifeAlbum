# LePan iOS resubmission — November 20, 2026

Source: `e438c05d43c0fa41271266980d147cadcbab7b4a` (`Improve chat navigation and attachment galleries`).
The change adds chat navigation arrows, grid/list attachment browsing, simpler chat
menus, and attachment deduplication that prefers the available original. It includes
the matching Android implementation and shared translations.

## Apple 0.7.33 (126)

- Release archive:
  `/private/tmp/lepan-apple-0.7.33-126.ifjK7E/LePan.xcarchive`.
- The app and all three extensions (FileProvider, Share, Photos) were verified as
  0.7.33 (126). `ITSAppUsesNonExemptEncryption = false` is unchanged.
- Uploaded successfully on November 20 with automatic signing, team `96LBXG78A7`,
  `uploadSymbols=true`, and `manageAppVersionAndBuildNumber=false`, under the
  system-first PATH. Xcode reported `Upload succeeded` and `EXPORT SUCCEEDED`.
- TestFlight showed build 126 as **Ready to Submit**. It replaced build 125 in the
  editable 0.7.33 version, and the selection was saved.
- What's New was saved in English, Simplified Chinese, Traditional Chinese, and
  Japanese. English text:

  - Jump to the top or bottom of a chat with the new arrows.
  - Browse chat attachments in grid or list view.
  - Hide duplicate attachment previews when an original is available.
  - Bug fixes.

- The existing review guide, contact information, automatic release policy,
  immediate rollout, and existing ratings were preserved.
- With the owner's explicit approval, `LePan-App-Review-Access.zip` was uploaded to
  Apple App Review. It contains the dedicated AV1 review identity and the existing
  review instructions; no credential was added to the repository. The temporary
  identity file and ZIP were deleted after submission.
- **Submitted November 20, 2026 at 11:53 AM** (App Store Connect displayed time).
  The receipt shows **0.7.33 (126) — Waiting for Review**.
- Submission ID: `06ea00df-ac11-4790-9fda-6fcd4e8be3bd`.
  [App Review receipt](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/06ea00df-ac11-4790-9fda-6fcd4e8be3bd).
- Local receipt screenshot:
  `/private/tmp/lepan-apple-0.7.33-126.ifjK7E/review-submitted.png`.

## Validation

Release archive succeeded. Translation synchronization and `git diff --check`
passed before the source commit. No tests were run, as requested by repository
instructions. No Android store release or source push accompanies this submission.
