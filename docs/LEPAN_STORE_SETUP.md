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

### LeDrive as a second name

The listing title stays **LePan**; LeDrive is carried as searchable text.
Apple rejected `LeDrive` and `Le Drive` as app names on 2026-09-21 (taken), so on
Apple LeDrive can only go in the subtitle and keywords, which change with a new
app version (not done yet). On Google Play, the default `en-US` listing was sent
for review on 2026-11-30 with the short description
“LeDrive: browse files and back up photos to your own Leither storage node.” and
a full description opening “LePan (LeDrive) keeps your files and memories on
storage you control.” Other languages are unchanged. The domain `ledrive.org`
serves share links (see [shared links](LIFEDRIVE_SHARED_LINKS.md)).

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
  [privacy](https://lepan.org/privacy), and
  [data deletion](https://cfa532.github.io/lepan/delete-data.html).
- Canonical iOS privacy-policy URL: `https://lepan.org/privacy`, served through
  Cloudflare Workers Static Assets/CDN. Use this URL in App Store Connect for
  every configured localization. The iOS app's Settings and pairing screen
  already link here; GitHub Pages remains a compatibility host for older apps.
- Apple and Google reviewers use the dedicated AV1 demo service and reusable
  review identity. Keep the identity private and outside source control.
  See the [reviewer guide](LEPAN_APP_REVIEW_INSTRUCTIONS.txt).

## Submission record

Apple version **0.7.26 (57)** was submitted on October 3, 2026 at **21:51
Asia/Taipei** and is **Waiting for Review**. Build 56 was withdrawn to include
the localization fixes. Automatic release to all users after approval remains
selected. Google Play **0.1.22 (25)** was also submitted on October 3 and
displays **Changes in review**, with preliminary automated checks still
running at the final status check. It will roll out to all 178 configured
countries/regions after approval; managed publishing is off. Google build 24
became approved and active before its replacement was submitted.
The refreshed direct **0.1.22 (24)** APK remains published through the official
package link, unchanged by these store submissions. Neither replacement build
is confirmed approved or live. See the [latest release
record](LEPAN_STORE_RELEASE_2026-10-01.md) and the [September 30 record](LEPAN_STORE_RELEASE_2026-09-30.md).
