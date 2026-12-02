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

Redeployed later on 2026-12-02 as Worker version `39ab3b5f-974a-42a6-88dd-8692070b1776`
(same directory, Wrangler and working-tree state): now that the source
repository is public, the GitHub topic links `cfa532/LifeAlbum` only and says
that LePan's source code is there; the installer, Releases, user-manual and
issue-tracker links are gone. All four languages. Verified live, and the
lepan.org.cn mirror release `20261202-085853-site` was published at the same
time. For about a minute after the deploy, one Cloudflare data center (PDX)
still returned the previous version while another (SJC) returned the new one,
so check more than one request right after publishing.

Redeployed on 2026-12-02 as Worker version `ab35e16f-6ed5-476f-a440-0cd3f8b911ab`
from `deploy/inoku-deeplink` (repository Wrangler 4.92.0), from the working tree
that became the commit after 8c0eb09: the support page's "Learn more as you
need it" section gains a GitHub topic, placed before Troubleshooting, in all
four languages. It links the public `cfa532/lifedrive-installer` repository, its
Releases, its English user manual and its issue tracker. Only the four support
pages changed. Verified live; the lepan.org.cn mirror release
`20261202-002440-site` was published the same day. GitHub Pages were not touched.

Redeployed on 2026-11-30 as Worker version `6e25e724-5670-4b93-82f8-08459c34a25b`
from `deploy/inoku-deeplink` (repository Wrangler 4.92.0): added the
`ledrive.org` custom domain (share/IPFS links and association files; every
other path redirects to lepan.org) and `/.well-known/assetlinks.json` on both
domains. Help pages unchanged. Verified live; Google's Digital Asset Links API
returns three statements for each domain.

Redeployed on 2026-11-17 as Worker version `3db60e04-b2b7-4c43-aae3-b292e0cd1a95`
from `deploy/inoku-deeplink` (repository Wrangler 4.92.0), from 85cd24f: the
support page's "Use LePan away from home" section now describes three levels
(nothing forwarded, the Leither port, the Leither port plus the HTTPS download
port) in all four languages. Verified live on lepan.org, and on lepan.org.cn
(Chinese and English) after the owner published the mirror release the same day.

Redeployed on 2026-11-13 as Worker version `42c33e23-9361-4a68-aa77-06e79077ff25`
from `deploy/inoku-deeplink` (repository Wrangler), from c440181: removed the
application operator/developer entity sentence from the privacy policy in all
four languages; the clipboard disclosure stays. Verified live on lepan.org and
mirrored to lepan.org.cn as release `20261113-145428-entity`.

Redeployed on 2026-11-11 as Worker version
`33e1fb5b-7755-419b-aebc-c46b693d4a86` (same temporary `npx wrangler@4`), from
6d38359: step 5 and the homepage say to forward the TCP port shown in Settings →
Storage → Leither port "to the port of Leither service", not to "the LePan
server". All four languages, verified live.

Redeployed on 2026-11-11 as Worker version
`a7781d29-b7fb-4f4b-b1d5-eaba22faf130` (same temporary `npx wrangler@4`): step 5
starts with "Open the Leither port…" and forwards to "the LePan server" (also on
the homepage); support topics are ordered Add devices and people, Share and
receive, Update LePan, Use your files, Privacy, Troubleshooting. All four
languages, verified live.

Redeployed on 2026-11-11 as Worker version
`f248f5d4-aff6-43e4-ac75-2d153087dc9e` (same temporary `npx wrangler@4`): step 5
and the homepage describe forwarding from outside in ("open the Leither port on
your router and forward it to the LePan computer") without a firewall clause;
Troubleshooting → Can't connect now covers the computer's firewall. All four
languages, verified live.

Redeployed on 2026-11-11 as Worker version
`ba5bfcbb-410a-4014-9632-5c1c9924777a` (same temporary `npx wrangler@4`): the
support topics now start with Update LePan and end with Troubleshooting, and
step 5 is reworded with the forwarding instructions first, then the optional,
home-only note. All four languages, verified live.

Deployed on 2026-11-11 as Worker version
`7519be3d-a239-490b-93cc-4bd5e55a6a27`, built with a temporary `npx wrangler@4`
(the repository's `workerd` binary is still missing for this platform). The
support page gains an optional step 5, "Use LePan away from home": without port
forwarding LePan works on the home network only, which is fine and safer; to
forward, the port is in Settings → Storage → Leither port. The "Use it away from
home" topic is removed and "Update LePan" is its own topic, out of
Troubleshooting. The homepage "Good to know" bullet says the same. All four
languages. Verified live: homepages and support pages in every language, and the
download route. The Mainland mirror and GitHub Pages were not touched.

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
