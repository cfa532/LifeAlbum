# LePan China Android store submission

Status: the amendment order 2034870202277 passed review — the Android platform
is now covered by App filing **京ICP备2026073601号-2A** (App name LePan乐盘).
The first store build is **0.1.34 (versionCode 37)**, built from HEAD with the
china flavor (no self-updater, consent gate, Simplified Chinese label
LePan乐盘). Signed by the user on 2026-11-09 with the release keystore;
verified fingerprint match against the filing (SHA-256
`460c8d3d…2d5844`, MD5 `985bd5ef…e77f44`): signed APK at
`/private/tmp/LePan-china-0.1.34-37.apk`. Next: store submissions (Tencent
应用宝 account registration first, then Huawei and Xiaomi).

Nothing has been submitted to Xiaomi, Tencent or Huawei yet.
This is the procedure and checklist; record actual submission IDs at the bottom
when they exist. Store submissions are public actions: submit only when the user
asks, and show new release notes first.

## What changed in the app for these stores

- New `china` Gradle flavor (`distribution` dimension), version series starting
  at `versionCode 37` / `versionName 0.1.28`. It carries no self-updater —
  mainland stores forbid non-store update channels — by using the same no-op
  `AppUpdater` approach as the `googlePlay` flavor (`app/src/china/`). The
  update section in Settings hides itself because `appUpdater.supported` is
  false.
- First-launch privacy consent screen (`ui/PrivacyConsent.kt`, gated in
  `MainActivity`): nothing — no upload, discovery, permission request or
  completed-update handoff — runs until the user agrees. On first launch no
  identity exists, so the app is inert before the choice. The screen links to
  `https://lepan.org.cn/privacy` for Simplified Chinese and to
  `https://lepan.org/privacy` otherwise. Store privacy review (工信部要求)
  expects exactly this gate.
- `targetSdk 36`, permissions limited to INTERNET, a data-sync foreground
  service, network state, camera (QR pairing), media read and notifications.
  The `REQUEST_INSTALL_PACKAGES` permission exists only in the `direct` flavor.

## Order of operations

These steps have hard dependencies; do not reorder them.

### 1. Release signing key (user, own terminal)

The current `direct` channel is signed with the Android debug certificate. That
was acceptable with no external users, but store review expects a real release
certificate, and the App 备案 records its fingerprint. Switch now, while the
only installed base is the developer's own test devices (they must uninstall and
reinstall once — Android rejects updates across different signatures).

The passphrase is the user's; it is never typed, stored or printed by an agent
or a script, and the keystore never enters the repository. Generate on this
machine:

```sh
keytool -genkeypair -v \
  -keystore ~/Documents/Keys/lepan-release.keystore \
  -alias lepan -keyalg RSA -keysize 4096 -validity 10950
```

Back the file up offline; losing it means re-filing the 备案 with a new
fingerprint. The key was created on 2026-10-30 (CN=tomas hongo, OU=LeDrive,
O=Leither, L=Chicago, ST=Illinois, C=US, RSA 4096, valid to 2056-10-22):

```text
MD5:    985bd5ef148312b41535c3fbe5e77f44
SHA1:   DA:FC:50:18:B6:5D:BF:EC:90:31:E5:42:CA:63:D7:D0:A7:9E:1E:CF
SHA256: 46:0C:8D:3D:E4:41:42:42:ED:A8:0A:AE:2E:1D:B6:62:53:E2:C9:3B:CF:72:6A:A4:FD:F3:73:2D:30:2D:58:44
```

Current JDK keytool versions no longer print the MD5 fingerprint, which the
App 备案 form asks for. Get it with (password entered interactively; the
digest is of the DER certificate, matching `apksigner`):

```sh
keytool -exportcert -keystore ~/Documents/Keys/lepan-release.keystore -alias lepan \
  | openssl dgst -md5
```

The same MD5 can later be read without any password from a signed APK via
`apksigner verify --print-certs`.

### 2. App 备案 (user, Aliyun console)

In the Aliyun ICP console, under the existing 主体 (京ICP备2026073601), add an
**App 备案** with:

| Field | Value |
|---|---|
| App name | LePan乐盘 (must match the store listing name) |
| Platform | Android |
| Package name | `uk.inoku.lifedrive` |
| Certificate fingerprint | MD5 / SHA-256 of the **release** key from step 1 |
| Category | 工具 |
| Service description | 个人文件同步备份工具，文件存储在用户自有设备/节点，不含平台托管存储 |

