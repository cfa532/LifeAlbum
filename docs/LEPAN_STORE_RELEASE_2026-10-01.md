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

## October 2 — build 52 listing fixes

Build 52 adds foreground receipt-change notifications and a coalesced listing
check after receipt imports, so the displayed list can update while its screen
stays open. Automatic listing tasks remain separate from the sync worker and
are canceled on background entry; explicit refreshes retain their existing
lifetime. Notifications received during an in-flight listing are retained for
another marker check. A failed read alone does not schedule another attempt.

The backup browser now requires complete listings before advancing its saved
marker. Older caches are displayed immediately but must be verified once before
being treated as complete. App-originated uploads retain direct row updates
and do not send the extension notification.

Release compilation, signature verification and static diff checks passed.
The build log is `/private/tmp/lepan-listing-fixes-build52.log`. Existing
FilesView weak-capture and AppIntents metadata warnings remain. No tests were
run. Background scheduling, transfer handling and sync-session limits are
unchanged; the previously identified automatic idle-limit risk is outside this
listing-only fix. Build 52 was installed over build 51 on cPhone at the user's
request, preserving app data. Power consumption remains unmeasured. No App
Store submission was made.

## October 2 — build 53 listing lifetime policy

At the user's request, foreground-started Files and backup listing requests may
finish after background entry, whether automatic or manual. Entering background
unregisters receipt notifications and prevents new automatic reads, including
follow-up backup, delivery and device reads. Delayed checks clean up even when
they are skipped in background; returning to foreground does not cancel an
existing automatic listing merely to start another. Identity changes and
explicit superseding user requests retain cancellation.

No background grant, sync-loop, transfer-policy or scheduling change was made.
The earlier automatic idle-limit concern remains outside this listing fix.
Release compilation, signature verification and static diff checks passed;
the log is `/private/tmp/lepan-listing-lifetime-build53.log`. The existing
FilesView weak-capture warning remains. No tests or power measurements were
run, and no App Store submission was made. Build 53 was installed over build 52
on cPhone, preserving app data.

## October 2 — build 55 File Provider anchor loop

Build 54 still showed 6 hours 15 minutes of background time by 13:38 with no new
photos. A USB system log from cPhone identified the cause: not the sync worker
or the Photos extension, but `LifeDriveFileProvider` re-enumerating about 50
times a second (roughly 2,000 enumerations in 42 seconds), each with a keychain
lookup. Every cycle ended in `NSFileProviderError` −1002 (sync anchor expired).

iOS creates a fresh enumerator for most requests. Its `currentSyncAnchor` minted
a random token whenever that enumerator had no in-memory snapshot, so every
anchor query looked like a change; the following `enumerateChanges` from the
stored anchor found a different token on disk, reported it expired, and forced
another full enumeration. The extension source was unchanged since before build
45, so this loop existed in builds 45–54; reinstalling a build in place is one
event that starts it. The build-50 rollback of build 49's listing change was
therefore not what governed power use.

Build 55 names each snapshot by a digest of its sorted contents instead of a
random UUID (`ProviderEnumerator.swift`). An unchanged folder reports the anchor
iOS already holds; a real catalog change still changes the anchor, so changes
from other devices still reach Files. No sync, scheduling, Photos-extension or
listing code changed.

After installation the extension performed one 6-second resync (old random
tokens to digest tokens) and then stayed silent; a second in-place install
produced no File Provider activity in 90 seconds. The Release build and
signature verification passed; the log is
`/private/tmp/lepan-fileprovider-anchor-build55.log`. Build 55 was installed
over build 54 on cPhone, preserving app data. No tests were run, overnight power
use is not yet measured, and no App Store submission was made.

The missing-photo report is covered by the build 51–53 listing work above: the
node already held the photo's original, and the browser showed a stale list.

## October 3 — build 56 submitted

