# LePan release — December 26, 2026

Source: `75980f88` plus the version changes. Android Play and direct are
**0.1.44 (47)**; iOS and its three extensions are **0.7.37 (130)**. The
China-store flavor stays 0.1.36 (39). The only app change since 0.1.43 / 0.7.36
is `75980f88`: files open full screen in Select mode and can be ticked there.

No npm release: nothing under the server, identity service or installer changed
since `lifedrive-v0.7.103` except the server README.

## Release notes

In Select mode, tap a photo or video to view it full screen, then select or
deselect it there. Swipe to the next one and keep selecting.

Approved by the owner in English, Simplified Chinese, Traditional Chinese
(Taiwan and Hong Kong) and Japanese.

## Web client — published

Web-only publish from minipc at `75980f88`: `last` went from 637 to **639**.
Previous files: `deploy-backups/web-select-75980f88.0HAP9p` in the minipc root.

## Direct APK — published

- Version **0.1.44 (47)**, 67,906,254 bytes, SHA-256
  `68e4f2c90387517cef086aa8f357a9ee8d73ca122598e87da1cd01338ecdaeda`,
  certificate `94d9a7dc…268901`, 16 KB aligned.
- CID `QmaTA1eETyYDYyV1muCyQPYNStmrcwBUHoD8xkLLyMU8PW`, package MiMei
  `JddQDJa_hCrWIdWoO6tZ48oJ1Zd`.
- `last` advanced to **641**. Leither was not restarted.
  `android_update_publish` returned `published: true`; `mimei provide` succeeded.
- `android_update_info` reports 0.1.44 (47) on minipc and through
  `drive.lepan.org`; the providers include public `125.229.161.122:8088`.
- `LePan-android.apk` was replaced in the fixed-tag `lepan-android` release of
  `cfa532/lifedrive-installer`; `lifedrive-v0.7.103` is still the latest release.
- Downloads from minipc's public address, GitHub and
  `https://lepan.org/download/LePan.apk` were hashed and match the signed APK.
- The previous APK and manifest are in a `deploy-backups/android-47-20261226.*`
  folder in the minipc root.

## Google Play — in review

- Release 47 (0.1.44) sent for review on December 26 from Publishing overview:
  production, full rollout, all targeted countries, notes in five languages.
  Google's pre-review checks finished the same evening and Publishing overview
  shows the release **in review**. Managed publishing is off, so it goes live
  once approved.
- Supported devices did not change. The only warning is the known one about
  missing native debug symbols.
- Signed bundle: 35,870,830 bytes, SHA-256
  `cbb56ec9581e4cf7aef0345c662930546b79ae93275289ab830fdfd86bbc5ea6`, upload
  certificate `42:B9:90:AF…37:39`, signed and uploaded by the owner.

Unsigned bundle: 35,849,842 bytes, SHA-256
`d4a6cdaf5753147849dc6312695a7d8cc9a041a737d46c208dcee7d6f9197cb3`.

## Apple App Store — replaced by 0.7.38 on December 28

Removed from review before Apple reviewed it; see `LEPAN_RELEASE_2026-12-28.md`.

- Build 0.7.37 (130) uploaded at 19:05 (GMT+8). The export has the app and all
  three extensions signed `Apple Distribution: Chao Fang (96LBXG78A7)` with
  `get-task-allow=false`.
- 0.7.36 (129) was still Waiting for Review. The owner chose to replace it, so
  it was removed from review (submission
  `b021f78c-954b-402a-90b0-1ddd7a0a88fb`) and never reached the App Store.
- 0.7.37 (130) was submitted at 19:19 (GMT+8), submission
  `00505a01-9c35-49d3-aecc-af643430cdaa`: automatic release, immediate rollout,
  ratings kept. App Store Connect asked no export-compliance question.
- What's New has the new note first, then the three 0.7.36 notes, in English,
  Japanese, Simplified and Traditional Chinese.

## Validation

All three release builds succeeded; versions, signatures and contents were
checked. No tests were run. Select mode was tried in the web demo only: the
Android version was not run on a phone, and the owner chose to publish without
that check.