Name availability, checked 2026-10-30: the bare name 乐盘 is already taken on
Tencent (com.yunqihui.lepan by 宁波富立科技, active) and Xiaomi (same app,
listing present), and that app's own filing is 浙ICP备2023005921号-2A; its
pinyin identity is also "lepan", so a bare "LePan" name would collide in
searches. The exact combined name **LePan乐盘** has no conflicting listing on
any of the three stores, and the `china` flavor overrides the Simplified
Chinese launcher label to match it
(`app/src/china/res/values-b+zh+Hans/strings.xml`). If a store rejects it as
confusing despite the exact-name match, fall back to a descriptive name such
as 乐盘私有云 and update the filing accordingly.

Wait for the filing number before store submission; every mainland store asks
for it in the listing form. The iOS platform entry under this 主体 was already
filed on 2026-10-23 with bundle ID `uk.inoku.lifedrive`; Android joins that
same filing as a platform amendment, which is why a separate Android filing
was rejected as a duplicate.

### 3. Store developer accounts (user)

Register a developer account at each console — 小米开放平台, 腾讯开放平台
(应用宝), 华为开发者联盟 — under the same individual identity as the ICP filing.

| Store | Entry | Personal account |
|---|---|---|
| 腾讯应用宝 | https://open.android.myapp.com | free, most lenient; start here |
| 华为 | https://developer.huawei.com (AGC included) | free; some advanced services are enterprise-only, none needed here |
| 小米 | https://dev.mi.com | free, but Xiaomi tightened individual-developer listings (late-2024 reports); if individual submission is refused, publish on Tencent and Huawei first and revisit Xiaomi (individual-business or company account) later |

Prepare: the same identity document used for the ICP filing, phone number,
face verification, and one consistent developer display name across all three
stores. Some stores ask for 软件著作权 or a copyright undertaking letter
(版权承诺函) when 软著 is absent. Decide whether to file 软著 or use the
承诺函 per store. Store sign-ins are the user's; agents never receive store
credentials or one-time codes. Record the developer IDs below when approved.

### 4. Build and sign

From `apps/lifedrive-android`:

```sh
./gradlew :app:assembleChinaRelease
zipalign -p -f 4 app/build/outputs/apk/china/release/app-china-release-unsigned.apk \
  /private/tmp/LePan-china-release-aligned.apk
apksigner sign --ks ~/Documents/Keys/lepan-release.keystore \
  --out /private/tmp/LePan-china-<version>.apk /private/tmp/LePan-china-release-aligned.apk
apksigner verify --print-certs /private/tmp/LePan-china-<version>.apk
```

The printed SHA-256 must equal the value filed in step 2. Signing happens in
the user's terminal; the agent never handles the passphrase.

### 5. Listing material

Drafted 2026-10-30, shared by all three stores (each console's field limits
differ slightly; trim per store as needed). The name is **LePan乐盘**
everywhere, matching the filing and the launcher label.

Form values:

- Name: LePan乐盘; category: 工具 / 文件管理
- One-line summary: 文件保存在自己设备上的私人云盘
- Keywords: 私人云盘,文件管理,照片备份,文件同步,文件分享,NAS
- Privacy policy: `https://lepan.org.cn/privacy` (ICP-filed domain, fast in
  mainland; the store forms expect a reachable Chinese page)
- Support: `https://lepan.org.cn/support`
- 备案号: from step 2
- Contact mailbox: `cfa532@yahoo.com`
- Website: `https://lepan.org.cn/`

Description (详细描述):

> LePan乐盘把你自己家里的电脑变成私人存储——文件保存在你自己的设备上，不依赖任何网盘服务商，没有会员和容量订阅。
>
> 【核心功能】
> · 文件随身携带：手机、电脑、浏览器随时访问家里电脑上的文件
> · 照片自动备份：手机拍摄的照片自动同步保存
> · 多设备同步：已同步的文件夹在设备间保持一致
> · 分享链接：把文件或文件夹分享给任何人，可设置密码，接收方无需安装应用
> · 扫码配对：手机扫一下，浏览器立即接入你的文件盘
> · 网络硬盘访问：支持连接 NAS 等 SMB 共享，在手机上浏览、播放
>
> 【为什么选择乐盘】
> · 文件始终保存在你自己的设备上，不经第三方托管
> · 容量取决于你的硬盘，没有订阅费用
> · 支持局域网直连，在家访问更快
>
> 【使用说明】
> 需要一台保持开机联网的电脑运行节点软件（官网免费下载），首次使用在手机上完成配对即可。详见官网帮助中心。

