# LePan public website

Public support, privacy, and data-deletion source pages. Do not add credentials,
reviewer invitations, private source, or node configuration to this directory.

## Languages

English pages live in this directory. Translations live in `i18n/<lang>/` with the
same file names and markup: `zh-hans` (Simplified Chinese), `zh-hant` (Traditional
Chinese, Taiwan usage) and `ja` (Japanese). lepan.org serves them at `/zh-hans/`,
`/zh-hant/support`, `/ja/privacy` and so on, and the asset build adds a language menu
and hreflang links to every page. The Shanghai mirror uses `i18n/zh-hans/` as its
Chinese pages. When English text changes, update every language. Use the app's own
labels from `apps/lifedrive-ios/LifeDrive/<lang>.lproj/Localizable.strings`.

## Primary URLs

- https://lepan.org/support
- https://lepan.org/privacy
- https://lepan.org/delete-data

These pages are hosted by Cloudflare Workers Static Assets through
`deploy/inoku-deeplink`. The asset preparation script copies only the homepage, these three
HTML files, `style.css`, and `assets/icon.png` into an ignored build directory.
It rewrites navigation to the canonical URLs and places CSS and the icon under
`/help-assets/`, serving the homepage at `/` and preserving other domain assets.
The Worker redirects `.html` and trailing-slash aliases to the canonical URLs.

From `deploy/inoku-deeplink`, using the repository's installed Wrangler:

```sh
../../apps/inoku-web-demo/node_modules/.bin/wrangler deploy --dry-run
../../apps/inoku-web-demo/node_modules/.bin/wrangler deploy
```

Run these commands from that directory so the custom asset build resolves its
script. The same deployment also includes the download chooser and share-link
routes. Verify the public pages, CSS, icon, and existing routes after publishing.

## Compatibility hosting

The public `cfa532/lepan` repository and GitHub Pages remain available for older
app versions at `https://cfa532.github.io/lepan/`. Publish only this directory's
public website files there, never the private repository. Keep policy content
in sync when it changes. New iOS and Android source links use lepan.org; existing
installed apps retain the older links until their next app update.

## Deployment record

Deployed on 2026-11-10 as Worker version
`ffb1f0da-2ac6-45ce-bf8f-670e4a687fe6`, built with a temporary `npx wrangler`
because the repository's `workerd` binary is still missing for this platform.
Content edits: the homepage lead now reads "in your household" and the
Share & receive slide mentions the request link; the support page pairs the
Linux-or-Mac and Windows-or-Mac options, rewrites the installer and APK
sentences, and prints the whole `--show-qr` command instead of describing it;
command blocks moved from 13.5px to 18px to match guide body text. Simplified
Chinese pages were updated to match. Verified live: the English and Simplified
Chinese homepages and support pages, the 18px stylesheet, privacy, delete-data,
and the download route. The Mainland mirror and GitHub Pages were not touched;
zh-hant and ja still carry the previous wording pending translation.

Deployed on 2026-10-30 as Worker version
`75207cdf-e477-4c72-bb16-65f9603f75f4`: the author credit moved to the last
footer line on all sixteen pages (below the storage note). The Mainland build
is unaffected because it strips the author line; its checksums were rechecked
without redeploying. Earlier the same day, version
`3d881e21-61fe-46ea-af1c-9b91c66437c8`, built with a temporary `npx wrangler`
because the repository's `workerd` binary was missing for this platform, dropped
the footer contact email from all sixteen pages while keeping the author
credit; page-body privacy and deletion-request addresses are unchanged.
Verified live: English, Simplified Chinese, Traditional Chinese, Japanese
homepages, support, privacy, delete-data, and the download route.
Mainland mirror changes are recorded in `deploy/lepan-china/README.md`; this
deploy did not touch the mirror or GitHub Pages.

Deployed on 2026-10-01 as Worker version
`69fb74ca-59fd-4836-83f5-3524736eda79`. The three canonical pages, stylesheet,
and icon were compared with the prepared files. Canonical redirects, the
download chooser, and the Apple association endpoint were also verified.
