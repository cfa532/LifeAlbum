# LePan store naming and setup

Recorded on September 21, 2026. This is the authoritative store-listing naming
configuration for future submissions and marketing updates.

## Store names by language

| Language | Apple App Store | Google Play |
| --- | --- | --- |
| English / default | **LePan** (`en-US`) | **LePan** (`en-US`) |
| Simplified Chinese | **LePan** (`zh-Hans`) | **乐盘** (`zh-CN`) |
| Traditional Chinese | **乐盘** (`zh-Hant`) | **乐盘** (`zh-TW`) |
| Hong Kong Chinese | **乐盘**, using Traditional Chinese | **乐盘** (`zh-HK`) |
| Other languages, including Japanese | **LePan**, using the default listing | **LePan**, using the default listing |

The exact brand spelling **乐盘** is intentional, including in Traditional
Chinese and Hong Kong listings. Do not change it to **樂盤** automatically.
Apple's Simplified Chinese listing deliberately uses **LePan** because Apple
rejected **乐盘** for that locale. Preserve this platform-specific exception.
There is no separate Japanese store localization configured.

Store listing names are separate from installed app labels and supported UI
languages. Do not change bundle/package identifiers or internal LifeDrive
identifiers when updating display names.

## Shared setup

- Free app, with no advertisements or in-app purchases.
- Bundle ID / Android package: `uk.inoku.lifedrive`.
- Apple app ID: `6814447480`; Google Play app ID: `4972427127281417133`.
- Availability: all available countries and regions configured in each store.
- Automatic release after approval is enabled in both stores.
- Public support contact: `cfa532@yahoo.com`.
- [Website](https://cfa532.github.io/lepan/),
  [support](https://cfa532.github.io/lepan/support.html),
  [privacy](https://cfa532.github.io/lepan/privacy.html), and
  [data deletion](https://cfa532.github.io/lepan/delete-data.html).
- Apple and Google reviewers use the dedicated AV1 demo service and reusable
  review identity. Keep the identity private and outside source control.
  See the [reviewer guide](LEPAN_APP_REVIEW_INSTRUCTIONS.txt).

## Submission record

Apple version **0.7.26 (56)** was submitted on October 3, 2026 at **18:49
Asia/Taipei** and is **Waiting for Review**. It replaces the user-withdrawn
build 55 submission and adds fullscreen file information while retaining the
listing fixes, app-version display and File Provider re-enumeration fix.
Automatic release after approval remains selected. On October 3, Google Play
version **0.1.22 (24)** was submitted and displays **Changes in review**, with
preliminary automated checks completed and automatic release after approval.
The direct **0.1.22 (24)** APK is published through LifeDrive **0.7.47**;
Mate30 retains **0.1.20 (22)** for the user's update-detection check. These are submission
records, not approval or live-release confirmation. See the [latest release
record](LEPAN_STORE_RELEASE_2026-10-01.md) and the [September 30 record](LEPAN_STORE_RELEASE_2026-09-30.md).
