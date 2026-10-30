# LePan China Android store submission

Status: preparation. Nothing has been submitted to Xiaomi, Tencent or Huawei yet.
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
| App name | 乐盘 (must match the store listing name) |
| Platform | Android |
| Package name | `uk.inoku.lifedrive` |
| Certificate fingerprint | MD5 / SHA-256 of the **release** key from step 1 |
| Category | 工具 |
| Service description | 个人文件同步备份工具，文件存储在用户自有设备/节点，不含平台托管存储 |

Wait for the filing number before store submission; every mainland store asks
for it in the listing form. An iOS entry can be added to the same filing later
with just the bundle ID `uk.inoku.lifedrive`.

### 3. Store developer accounts (user)

Register a developer account at each console — 小米开放平台, 腾讯开放平台
(应用宝), 华为开发者联盟 — under the same individual identity as the ICP filing.
Individual accounts can publish tool apps; some stores ask for 软件著作权 or a
copyright undertaking letter (版权承诺函) when 软著 is absent. Decide whether to
file 软著 or use the 承诺函 per store. Store sign-ins are the user's; agents
never receive store credentials or one-time codes.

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

Reuse the Google Play assets where possible: icon, screenshots, and the Chinese
descriptions. Store form values:

- Name: 乐盘; category: 工具 / 文件管理
- Privacy policy: `https://lepan.org.cn/privacy` (ICP-filed domain, fast in
  mainland; the store forms expect a reachable Chinese page)
- Support: `https://lepan.org.cn/support`
- 备案号: from step 2
- Contact mailbox: the project's public support mailbox

Review notes: the app has no account system of its own; a drive lives on the
user's own node and devices. Mention that permission prompts (photos, camera
for QR pairing, notifications) appear only in context after consent.

### 6. Per-release routine

Bump the `china` flavor `versionCode`/`versionName` in
`apps/lifedrive-android/app/build.gradle.kts`, rebuild and re-sign as above,
upload to each store console, and let the stores deliver updates. The `direct`
channel keeps its own series and its self-updater.

## Submission record

(none yet)
