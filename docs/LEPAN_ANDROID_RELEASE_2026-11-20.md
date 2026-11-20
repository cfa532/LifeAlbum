# LePan Android release — November 20, 2026

Built from `3bdeb34f540946bcbbd890b7d1e9d343e42edde4` plus the Android version
changes. Google Play and direct are both **0.1.38 (41)**; the China-store flavor
remains 0.1.36 (39). This release includes faster chat opening, chat attachment
grid/list browsing, the grouped sharing form with inline progress and optional
password controls, and folder-share timeout recovery.

## Google Play

- Signed bundle: `/private/tmp/lepan-android-0.1.38-41.bXt20F/LePan-0.1.38-41.aab`,
  11,237,877 bytes, SHA-256
  `ac5d93a32ad22f41ed35bf08cc5c3f32120eef7045b269d6be8da210f918e4fb`.
- The owner signed the bundle with the existing upload key. Signature verification
  passed and the certificate matches the production upload certificate:
  `42:B9:90:AF:10:57:F6:2B:14:02:F2:14:BC:C1:F8:87:57:64:FA:AC:9C:8A:15:D2:B7:16:02:77:6B:F2:37:39`.
- Uploaded with its R8 mapping file. Release notes were saved in en-US, ja-JP,
  zh-CN, zh-HK and zh-TW (5 of 5 languages).
- Production release **41 (0.1.38)**, track release ID **21**, was submitted.
  The [publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing)
  displays **Changes in review**, with preliminary quick checks still running at
  verification. Approval and public availability remain pending.
- Full rollout targets all 178 existing countries/regions and both active
  installations. Managed publishing remains off, so approval publishes it
  automatically.
- The source's arm64-only configuration removes support for 3,132 older device
  models: 1,879 phones, 1,244 tablets, 5 TVs and 4 cars. Play also reports the
  existing missing-native-debug-symbols warning. These were the two release
  warnings; the current two installations remain targeted.
- Submission screenshot:
  `/private/tmp/lepan-android-0.1.38-41.bXt20F/play-submitted.jpg`.

## Direct APK

- Signed release APK:
  `/private/tmp/lepan-android-0.1.38-41.bXt20F/LePan-direct-0.1.38-41.apk`.
- Version: **0.1.38 (41)**; arm64 only, non-debuggable, with 16 KB ZIP alignment
  verified. Size: **12,206,929 bytes**. SHA-256:
  `0a6e159d4a1634519ee1bce4addc6a652e3d1deffd22b4a5d878e1f83d0b8462`.
- Signed by the owner using the existing Android development signing
  configuration. Its certificate matches the published direct APK:
  `94d9a7dc084458ea04e79411820ae61a80cb9143ff1c6b8f59075324c9268901`.
- CID: `QmczWKcNRcntpRMpYPqn8hRdBvtdPq2JtxmcQLGJioPS55`.
  Package MiMei: `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- Discovered minipc's running Leither root as `/mnt/tweet/tweet` and verified its
  live node identity `5TVMyFk-DsUH8n_FeF927OEoZSZ` against the identity service.
  The previous APK and manifest are retained under
  `/mnt/tweet/tweet/deploy-backups/android-41-20261120.4zdsfknr/`.
- Published the updated manifest through the existing publisher script, verified
  that `last` advertises 41 / 0.1.38, received `published: true` from
  `android_update_publish`, and advertised the package with `mimei provide`.
- The complete package served by the node matched the signed APK's size and
  SHA-256. The public provider `125.229.161.122:8088` was independently verified
  as the expected node, advertises the same update metadata, and serves matching
  APK bytes with HTTP 206 range support on the existing Leither port.
- Replaced only `LePan-android.apk` on the fixed-tag
  [direct Android release](https://github.com/cfa532/lifedrive-installer/releases/tag/lepan-android).
  GitHub's asset digest matches the signed APK. Downloading
  [the official APK](https://lepan.org/download/LePan.apk) returned the same full
  checksum and size, with `application/vnd.android.package-archive` content type.
  The website cache lifetime is five minutes.
- The source manifest and server README carry the matching metadata.

## Validation and scope

Google Play and direct release builds, signature checks, APK manifest and
alignment checks, localization synchronization, and `git diff --check` passed.
No tests ran. Raw node publication logs were kept private and shredded after
successful verification.

Only Android distribution and its published update manifest changed. The
LifeDrive server version remains 0.7.96; there was no npm release, identity-service
upgrade, Leither restart, or additional public listener. Other nodes receive
the manifest through ordinary shared-app synchronization. The new identity-side
asynchronous share publisher in the source commit was not deployed by this
Android release; Android retains its older-node timeout-recovery path.

Publication preceded the source commit; no source push accompanied publication.

## Mate30 share-composer refresh

After publication, the Android share composer was redesigned with Material 3
fields, a left-aligned app bar, a file/folder summary, a password switch, and
matching copy/share controls after creation. The section headings and access
explanations were removed; expiry and download-limit hints remain. **Create link**
sits immediately below the controls, aligned with the fields and scrolling with
the form. Both share pages use smaller app-bar and item titles. The confirmation
uses a compact success indicator and presents Copy link and Share side by side
below the link/password content, scrolling with it.

The final device-only direct release APK is
`/private/tmp/lepan-mate30-share-ui.PshejU/LePan-direct-0.1.38-41-share-ui-v4.apk`,
SHA-256 `fd259d019ac1274899257ee3a48a67b208fc15a0f3b7c6f3eb4f0926ddde6239`.
It retains version **0.1.38 (41)** and the existing development certificate.
The direct release build, signature, alignment, localization and whitespace
checks passed. It was installed in place on Mate30 and opened successfully;
the installed APK checksum matches the build. No tests ran.

This UI refresh was installed only on Mate30. It was not published to Google
Play, the direct-download release, or the node update feed; the published
artifact checksums recorded above remain unchanged.
