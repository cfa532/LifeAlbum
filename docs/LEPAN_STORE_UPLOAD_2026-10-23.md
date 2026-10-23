# LePan store uploads — October 23, 2026

Apple **0.7.28 (114)** was uploaded at 10:20 Asia/Shanghai, Delivery UUID
`7ead5f4a-eb29-4913-8a8e-0e481bc882c2`, while **0.7.27 (113)** was already approved
and live. This build carries **no functional change**: its only purpose is to sign the
App Store package with the new distribution certificate so the package users install
matches the iOS App filing (备案) submitted the same morning.

## Why the certificate changed

The previously distributed package was signed with `0DEF31C6…`, the portal's
**Distribution Managed** certificate. That certificate:

- cannot be downloaded from the developer portal (the Download button is disabled);
- has no private key on this Mac, because Xcode Cloud holds it;
- is rotated automatically by Apple — the portal shows an automatic rotation date of
  **2027-03-13**, so its fingerprint would expire long before its 2027-06-11 validity end.

A filing that names it therefore goes stale without anyone touching the project. A
manually created `Apple Distribution` certificate is downloadable, keeps its private key
in the login keychain, and stays valid for the full year.

| | SHA-1 | Subject | Validity | Downloadable |
|---|---|---|---|---|
| Previous | `0DEF31C627864CD47CF642FDC2EA9A57CA0C9A60` | Apple Distribution: Chao Fang (96LBXG78A7), C=TW | 2026-06-11 → 2027-06-11, auto-rotate 2027-03-13 | no (managed) |
| Current | `FBE859ADD859DD1819CD82C9C74E09375C908150` | Apple Distribution: Chao Fang (96LBXG78A7), C=US | 2026-10-22 → 2027-10-22 | yes |

Renew before **2027-10-22**; a renewal issues a new certificate, so the filing must be
amended with the new SHA-1 and public key at the same time.

## Filing values submitted with this build

The iOS App filing took these values on 2026-10-23. Android is not filed yet and will be
added as an amendment, together with its package name, public key and certificate MD5.

- Bundle ID: `uk.inoku.lifedrive`
- Certificate SHA-1: `FBE859ADD859DD1819CD82C9C74E09375C908150`
- Application domain: `lepan.org.cn`
- Public key, base64 SubjectPublicKeyInfo:

```text
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAtPrHHkBAM3qThubr48lYIqfXQ+psXjf8WPJKsQJvPANOOYOjNWlWU7rrbRZJ3OhQ80an5bTLIdbRz4CEm8uWGZwgmgRQFuByliHiIUQEmF/0h8csZTEEAZYb5XGc3boUGtgKA3wrZxhG2AKLL5PF4UnjQDL5BDDdDxFFV8RuOOL3Z+Ac0SybJdflCkNbEnpuRl7B44UsO8a6xGkZnFfFM9gKdAIucLYlSCsH0NtVja3IaJEbdLurgjxoxrqPQ8JPVubxVgQzbglyZFHTGJ/OsgJe+1y9Su4NJfmkbTbutACCWCJl4l41cqn2q57VIoWgQdX16/VQSAvpnhEGV/NybQIDAQAB
```

- Public key, hexadecimal SubjectPublicKeyInfo (588 characters, the form used by the
  filing site):

```text
30820122300d06092a864886f70d01010105000382010f003082010a0282010100b4fac71e4040337a9386e6ebe3c95822a7d743ea6c5e37fc58f24ab1026f3c034e3983a335695653baeb6d1649dce850f346a7e5b4cb21d6d1cf80849bcb96199c209a045016e0729621e2214404985ff487c72c65310401961be5719cddba141ad80a037c2b671846d8028b2f93c5e149e34032f90430dd0f114557c46e38e2f767e01cd12c9b25d7e50a435b127a6e465ec1e3852c3bc6bac469199c57c533d80a74022e70b625482b07d0db558dadc868911b74bbab823c68c6ba8f43c24f56e6f15604336e09726451d3189fceb2025efb5cbd4aee0d25f9a46d36eeb40082582265e25e3572a9f6ab9ed52285a041d5f5ebf550480be99e110657f3726d0203010001
```