Release notes for 0.1.28 (confirm against the actual changes before
submitting):

> 新增首次启动隐私政策同意流程；性能与稳定性优化。

Review notes (审核备注):

> 本应用没有注册账号体系。首次启动会展示隐私政策同意页。完整功能需要用户自己的电脑节点；无节点时可以浏览配对引导界面。帮助文档：https://lepan.org.cn/support

Assets:

- Icon: `apps/lepan-site/assets/icon.png` (1024×1024; export 512×512 with
  `sips -z 512 512` where a store asks for exactly 512).
- Screenshots: the eight Chinese-UI phone screenshots in
  `apps/lepan-site/assets/screens/` (540×1104/1082, no status bar). They meet
  应用宝's 480px minimum; 小米/华为 prefer 1080-wide, so re-capture at higher
  resolution when convenient. They show the developer's own file names.
- The Google Play feature graphic is English-only and not needed by these
  stores.

### 6. Per-release routine

Bump the `china` flavor `versionCode`/`versionName` in
`apps/lifedrive-android/app/build.gradle.kts`, rebuild and re-sign as above,
upload to each store console, and let the stores deliver updates. The `direct`
channel keeps its own series and its self-updater.

## Submission record

- 2026-11-09: Tencent 应用宝 developer qualification approved, developer ID
  `7082452536054699009` (individual). App submission in progress.
- 2026-11-09: Tencent 应用宝 app 1112544198 (LePan乐盘) SUBMITTED for review,
  APK 0.1.34 (versionCode 37). Console shows 「您的应用上架申请正在审核中」 and
  隐私合规「检测中」. Console quirks recorded during submission:
  - Basic-info attachments live only in page state until a successful save;
    never reload or re-enter the edit page between uploading and saving.
  - Unchecking release terminals (车载端/PC/平板/其它) makes 保存 pop a
    「发布终端修改确认」dialog; the save only fires after confirming it.
  - The 电子版权证书 slot verifies a real XML-based e-copyright certificate
    (uploading a 承诺函 PDF fails with error 4043 「电子版权不合法-无法读取xml
    数据」). The accepted path for an individual developer without 软著 is the
    signed 应用发布承诺函 photo (JPG) in 计算机软件著作权证书; the signed
    photo is `~/Desktop/IMG_3361.jpg` (compressed copy
    `/tmp/lepan-chengnuohu.jpg`).
  - 特殊行业资质评估 must be answered (LePan: 我的应用不包含上述特殊功能)
    before save passes.
  - Attachments uploaded by direct DOM injection of the hidden file inputs
    (DataTransfer + change event) work; synthetic clicks on antd radios/
    checkboxes do not (use real Playwright clicks).
  - A duplicate empty draft app 1112542312 exists; no console delete entry
    found on the list card. Ignore or remove via 工单 later.
- 2026-11-09: Huawei account (mainland, 方超, phone 186******47, verified)
  logged in through the in-app browser and the HDC console (AppGallery Connect
  renamed to HarmonyOS 开发者中心) inspected. **New-app creation only offers
  HarmonyOS应用 (HAP/.app) and 元服务 — there is no Android APK path for new
  apps.** Since HarmonyOS NEXT dropped AOSP, AppGallery accepts new listings
  only as native ArkTS HarmonyOS apps; existing Android apps can keep
  updating, but LePan cannot be listed without a full HarmonyOS port.
  Huawei submission is therefore blocked for the china flavor APK; Huawei is
  skipped unless a HarmonyOS port is ever built. (An unrelated old draft
  HarmonyOS app `browser.leither.com` (HWB) exists in the console.)
- 2026-11-09: Xiaomi account (方超, user 164603590) logged in. The developer
  registration flow (dev.mi.com/xiaomihyperos/console/developer) was started:
  the platform agreements were signed (step 1), and step 2 基础信息填写 shows
  账户类型 offers only 企业开发者 with 企业组织类型 limited to
  企业/政府/事业单位/港澳台企业/其他组织 — **no individual developer type
  exists anymore**. The user confirmed and stopped the attempt; registration
  left unfinished at step 2 (nothing submitted, no 人工审核 triggered).
  Xiaomi is blocked for the individual identity; revisiting requires an
  enterprise entity (or a future policy change). With Huawei also blocked
  (HarmonyOS-only for new apps), mainland Android distribution for LePan
  rests on 应用宝 alone.
