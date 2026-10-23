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