Regenerate both from the downloaded certificate:

```bash
openssl x509 -inform der -in distribution.cer -noout -fingerprint -sha1 | sed 's/.*=//; s/://g'
openssl x509 -inform der -in distribution.cer -pubkey -noout | sed '1d;$d' | tr -d '\n'
openssl x509 -inform der -in distribution.cer -pubkey -noout | sed '1d;$d' | tr -d '\n' \
  | base64 -d | xxd -p | tr -d '\n'
```

## Build and verification

The four targets were set to `0.7.28` / `114` before archiving. Apple rejects an upload
whose extensions disagree with the app on either value.

```bash
xcodebuild -project apps/lifedrive-ios/LifeDrive.xcodeproj -scheme LifeDrive \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath /private/tmp/LePan-0.7.28-114.xcarchive -allowProvisioningUpdates archive

xcodebuild -exportArchive -archivePath /private/tmp/LePan-0.7.28-114.xcarchive \
  -exportOptionsPlist /private/tmp/ExportOptions.plist \
  -exportPath /private/tmp/lepan-export-0728 -allowProvisioningUpdates
```

`ExportOptions.plist` used `method=app-store-connect`, `teamID=96LBXG78A7`,
`signingStyle=automatic`, `uploadSymbols=true`, `destination=export`; the package was then
uploaded with `xcrun altool --upload-app`. Xcode's version management advanced the build
number from 113 to 114 during the earlier export of 0.7.27, so this build was authored as
114 from the start.

- Archive: `/private/tmp/LePan-0.7.28-114.xcarchive`
- Export: `/private/tmp/lepan-export-0728/LifeDrive.ipa`, 6,885,632 bytes
- SHA-256: `3303e35669c96224ae466d2f31981dae59f514ce2ef452dcc9100701e709a16a`
- Upload: `xcrun altool --upload-app -f ~/Downloads/LifeDrive.ipa -t ios -u <Apple ID> -p @keychain:AC_PASSWORD`

Checked on the exported package:

| Check | Result |
|---|---|
| App and three extensions | `Apple Distribution: Chao Fang (96LBXG78A7)`, SHA-1 `FBE859…` |
| `get-task-allow` | `false` |
| `beta-reports-active` | `true` |
| Versions | app, files, share, photos all `0.7.28 (114)` |
| Embedded profiles | `iOS Team Store Provisioning Profile`, expiring 2027-10-22 |

## Pitfall: the archive is never distribution-signed under automatic signing

`Signing & Capabilities` pins `Signing Certificate` to `Apple Development`, and `archive`
honours that pin even with `-allowProvisioningUpdates`. The resulting `.xcarchive` reports
`get-task-allow=true` and embeds an `iOS Team Provisioning Profile`. That is not a signal
to re-archive.

The distribution signature appears only during export or upload, when Xcode rebuilds the
Store profiles for the available distribution identity. That export is also what replaced
the four September profiles bound to `0DEF31C6…`; they now carry both certificates. Verify
the exported `.ipa`, not the archive:

```bash
codesign -dvvv Payload/LifeDrive.app | grep Authority
codesign -d --entitlements :- Payload/LifeDrive.app | plutil -p - | grep get-task-allow
```

## Submission

Version `0.7.28` (114) was submitted for review by the owner on 2026-10-23 at about
10:45 Asia/Shanghai; App Store Connect showed Waiting for Review. Submission ID: to be
recorded. Release notes are the maintenance wording ("no functional changes") in English,
Simplified Chinese, Traditional Chinese and Hong Kong Chinese.

0.7.27 remains the live version until this one publishes, so the distributed package keeps
the old certificate until then. Once 0.7.28 publishes, the package users install is signed
with `FBE859…` and matches the filing submitted the same day.


## Android 0.1.25 preparation

Built both release flavors from the current Android source and updated libraries:
Google Play **0.1.25 (32)** and direct **0.1.25 (28)**. Both production builds
and release lint completed successfully; no tests were run. The owner committed
the Android build metadata as `c103b05` during preparation. No agent commit or
push was performed.