- 2026-11-10: 应用宝 REJECTED the first submission with four findings:
  (1) 体验问题 — reviewer saw the unconnected state and asked for an online +
  offline screen-recording video, reading the node requirement as external
  hardware; (2) 隐私政策 lacked a concrete operator/developer entity;
  (3) missing 软著; (4) the resident privacy entry in Settings opened the
  English site. Fixes: entity statement added to all four privacy pages and
  deployed (release `20261110-222217-entity`); SettingsScreens.kt links made
  language-aware (zh-Hans → lepan.org.cn); china flavor bumped to 0.1.35(38),
  signed, uploaded, and the app RESUBMITTED (审核中 again, 隐私合规「未发现风险」
  from the first round's scan). No 软著 provided per the developer's decision;
  the signed 承诺函 photo stays in the copyright slot. A reviewer guide with a
  dedicated no-expiry review identity is published at
  https://lepan.org.cn/review/ (page + `LePan-Review.identity.json`, device
  `S6zbtCyRgDwluDxDyqZgN0_gbbD` "YingYongBao Review" on the Shanghai
  household). The console exposes no 审核备注 field and the 工单系统 only
  offers structural requests, so the guide link has no in-console delivery
  channel; options are e-mailing the review contact or appending it to the
  (public) 版本特性说明 on a future resubmission.
- 2026-11-10: sent the reviewer-guide e-mail to yybcomplain@tencent.com from
  cfa532@icloud.com (user-authorized; Mail.app cannot set a Reply-To header,
  so the body names cfa532@qq.com and 18601125347 as the reply channels).
  Subject: 「LePan乐盘(1112544198) 上架审核测试说明——演示节点与审核身份文件」;
  body links https://lepan.org.cn/review/ and summarizes all four rejection
  fixes.
- 2026-11-11: second submission REJECTED (18:32) with a single finding:
  【隐私检测问题】隐私政策内容缺少【传感器信息】— the scan report used was
  generated 2026-11-10 23:09, before the sensor/MAC disclosure went live at
  14:36 on 2026-11-11. Notably the 体验问题/外设 finding did NOT recur; the
  tester instructions in 版本特性说明 satisfied the reviewer. Resubmitted
  unchanged the same evening (审核中); the fresh privacy scan should fetch the
  updated https://lepan.org.cn/privacy and pass.
- 2026-11-12: third submission REJECTED — single finding: 隐私政策缺少【剪切板信息】
  disclosure. The scan (2026-11-11 18:50) confirmed the sensor fix PASSED; the
  only detected behavior left is `ClipboardManager.setPrimaryClip` (user-tapped
  copy of share links / node IDs; no background reads). Added a clipboard
  bullet to all four privacy pages and deployed release
  `20261112-191522-clipboard` to lepan.org.cn; resubmitted unchanged (fourth
  submission, 审核中). The global lepan.org pages carry the same wording in the
  repo and follow the site's own deploy.
- 2026-11-13: **上架成功。** The fourth submission passed review — the
  clipboard disclosure cleared the last privacy finding (隐私合规「未发现风险」,
  all 28 checks green) — and LePan乐盘 0.1.35 (38) is LIVE on 应用宝:
  https://sj.qq.com/appdetail/uk.inoku.lifedrive. The Mainland mirror's store
  button now points there instead of Google Play (build.py rewrites the link
  and the 无法使用 Google Play note for the mirror only; global lepan.org
  keeps Google Play), deployed as release `20261113-144246-yyb`.
- Pending: store-update routine for future china releases (bump china flavor,
  sign, upload a new version through 申请上架); Mate30 tester-import test and
  demo-drive content whenever needed.
- 2026-11-17 to 11-28: Apple China-mainland compliance for the iOS app
  (6814447480), all three items now closed. AIGC Services Declaration:
  Active, "No" (no AI chatbots/generation features). Security Assessment:
  Active, "No" (no E2E-encrypted IM — the WeChat chat backup is a read-only
  personal archive — and no AIGC distribution). ICP Filing Number submitted
  and accepted after the app name alignment: MIIT matching compares the LIVE
  primary store name, so release 0.7.33 first renamed the app globally to
  LePan乐盘 (English/primary name; zh-Hans LePan乐盘, zh-Hant LePan樂盤, ja
  LePan; primary language stays English U.S. — this ASC build exposes no
  primary-language switch), then the compliance form accepted
  京ICP备2026073601号-2A (submitted by the developer in their own browser
  session after ASC login stopped working in the automation browser).