The user withdrew the build 55 submission to include new features. Build
**0.7.26 (56)** was already archived and uploaded successfully at 18:19
Asia/Taipei. It includes fullscreen file information from `00e7325`, the build
number update in `dcd36bb`, and the existing listing, version-display and File
Provider fixes. The working tree was clean at source inspection (`ecfa404`).
The archive log reports success; archive signature verification and static diff
checks passed. No tests or new power measurements were run in this submission.

Build 56 completed processing and was selected for this version. The existing
Apple OS-provided encryption classification, private reviewer attachment and
access instructions were preserved. Release notes were updated in English,
Simplified Chinese and Traditional Chinese. Automatic release to all users
after approval remains selected.

Apple confirmed **Waiting for Review** on **October 3 at 18:49 Asia/Taipei**.
Submission ID: `074f45dd-fcea-45bf-b58b-c75f9b43a24d`. Approval and public release
remain pending. Google Play was not changed during this submission.

[Build 56 submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/074f45dd-fcea-45bf-b58b-c75f9b43a24d)

- Archive: `/private/tmp/LePan-store-0.7.26-56.xcarchive`
- Archive log: `/private/tmp/lepan-store-56-archive.log`
- Upload log: `/private/tmp/lepan-store-56-upload.log`
- Confirmation: `/private/tmp/lepan-apple-review-build56-20261003.png`

## October 3 — Android 0.1.22 (24)

Submitted the `googlePlay` bundle for Android **0.1.22 (24)** to the existing
production track, targeting all 178 configured countries/regions with a full
rollout after approval. Google displays **Changes in review**; automated quick
checks completed and Google confirmed the changes are now in review. Managed publishing remains off.
English, Simplified Chinese, Hong Kong Chinese and Traditional Chinese release
notes describe the new-photo backup trigger, discovery fix, fullscreen file
information and image-memory improvements. Supported devices are unchanged.
The only release-validation warning concerns missing native debug symbols;
the ReTrace mapping is included.

The existing successful production build from source `293a05f` was reused.
The Play bundle was signed with the same upload certificate as version 22 and
its signature was verified. No tests were run.

The **direct** APK was separately published through the official package MiMei
`JddQDJa_hCrWIdWoO6tZ48oJ1Zd` on MiniPC. LifeDrive **0.7.47**, source
`46d2536`, advertises version 24; publication advanced the application `last`
from 242 to 244. The public update-info endpoint and provider list were checked,
and an APK downloaded from the advertised public provider matched the source
APK's byte count, SHA-256 and signing certificate. The signature matches the
previous Mate30 direct APK. Mate30 was still running **0.1.20 (22)** during the
read-only version check; no device installation was performed, leaving update
detection and installation for the user's acceptance check.

- Play bundle: `/private/tmp/LePan-0.1.22-24.aab`
- Direct APK: `/private/tmp/lepan-direct-release-0.1.22-24.apk`
- Direct APK size: 6,288,077 bytes
- SHA-256: `304f8e55e62a17141f9825e9888b34eec115edad4b226224daf23136eb238d81`
- CID: `QmexFFJ3P4JdBqPysnP5Pq2s2RCbk4Hbuu8EeWyV9t4G7G`
- Play confirmation: `/private/tmp/lepan-google-review-0.1.22-24-20261003.png`
- [Google publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing)

The matching LifeDrive **0.7.47** installer release also completed. Private
workflow `37121876146` and trusted npm workflow `37122152009` both succeeded.
npm confirms version and `latest` **0.7.47**, with integrity
`sha512-muXdzN2Ekoma7aYUifZWdNX2+mG7+yr3C93CA+BeTdzYKRhLqbkEnfFYgqgmR6P2WqXIk0de4gIMaKv9/AGyEQ==`.
The non-draft, non-prerelease public release contains exactly the six expected
bootstrap/archive/checksum/Windows/macOS assets. Source tag `lifedrive-v0.7.47`
and source commit `46d2536` are present remotely. No workflow-secret repair was
needed. The pinned server upgrade command is
`npx --yes @inoku/lifedrive@0.7.47 --upgrade`.