The owner signed `/private/tmp/LePan-0.1.25-32.aab`; signature verification
passed and the upload certificate matches the existing Fireshare / Thomas Hugo
SHA-256 `42:B9:90:AF:10:57:F6:2B:14:02:F2:14:BC:C1:F8:87:57:64:FA:AC:9C:8A:15:D2:B7:16:02:77:6B:F2:37:39`.
Bundle size: 17,439,336 bytes; SHA-256:
`baaa581678e0d06a6b3360cd6dbc234a2c9d4291c00eec0ba249b6280b9f1e8a`.

Google Play confirmed the previous **31 (0.1.24)** release is active in all
178 existing countries/regions. Build 32 has been uploaded to a new production
draft, with release notes in English, Japanese and three Chinese locales.
Google's quick checks completed successfully. Validation reports only the
existing missing-native-debug-symbols warning, with ReTrace mapping included
and no loss of supported devices. The release targets 100% in all existing
178 countries/regions, managed publishing off.

The owner completed the final submission. Google Play Publishing overview was
then independently verified to show **Changes in review** for Production /
**32 (0.1.25)** / Start full rollout. Google states “Your changes are now in
review.” Managed publishing remains off, so the approved release will publish
automatically. Approval and public availability remain pending.

[Publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing).
Confirmation: `/private/tmp/lepan-google-build32-in-review-20261023.png`.

### Direct APK deployed

The owner signed the optimized Release APK through Android's existing debug
signing configuration, without entering or changing a keystore password. It is
not debuggable. Signature verification passed with the existing certificate
SHA-256 `94d9a7dc084458ea04e79411820ae61a80cb9143ff1c6b8f59075324c9268901`.