- 2026-11-28: with the next iOS version (0.7.34+), the English/primary name
  reverts to "LePan" (developer edited in ASC; zh-Hans stays LePan乐盘 to
  match the MIIT filing, zh-Hant LePan樂盤, ja LePan). Open question to watch
  at that submission: if Apple's ICP validation compares the primary name
  rather than the zh-Hans name, the MIIT-mismatch error will return — the fix
  is reverting the English name to LePan乐盘; the stored ICP number itself is
  unaffected. Agreed fallback if rejected again on the
  体验问题: the developer imports the identity file on the Mate30 personally
  (`~/Desktop/lepan-tester-20261110.identity.json`, or the review identity
  from https://lepan.org.cn/review/), records connected + offline screen
  videos, and uploads them with the next resubmission.
- 2026-11-28: first run of the 应用宝 store-update routine (sixth submission
  overall). New version **0.1.36 (versionCode 39)** built from main `7e9a0dc`
  (everything through the 0.1.39 Play/direct release plus the WeChat-notes
  cards commit) in a detached worktree; the china flavor version had been
  staged since `658d64a` (2026-11-12), so no source change was needed. Signed
  by the developer: `/private/tmp/LePan-china-0.1.36-39.apk`, SHA-256
  `6df36fb1a448676fe44af64c442f998cfa7cb46a49ea17e71c19b29f45e43131`;
  certificate SHA-256/MD5 match the filing. The console has moved to
  **app.open.qq.com** (open.android.myapp.com no longer resolves at all);
  the update flow is now 申请更新 → 修改 on that console. The APK is
  arm64-only, so it went to the 64位安装包 slot and the 32位槽 was set to
  不上传 (matching the Google Play arm64-only decision); the console accepted
  版本标识 39 in the 64-bit slot. 版本特性说明 keeps the proven
  【审核测试方法】 text and replaces the old 【应用简介】 with a 【本次更新】
  list (436/500 chars). Submit required developer phone-SMS verification
  (code entered by the developer in the browser). Status after submit:
  「您的应用更新申请正在审核中」with a 撤回 button, 隐私合规「检测中」.
  Console quirks this round: the in-app-browser file chooser is unsupported
  and `python3 -m http.server` sends no CORS headers — serving the APK from
  a loopback server that adds `Access-Control-Allow-Origin: *` and injecting
  it into the hidden file input via DataTransfer + change event works; a page
  re-render resets the 64-bit upload radio UI even though the uploaded
  package card survives — always verify the card (版本标识 39) before
  submitting; Playwright clicks on the antd radios time out while the page is
  re-rendering — CUA coordinate clicks (after scrollIntoView) work reliably.
- 2026-12-01: the 0.1.36 (39) update PASSED review with no rejection round —
  the store page https://sj.qq.com/appdetail/uk.inoku.lifedrive shows V0.1.36
  dated 2026-12-01 (human review took about two days).
- 2026-12-31: seventh submission — **0.1.45 (versionCode 48)** built from
  main `56121353` plus the china bump, carrying everything since 0.1.36
  (the 0.1.37–0.1.44 Play/direct line and after: VLC-based video playback
  with node-side MP4 conversion, the unified copy/move folder sheet,
  chat-backup robustness, upload-link drops and queued deliveries, modified
  dates in file lists, keep-screen-awake video, reconnect/retry, 8 GB cache
  management, Gradle/AGP/Kotlin/API 37.1 toolchain update). An MPG/VOB
  playback gap was found while preparing this release and fixed in the same
  pass: the MPEG-PS family (mpg/mpeg/vob) was missing from all seven
  extension gates (Android playsWithVlc and mime, iOS VLC routing, kind and
  mime, web unsupportedBrowserVideo and fileKind, server kindOf — which also
  lacked wmv — and identity convertDemuxers, `.mpg`/`.mpeg`→mpeg,
  `.vob`→dvd); the fix is in this build. Signed APK
  `/private/tmp/LePan-china-0.1.45-48.apk`, SHA-256
  `3c9dc13316ac653764c3f62a682342bd0f8b629f0d64333a7c8bfab88129c4d8`,
  67,893,960 bytes (the bundled VLC libraries grew it from 11.65M to
  64.75M; the 65 MB loopback-CORS upload took about 20 seconds). Same
  console routine (申请更新 → 修改, 64-bit slot, 32-bit 不上传, notes 432/500
  keeping the proven 【审核测试方法】 block, SDK self-check, phone-SMS
  verification). Status: 审核中, 隐私合规「检测中」. Node-side conversion of
  mpg/vob needs the next identity-service release; older nodes refuse that
  order gracefully while VLC playback works regardless of node age.
