# LePan iOS release — December 28, 2026

Source: `6041b554` plus the version change. iOS and its three extensions are
**0.7.38 (131)**. The only app change since 0.7.37 (130) is `6041b554`: cached
content is kept until the shared 8 GB limit needs room, then the content that
has gone unopened longest is removed first.

iOS only. The Android side of `6041b554` has not been released: Google Play and
the direct APK stay at 0.1.44 (47). No npm or web release.

## Release notes

New first line, approved by the owner in all four languages:

- English: Photos, videos and files you've opened stay on your device for faster
  viewing. When the 8 GB cache is full, the ones you haven't opened for longest
  are removed first.
- Simplified Chinese: 打开过的照片、视频和文件会保留在设备上，再次查看更快。8 GB 缓存已满时，会先移除最久未打开的内容。
- Traditional Chinese: 開啟過的照片、影片和檔案會保留在裝置上，再次檢視更快。8 GB 快取已滿時，會先移除最久未開啟的內容。
- Japanese: 開いた写真、ビデオ、ファイルはデバイスに残り、次回からすばやく表示できます。8 GBのキャッシュがいっぱいになると、最も長く開いていないものから削除されます。

The four 0.7.37 notes follow it, because 0.7.36 and 0.7.37 never reached the
App Store.

## Apple App Store — Waiting for Review

- Build 0.7.38 (131) uploaded at 11:51 (GMT+8). The export has the app and all
  three extensions signed `Apple Distribution: Chao Fang (96LBXG78A7)` with
  `get-task-allow=false`.
- 0.7.37 (130) was still Waiting for Review. The owner chose to replace it, so
  it was removed from review (submission
  `00505a01-9c35-49d3-aecc-af643430cdaa`) once 131 was Ready to Submit.
- 0.7.38 (131) was submitted at 13:25 (GMT+8), submission
  `f28b5f9d-889f-4ec6-8559-4e4cdd21cbd9`: automatic release, immediate rollout,
  ratings kept, review attachment present. App Store Connect asked no
  export-compliance question.
- The live version is still 0.7.35.
- App Store Connect wants the new age-rating answers (location sharing and
  dating) by January 15, 2027. The owner answers them in App Information.

## Validation

The Release archive and export succeeded; versions and signatures were checked.
No tests were run. The cache change was installed on cPhone and cPhone17 as a
0.7.37 (130) build made before the version change, but its behavior was not
checked on a phone.