- Signed APK: `/private/tmp/LePan-0.1.25-28.apk`
- Version: **0.1.25 (28)**
- Size: 27,324,340 bytes
- SHA-256: `f392a472974c9cde4b03ce871c2e61f6c5b73f65780d8e9da086fc525dadde24`
- CID: `QmPvEFac5zCk8EXkv2faJEc8vdGa4BXjP2eG6qmRiiC1Sy`
- Package MiMei: `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`
- [Verified public APK](http://125.229.161.122:8088/mm/JddQDJa_hCrWIdWoO6tZ48oJ1Zd)

Backed up the previous APK and manifest on minipc before replacing the fixed
staging package and updating only `androidUpdate`. The existing publisher
completed successfully, and the active `last` manifest advertises the new
metadata. `android_update_publish` confirmed `published: true`. The first
60-second request timed out during checksum work; the subsequent request with
a longer allowance completed successfully. Both the minipc loopback download
and a public download matched the signed APK byte for byte. Public
`android_update_info` confirms the new version, size and SHA-256.

Updated the source release manifest and server README with matching metadata.
The server version remains 0.7.83; no npm release or node installer upgrade was
needed. No Leither service restart was performed. The old public port 8080 no
longer accepts connections; the verified minipc public app port is 8088.
At the owner's subsequent request, installed the verified direct Release APK
on Mate30 (TAS-AN00) using an in-place update on October 23 at 11:51
Asia/Shanghai. Installation returned Success; the installed package reports
versionName 0.1.25 and versionCode 28, with the direct-only package-install
permission declared. Existing app data was preserved. No tests were run.

## Share & receive label refresh

Renamed the displayed `Sharing` label to **Share & receive**, with Simplified
Chinese, Traditional Chinese and Japanese translations. The stable lookup key
is unchanged; the shared catalog and corresponding web, Android and iOS
resources carry the new wording. The destination page title uses the same key.

The direct Release build passed compilation and release lint. The owner signed
it through the existing automatic Android signing configuration. The signed
APK contains the updated translations and matches the existing direct signing
certificate. Installed it in place on Mate30, retaining **0.1.25 (28)** and
existing app data. The installed APK SHA-256 matches
`c6e951b1bd13af8256211578d2a36c91736ef65b73a89aab39b7bc27cae54685`.
This local refresh was not republished to the direct-update package or Google
Play. No tests were run. The full translation exporter remains blocked by
pre-existing missing catalog keys; only the affected label was updated in its
generated resources, preserving other translation entries.

## gen8 current-app content recovery

After the label-only Android refresh, Mate30 showed empty share lists and then
an empty Files page. gen8's native identity service was healthy and its private
journal still held both users' drive/catalog references and four unexpired share
records. No identities, links, or user files were removed or reset.

The fault was on gen8's application-content route: local and advertised `last`
pointed to application version **382**, but its manifest and backend health
requests timed out. Explicit version **380** served immediately. AV1 and minipc
both served version 382 normally. Full synchronization attempts from each
provider stalled; connecting directly to AV1 did not resolve retrieval. At the
owner's explicit approval, `leither-demo` was restarted, but that alone did not
restore current-app reads. The identity service was not restarted.

Recovered the exact public version-382 tree from AV1's HTTP gateway into a
separate temporary directory on gen8. All 49 ordinary files matched their
published leaf CIDs. Leither's directory importer skipped the generated hidden
`.manifest`; imported that file separately, then assembled it into the temporary
Files tree with `files cp` and `files flush`. Required the resulting root CID to
match **`QmX9tgiCkd3Grb3dHhy5zJx7tJfSBUqtHqx1EFqe5UbDJA`** exactly before
considering recovery successful. Recursively pinned that exact root with
`ipfs pin add -r`; the temporary Files path is
`/lepan-app382-exact-pbos0tmy`. No source tag, published version, application MID,
or user-data container was changed.

After restoration, gen8's `last` manifest and backend health both returned
success for server **0.7.83** in approximately 0.1 seconds; the manifest advertises
Android **0.1.25**. The owner then confirmed **both files and share links are
visible again on Mate30**. No Android code change or additional installation was
needed. The morning Node.js update was not established as the cause; the
verified failure was unavailable current-app content on gen8.

### minipc follow-up verification

At the owner's request, checked minipc for the same content-availability fault.
Local and network `last` both point to application version 382. Its current
manifest, explicit-version manifest, direct-CID manifest and backend health all
returned success in approximately 24–30 ms. All 50 published application files,
including `.manifest`, were readable with no failures; the slowest individual
file read took about 30 ms. The current root is recursively pinned, and the
native identity service is active and healthy. No minipc changes or restarts
were needed.

## Google Play 0.1.26 (33) submitted (2026-10-24)

Build 32 (0.1.25) was confirmed Active in 178 countries before this release was
created. `googlePlay` flavor raised to **0.1.26 (33)** (committed with the owner's
"iOS 115" commit); the direct flavor stays 0.1.25 (28). Changes since 32: Share &
receive tab, resumable background downloads and Copy to Files, DNG thumbnails,
backup-recovery and empty-media retry fixes.

The owner signed `/private/tmp/LePan-0.1.26-33.aab` (17,499,131 bytes, SHA-256
`cedd7a4a45ce00d3d57d18c3841da43f56bab1ef9ea2fdd4af5313ec1b4159fb`); its
certificate matched the Fireshare / Thomas Hugo SHA-256 `42:B9:90:AF:…:37:39`.
The owner uploaded it, since the browser tool's 10 MB limit is below its size.
Release notes were entered in English, Japanese and the three Chinese locales
(5 of 5), written only from the Android commits.

**Foreground service declaration.** The new manifest adds `FOREGROUND_SERVICE`,
`FOREGROUND_SERVICE_DATA_SYNC` and WorkManager's `SystemForegroundService`
(`dataSync`), used by `NetworkDownloadWorker` and `FileCopyWorker`. Play blocked
saving until it was declared. The owner gave the declaration (tasks and wording
were theirs) and supplied a demo video: a screen recording of a download, the
foreground notification in the shade, and Share & receive progress. Personal
notifications and live share links were blurred in a copy
(`foreground2-redacted.mp4`) before it was shared by Drive link. The Cancel action
is not visible in the collapsed notification.

Saved with only the known missing-native-debug-symbols warning, 100% rollout,
managed publishing off. At the owner's instruction, **Submit 1 change for review**
was pressed. Publishing overview then read **Changes in review**: Production /
33 (0.1.26) / Start full rollout, with 'Foreground services' declaration updated
and quick checks still running (about 13 minutes remaining). Approval and public
availability remain pending. No tests were run. Not committed.
