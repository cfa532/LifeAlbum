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

On October 2, 2026, the user confirmed rejecting Apple version **0.7.26 (49)**
after reporting excessive idle background activity. It was submitted on October 1
at 22:23 Asia/Taipei, replacing the developer-rejected build 46. Build 55 retains
the build 51–53 listing fixes and stops the File Provider's endless
re-enumeration, the measured cause of the idle background activity. It is now
installed on cPhone and
has not been submitted to Apple. As recorded on October 1, Google Play version
**0.1.20 (22)** has **Changes in review**, with preliminary automated checks
running, with automatic release after approval. These are submission
records, not approval or live-release confirmation. See the [latest release
record](LEPAN_STORE_RELEASE_2026-10-01.md) and the [September 30 record](LEPAN_STORE_RELEASE_2026-09-30.md).