[LifeDrive 0.7.47 release](https://github.com/cfa532/lifedrive-installer/releases/tag/lifedrive-v0.7.47)

## October 3 — same-version direct APK localization refresh

At the user's request, rebuilt the `direct` APK from localization commit
`b77044a`, retaining **0.1.22 (24)** and the existing direct signing certificate.
The Android, iOS/extension, and web localization fixes are committed together;
only the Android direct package was published in this refresh. The Apple and
Google Play submissions were not changed.

- APK: `/private/tmp/lepan-localized-direct-0.1.22-24.apk`
- Size: 6,296,269 bytes
- SHA-256: `e147a4e669a7afb1d77dc890e2546bcfab84589d822f7949fb68140983611daa`
- CID: `QmXcQs1bTZzZwRkNw4Yuv7UWC266mN32R7aq6m6nRigizP`
- Package MiMei: `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`
- [Direct APK](http://125.229.161.122:8080/mm/JddQDJa_hCrWIdWoO6tZ48oJ1Zd)

Updated only the Android package metadata on the official publishing node;
application backup advanced `last` from 244 to 246. The public `ver=last`
update-info response advertises the new checksum and size. An APK downloaded
from the public link matched the signed source byte for byte. Its Japanese
update body and button were checked inside the packaged translation asset.
The direct production build and static localization checks passed; no tests or
device installation were run. Background scheduling was not changed.

Devices already on version 24 will not see another automatic update offer;
they can reinstall the refreshed APK. The immutable npm 0.7.47 package and
source tag remain unchanged; this refreshed metadata is in source for the next
installer release. The web localization changes were not deployed here.

## October 3 — localized Apple build 57 and Google build 25 submitted

Built both store packages from source commit `60c6f7f`, including localization
fixes from `b77044a`. Displayed versions remain unchanged: Apple **0.7.26 (57)**
and Google Play **0.1.22 (25)**. The Play-only build-code override leaves the
direct flavor at **0.1.22 (24)**. No background scheduling changes or tests were
part of this release.

Apple build 56 was canceled and confirmed Developer Rejected. Build 57 was
archived, uploaded successfully at 21:33 Asia/Taipei, processed, and selected.
The main app and all three extensions carry version 0.7.26/build 57, and archive
signature verification passed. Existing encryption classification, reviewer
access, and private attachment were preserved. English, Simplified Chinese and
Traditional Chinese release notes now include the localization fixes.

Apple confirmed **Waiting for Review** at **21:51 Asia/Taipei**. Automatic
release to all users after approval remains selected. Submission ID:
`42f3409d-bab4-4bf7-863b-54a8d798c37d`.

- [Apple submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/42f3409d-bab4-4bf7-863b-54a8d798c37d)
- Archive: `/private/tmp/LePan-store-0.7.26-57.xcarchive`
- Archive log: `/private/tmp/lepan-store-57-archive.log`
- Upload log: `/private/tmp/lepan-store-57-upload.log`
- Confirmation: `/private/tmp/lepan-apple-review-build57-20261003.png`

Google build 24 became approved and active while its replacement was being
prepared, so build 25 was submitted as a new production update. Google accepted
the signed bundle and confirmed **Changes in review** after Send changes for
review. Preliminary automated checks were still running at the final status
check; Google will send the changes for review when those checks succeed.
The release targets all 178 configured countries/regions at 100% rollout, with
managed publishing off. Four configured store-language release notes describe
the translation fixes. Device support is unchanged; the only nonblocking
validation warning is missing native debug symbols, with ReTrace mapping
included.

The production bundle build succeeded, its existing upload signature was
verified, and its Japanese translation asset contains the corrected strings.

- [Google publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing)
- Play bundle: `/private/tmp/LePan-0.1.22-25.aab`
- Size: 7,897,710 bytes
- SHA-256: `e8c0f6dae0cad58135b983fe063dce4592117c75bcc8b48373a893bf739bf608`
- Build log: `/private/tmp/lepan-google-25-build.log`
- Confirmation: `/private/tmp/lepan-google-review-0.1.22-25-20261003.png`

Approval and public availability of both replacement builds remain pending.
The direct APK, web deployment and npm release were not changed in this store
resubmission.

## October 6 — Google 0.1.23 (27), direct APK refresh, Apple build 58

All three packages carry the same Android and iOS source changes since the
October 3 builds: the faster binary adaptive upload chunks (0.7.51), the video
playback deadlock fix on Android, node lookup through the single entry page
`http://drive.lepan.org` instead of two hardcoded names, and, on Android,
readable and localized share-link errors.

### Google Play 0.1.23 (27)

Submitted the `googlePlay` bundle as a new production release at 100% across the
existing 178 countries/regions, managed publishing off. Google displayed
**Changes in review**; its automatic quick checks were still finishing at the
last read. The bundle was built with `bundleGooglePlayRelease` and signed with the
same upload certificate as 0.1.22 (SHA-256
`42:B9:90:AF:10:57:F6:2B:14:02:F2:14:BC:C1:F8:87:57:64:FA:AC:9C:8A:15:D2:B7:16:02:77:6B:F2:37:39`,
O=Fireshare, CN=Thomas Hugo), checked against the live build before upload. The
passphrase was typed by the owner; it is not recorded anywhere. The only release
warning is the known one about missing native debug symbols, and no device form
factor loses support. English, Simplified Chinese, Hong Kong Chinese and
Traditional Chinese release notes describe the video fix, faster uploads and
faster, clearer shared-link opening. The live 0.1.22 (25) release was untouched.

- Play bundle: `/private/tmp/LePan-0.1.23-27.aab` (7,899,081 bytes)
- SHA-256: `a6c7702e578f4d21bd0a7231ba635b5e39c9c1ba455e747dae9ea44a471f5773`
- Unsigned bundle: `/private/tmp/LePan-0.1.23-27-unsigned.aab`
- [Google publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing)

### Direct APK 0.1.23 (26), same-version refresh

Rebuilt the `direct` APK from source commit `cccd2e5` and signed it with the
existing direct certificate (the local Android Debug certificate). The version
code is unchanged, so devices already on 26 are not offered it; new installs and
reinstalls get the refreshed package. Only the Android entry of the published
`lifedrive-release.json` was changed, on the official publishing node, followed by
`android_update_publish`, which returned `published: true`. The public
`android_update_info` advertises the new size and checksum, and the APK downloaded
from the public provider is byte-for-byte the signed one.

- Size: 6,296,269 bytes
- SHA-256: `64b3d98c6fc33b197a837558373256e46db1d50bd86c41cd888b859c6135303e`
- CID: `QmXWofquFLWaxT8fWX1D1wHCLe84jgoRRTc8L8RATBQnJC`
- Package MiMei: `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`
- Previous APK kept on the node as `lifeDrive.android-update-26-previous.apk`

### Apple 0.7.26 (58, replaced by 59 below)

Build 57 was still **Waiting for Review** (submitted October 3, 9:51 PM), so at the
owner's request its submission `42f3409d-bab4-4bf7-863b-54a8d798c37d` was
cancelled and replaced. The marketing version is unchanged; the build number went
from 57 to 58 on the app and all three extensions (commit `5e3d2c2`). The Release
archive was exported with `xcodebuild -exportArchive` (App Store Connect upload,
automatic signing) and processed in about fifteen minutes.

Apple held build 58 at **Missing Compliance**. At the owner's direction the App
Encryption Documentation answer is **None of the algorithms mentioned above**: the
app and its extensions use encryption only through Apple's frameworks (CryptoKit
and Security, with HTTPS through URLSession) and bundle no cryptographic library.
Choosing "standard algorithms" instead would have required uploading export
documentation, because the app is available in France. Adding
`ITSAppUsesNonExemptEncryption = NO` to the app's `Info.plist` in a later build
would stop Apple asking this per build; that was not done here.

The two new items (faster, steadier uploads; faster shared-link opening) were added
above the existing notes in English, Simplified Chinese and Traditional Chinese.
Automatic release after approval is unchanged. Apple confirmed **Waiting for
Review** on October 6 at 10:41 AM, with Apple's estimate of up to 48 hours.

- Submission ID: `7402fed3-5cba-4fd6-8dfd-23687dc3d9ab`
- [Apple submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/7402fed3-5cba-4fd6-8dfd-23687dc3d9ab)
- Archive: `/private/tmp/LePan-store-0.7.26-58.xcarchive`
- Upload log: `/private/tmp/lepan-store-58-upload.log`

#### Build 59 replaces build 58

Build 58 was still Waiting for Review when the app's `Info.plist` gained
`ITSAppUsesNonExemptEncryption = false`, which answers Apple's encryption question
for every build instead of leaving each one at Missing Compliance. At the owner's
request build 59 (commit `304c1a6`) replaced it: build 58's submission was
cancelled, 59 was archived and uploaded, and it processed as **Ready to Submit**
without the compliance prompt. The release notes, availability and automatic
release setting were kept. Apple confirmed **Waiting for Review** on October 6 at
11:35 AM. Build 58's place in Apple's queue was lost; its code is otherwise
identical to build 59's.

- Submission ID: `49726785-3894-4a5a-8be8-92a0b5514784` (build 58 was
  `7402fed3-5cba-4fd6-8dfd-23687dc3d9ab`)
- [Apple submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/49726785-3894-4a5a-8be8-92a0b5514784)
- Archive: `/private/tmp/LePan-store-0.7.26-59.xcarchive`
- Upload log: `/private/tmp/lepan-store-59-upload.log`

Approval and public availability of the Google and Apple builds remain pending.
The web client, node and npm releases were not changed by these store submissions.

## October 10 — Apple build 81 and Google Play 0.1.24 (28)

Built from `b453f7e65aa69f9ed52a98ef151a93c8d5c49592` plus the current
uncommitted mobile changes, including shared-drive browsing, QR pairing,
thumbnail improvements and the latest upload presentation/background-transfer
work. Existing worktree changes were preserved. No commit, push, direct APK
publication, device installation or node/npm release was performed.

Production builds and signature verification passed for both platforms;
`git diff --check` passed. No tests were run. Physical-device verification of
the new iOS background-transfer scheduling remains outstanding. All four iOS
targets use **0.7.26 (81)**. Only the Google Play flavor advances to
**0.1.24 (28)**; the direct flavor remains **0.1.23 (26)**.

### Google Play

The owner signed the bundle with the existing Tweet upload key. Signature
verification confirmed the expected Fireshare / Thomas Hugo certificate,
SHA-256 `42:B9:90:AF:10:57:F6:2B:14:02:F2:14:BC:C1:F8:87:57:64:FA:AC:9C:8A:15:D2:B7:16:02:77:6B:F2:37:39`.
Google accepted **28 (0.1.24)** and confirmed **Changes in review** on October 10.
Preliminary automated checks were still running at the final read, with up to
12 minutes remaining; Google sends the change onward when those checks succeed.
Full rollout targets all existing 178 countries/regions, with managed publishing
off. Supported devices are unchanged. The only validation warning is missing
native debug symbols; the ReTrace mapping is included. Release notes were saved
in English, Simplified Chinese, Hong Kong Chinese and Traditional Chinese.

- [Google publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing)
- Signed bundle: `/private/tmp/LePan-0.1.24-28.aab`
- Size: 18,464,652 bytes
- SHA-256: `34d1a4e1b55a6af498e401758617a5b104e97fa72286a9a6696e0b917050e34d`
- Build log: `/private/tmp/lepan-google-28-build.log`
- Confirmation: `/private/tmp/lepan-google-review-0.1.24-28-20261010.jpg`

### Apple App Store

Xcode confirmed upload success at **15:52 Asia/Taipei**. Build 81 processed as
**Ready to Submit**, without a new export-compliance prompt. After the owner's
explicit approval, build 59's pending submission was cancelled, losing its
queue position, and build 81 replaced it. English, Simplified Chinese and
Traditional Chinese release notes were updated while preserving the prior
items. Reviewer access and the private attachment were preserved. Automatic
release to all users after approval remains selected.

Apple confirmed **Waiting for Review** for **0.7.26 (81)** at **15:57 Asia/Taipei**
on October 10. Submission ID: `4ff56d7a-3357-4e11-ae74-fce957f4e921`.
Approval and public availability of both new builds remain pending.

- [Apple submission](https://appstoreconnect.apple.com/apps/6814447480/distribution/reviewsubmissions/details/4ff56d7a-3357-4e11-ae74-fce957f4e921)
- Archive: `/private/tmp/LePan-store-0.7.26-81.xcarchive`
- Archive log: `/private/tmp/lepan-store-81-archive.log`
- Upload log: `/private/tmp/lepan-store-81-upload.log`
- Confirmation: `/private/tmp/lepan-apple-review-build81-20261010.jpg`
- Mobile source hashes: `/private/tmp/lepan-store-20261010-source-sha256.json`
- Submitted release notes: `/private/tmp/lepan-store-20261010-release-notes.json`

### Apple review-status support request

At the owner's request on October 10, sent an App Review Status inquiry through
Apple Developer Support asking for prompt review of version 0.7.26 (81), and
whether any blocker or further information was outstanding. The message
describes the first September 30 submission and subsequent replacement builds,
explicitly acknowledging that replacement resets the review-queue position.
It identifies the current October 10 submission without claiming build 81 has
been waiting since September 30. No private reviewer credential was included.

Apple confirmed receipt with **case ID `102992112096`** and said it would reply
as soon as possible. This is receipt of a support inquiry, not confirmation of
expedited review or app approval.

- Message: `/private/tmp/lepan-apple-support-102992112096-message.txt`
- Confirmation: `/private/tmp/lepan-apple-support-102992112096-20261010.jpg`

### App Store description updated while waiting for review

Added a Shared Drive paragraph to the main App Store descriptions in English,
Simplified Chinese and Traditional Chinese. It describes SMB server discovery
through the node, shared-folder browsing, previews and downloads, and the
read-only access and permission requirements. The existing description text
and release notes were preserved. All three saved descriptions were verified
after reloading the page.

The existing submission `4ff56d7a-3357-4e11-ae74-fce957f4e921` still showed
**Waiting for Review**, with the original October 10 **15:57 Asia/Taipei**
submission time. Build 81 was not withdrawn or resubmitted.

- Descriptions: `/private/tmp/lepan-apple-descriptions-20261010.json`
- Confirmation: `/private/tmp/lepan-apple-shared-drive-description-20261010.jpg`

### Google Play full descriptions saved, submission deferred

Added Shared Drive access to the default listing's full descriptions in English
(en-US), Simplified Chinese (zh-CN), Traditional Chinese (zh-TW), and Hong Kong
Chinese (zh-HK). The additions describe SMB discovery through the node,
shared-folder browsing, previews, downloads, and read-only access requirements.
Other description text, short descriptions and graphics were preserved.

Google confirmed all four changes were saved and ready to send for review.
Attempting submission displayed: “Sending this now will cancel and restart
this review, which adds to your wait time.” Cancelled that dialog; the text
changes remain **not yet submitted**, while build **28 (0.1.24)** remains
**in review**. Owner choice is pending before restarting that review.

- Descriptions: `/private/tmp/lepan-google-shared-drive-descriptions-20261010.json`
- Confirmation: `/private/tmp/lepan-google-description-saved-20261010.jpg`
