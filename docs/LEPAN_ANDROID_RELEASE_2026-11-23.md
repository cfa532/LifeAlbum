# LePan Android release — November 23, 2026

Built from `6acac071bed9f415f70ae2dc738d23471b54ab04` plus the Android version
changes. Google Play and direct are both **0.1.39 (42)**. This release publishes
the refined share composer and compact confirmation, with Copy link and Share
side by side below the link. The China-store flavor remains 0.1.36 (39).

## Google Play

- Signed bundle:
  `/private/tmp/lepan-android-0.1.39-42.znDBur/LePan-0.1.39-42.aab`.
- Size: **11,255,597 bytes**. SHA-256:
  `25af1f7e3e17cd5aa16a2e3d7a04a45b64247aff0764c9e7f7d8ceec15590774`.
- The owner signed the bundle in Terminal. Signature verification passed with
  the existing Fireshare / Thomas Hugo upload certificate, SHA-256
  `42:B9:90:AF:10:57:F6:2B:14:02:F2:14:BC:C1:F8:87:57:64:FA:AC:9C:8A:15:D2:B7:16:02:77:6B:F2:37:39`.
- Production release **42 (0.1.39)**, track release ID **22**, was submitted.
  The [publishing overview](https://play.google.com/console/u/0/developers/5409025064841357258/app/4972427127281417133/publishing)
  shows **Changes in review**, with preliminary quick checks still running at
  verification. Google approval and public availability remain pending.
- Full rollout targets all existing 178 countries/regions and both active
  installations. Managed publishing remains off. Device support is unchanged
  from build 41; the package remains arm64 only.
- Release notes were saved in en-US, ja-JP, zh-CN, zh-HK and zh-TW. English:

  > Refined sharing screens with clearer controls, a compact confirmation, and
  > Copy link and Share buttons together below the link.

- R8 mapping is attached. The only release warning is the existing missing
  native debug symbols warning.
- Submission receipt:
  `/private/tmp/lepan-android-0.1.39-42.znDBur/play-submitted.jpg`.

## Direct APK and Mate30

- Signed direct release:
  `/private/tmp/lepan-android-0.1.39-42.znDBur/LePan-direct-0.1.39-42.apk`.
- Size: **12,207,369 bytes**. SHA-256:
  `dcbb585a5f39401951f27f843485a32e8b1e107d9ac319e55870b7f266bb4457`.
- The owner signed with the existing Android development signing configuration.
  Certificate SHA-256:
  `94d9a7dc084458ea04e79411820ae61a80cb9143ff1c6b8f59075324c9268901`.
  APK signature verification and 16 KB ZIP alignment passed. The installed
  package is non-debuggable and reports 0.1.39 (42).
- CID: `QmZEcrFykvHCB2mTnZ7gL6VFfH1TmTwHqLRzJ2gfYQBDXg`.
  Package MiMei: `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- Discovered minipc's running Leither directory as `/mnt/tweet/tweet`, verified
  its node identity `5TVMyFk-DsUH8n_FeF927OEoZSZ`, and retained the previous APK
  and manifest in
  `/mnt/tweet/tweet/deploy-backups/android-42-20261123.ide51xpa/`.
- Published only the Android metadata change through the existing publisher.
  Local and advertised app `last` advanced from **577** to **579**; the explicit
  version and `last` manifests match. The node's existing server version stays
  **0.7.96**. `android_update_publish` returned `published: true`, and the package
  was advertised with `mimei provide`. The update feed reports 0.1.39 (42), the
  correct size and checksum, and public provider `125.229.161.122:8088`.
- Independently verified that public provider's node identity, update metadata,
  full APK size and SHA-256, and HTTP 206 byte-range support on the existing
  Leither port. Verification record:
  `/private/tmp/lepan-android-0.1.39-42.znDBur/public-verification.json`.
- Replaced only `LePan-android.apk` in the fixed-tag
  [direct Android release](https://github.com/cfa532/lifedrive-installer/releases/tag/lepan-android).
  GitHub reports the matching size and digest. Downloading
  [the official APK](https://lepan.org/download/LePan.apk) returned matching full
  bytes with `application/vnd.android.package-archive` content type.
- Installed the **direct** flavor in place on Mate30. Its original installation
  date was retained, and its installed APK SHA-256 matches the published build.

## Validation and scope

Both production builds, signature checks, direct APK manifest and alignment
checks, and whitespace validation passed. No tests ran. The successful publisher's
private raw log was shredded.

The source release manifest and server README carry the new Android metadata.
The source server version remains 0.7.97. No server/npm release, identity-service
upgrade, Leither restart, or new public listener accompanied this Android release.
Android publication preceded the source release commit.
