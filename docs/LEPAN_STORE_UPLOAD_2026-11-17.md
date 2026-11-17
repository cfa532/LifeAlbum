# LePan store uploads — November 17, 2026

The phone apps were built from `b8eeb11` plus the version bumps below: shares that
never expire or have no download limit (0), share expiry in days on both apps, the
4 GB network-share note, iOS background folder copies, the remembered pairing name,
the photo-sync offer after pairing and the cached profile avatar. No LifeDrive server
release accompanies these builds.

Release notes (owner-approved short feature list), in
`/private/tmp/LePan-store-notes-2026-11-17.txt` (temporary):

- Shares can now never expire and have no download limit (enter 0).
- Set share expiry in days.
- Photo and video sync is offered right after setup.
- Setup remembers your name.
- Faster profile picture loading.
- Bug fixes.

with Simplified Chinese, Traditional Chinese (zh-HK, zh-TW) and Japanese translations.

## Apple 0.7.33 (125) — uploaded, not submitted

The owner asked for an upload only.

- Archive `/private/tmp/LePan-store-0.7.33-125.xcarchive`; the app and all three
  extensions (FileProvider, Share, Photos) read 0.7.33 (125).
- `ITSAppUsesNonExemptEncryption = false` unchanged.
- Exported and uploaded with `xcodebuild -exportArchive` under the system-first PATH,
  `uploadSymbols=true`; "Upload succeeded", so dSYMs went with this build.
- Not added to a version or submitted for review. When it is: create the version in
  App Store Connect, add build 125, enter What's New from the notes file, and check the
  review attachment (a new version starts with an empty one).

## Google Play 0.1.37 (40) — submitted

- Only the `googlePlay` flavor moved to 40 / 0.1.37; `direct` and `china` stay 39.
- Unsigned bundle `/private/tmp/LePan-0.1.37-40-unsigned.aab`, SHA-256
  `47c0b749495655ec3769b60a094075aa4f8e9647f5f943d98a91707b982565b6`; signed by the
  owner to `/private/tmp/LePan-0.1.37-40.aab` (17,970,167 bytes, SHA-256
  `3ebc4e7b914ac6448fbcc0f60872f941beb26ac780e87595b298020314dd4e6b`).
- Upload certificate verified before upload: Fireshare / Thomas Hugo, SHA-256
  `42:B9:90:AF:…:6B:F2:37:39`, the same as the live bundle's.
- The owner uploaded the bundle (over the browser tool's 10 MB limit); notes were
  entered for en-US, ja-JP, zh-CN, zh-HK and zh-TW (5 of 5).
- The only warning was the known missing native debug symbols one; no devices lost.
- Production release 40 (0.1.37), full rollout, sent for review on 2026-11-17; the
  Publishing overview read **Changes in review** while quick checks ran.
