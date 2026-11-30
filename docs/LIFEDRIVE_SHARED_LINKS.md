# LifeDrive shared-file links

## URLs

Direct IPFS file or folder:

```text
https://lepan.org/ipfs/<cid>?name=<url-encoded-filename>&n=<provider-node-id>
```

`name` and `n` are optional for a direct CID. LifeDrive can pin a known CID on
the recipient's paired node without contacting the provider named by `n`.
Leither must still be able to retrieve the blocks from some provider. Without
`name`, the CID is the default filename; the recipient can edit it before saving.

Managed file or folder share:

```text
https://lepan.org/share/<token>?n=<sender-node-id>
```

Web, iOS and Android generate this same public URL for managed shares and
request links. Its browser destination is the plain-HTTP client
`http://drive.lepan.org/?n=<sender-node-id>#share=<token>`, the same page the
native apps open. AV1 serves only that page. Because it is HTTP, the page
finds the sender's node and talks to it directly on its Leither port:
resolving the token, browsing, previews, uploads and downloads all go
between the visitor and the node, with no gateway or Cloudflare in between.
Since 2026-11-16 this is again the destination; from 2026-11-14 it was the
HTTPS gateway's `/n/<sender-node-id>/entry` route, which still works for
links opened there but proxies every byte through Cloudflare and AV1.

Chrome 157's default "always use secure connections" setting treats this
plain-HTTP page as insecure. Checked on 2026-11-16 with headless Chrome
157.0.8103.52 and a fresh profile: the navigation was blocked
(`ERR_BLOCKED_BY_CLIENT`); a normal Chrome window shows a warning the
visitor must accept before the page loads. With that setting off, the page
loaded the share and talked only to the sender's node, after loading the
app's scripts from a Leither provider. Chrome also blocked the node's LAN
addresses from this public page and used a routable one. Port 443 on
`drive.lepan.org` presents a certificate that is not valid for the name.
A valid one would let Chrome upgrade the page to HTTPS, where it could no
longer reach a plain-HTTP node.

## Public transfer design

The options that were weighed, with and without SSL, and why each was chosen
or rejected are recorded in [LePan download options](LEPAN_DOWNLOAD_OPTIONS.md).
In short: a node with its own certificate streams anything over HTTPS on 8443;
without one, a network-drive folder downloads as a ZIP of up to 4 GiB, and a
larger folder is shared from Files, whose files download at any size.

Send the file bytes directly between the recipient and the sender's node,
including individual files and **Download ZIP**. The gateway can resolve
the node, serve the viewer, and request a short-lived ticket. The cloud
gateway, AV1, and Cloudflare must stay out of the file transfer itself.

Use the sender's existing public Leither service port. Keep companion
listeners on the node's internal interfaces. Use direct HTTPS when the
node can serve it on that port and direct HTTP otherwise. If the sender
has no usable direct endpoint, the viewer reports that the download
route is unavailable.

An upload request opened through the HTTPS gateway first checks the link
password. **Open the sender’s upload page** then opens the verified sender's
HTTP entry page before any files are selected. The recipient enters the
password again there. File chunks go directly to the sender's node.

The HTTPS entry page loads its JavaScript modules under a build-specific URL
so a cached `:last` asset cannot keep an older viewer active after publication.

A file in a published share is downloaded from Leither's own
`/mm/<share-mid>:last/...` on the sender's Leither port. The viewer sends
the visitor to the node's `/entry` page with the path and the
file name in the fragment, and that page saves the file from the node's
origin (`apps/inoku-web-demo/src/sharedDownload.ts`). On the HTTP client,
previews load from the node directly; a viewer opened on the HTTPS gateway
still loads previews through the gateway.

A network-drive share downloads straight from the sender's node in one of
two ways. When the node has an HTTPS download port (TCP 8443, or the owner's
`download_https_port`, with its own
certificate, advertised in `lifeDrive.download-https.json`), the viewer gets
a ticket and the browser streams the file, or the folder as a ZIP64, from
`https://<node-name>:8443/lifedrive/download/<ticket>`: no size limit, and an
interrupted download resumes (`apps/lifedrive-identity/README.md`). The node gives
these streams 8 drive sessions, divided evenly among the visitors downloading, so a
new downloader takes a stream from one who has several; a new download is refused as
busy only when 8 visitors already hold one stream each. Without
one, the download is assembled in the visitor's browser from the same bounded
reads its previews and video use: each read is one `network_share` call of at
most 4 MiB on the sender's Leither port, and a folder becomes a stored ZIP of
up to 4 GiB or 65,535 entries (`downloadNetworkEntry` in
`apps/inoku-web-demo/src/networkDrives.ts`, shared with the owner's Network
Drives view). A folder is listed in full before any file is read, and one that
will not fit is refused at once; its files can still be downloaded one by
one. That ZIP is held in browser memory until it is saved. HTTPS downloads for
nodes without their own certificate are planned as a paid feature.

Leither runs an application's calls one at a time, so a single streaming
entry on the Leither port was tried and withdrawn on 2026-11-16: on gen8 a
`health` call waited 28.6 s behind a 29.6 s, 688 MB download. With bounded
reads, checked the same day on gen8, a 283 MB video saved in 37 s at about
7.7 MB/s (byte-identical to the original), while `health` calls in between
answered in a median 91 ms, at most 222 ms. On the HTTPS gateway the bounded
reads would pass through Cloudflare, so there a node without an HTTPS port
reports that no direct download address is available.

A single shared picture, video, recording or PDF on a network drive opens in
its preview as soon as the share loads; closing it leaves **Open file** and
**Download**.

Gen8 has an HTTPS download port; see [gen8 HTTPS downloads](LEPAN_GEN8_DOWNLOAD_HTTPS.md)
for its certificate, firewall rule and discovery setting.

The sender node ID is required to resolve a token. The app resolves the public
share with no recipient credentials, checks the sender's password/expiry gate,
and uses its content CID. Older nodes can supply the CID through `FilesStat`
on the isolated share MiMei. Neither URL includes a private drive MID or session.

## Expiry and limit

When creating a file or folder share, the owner may choose **Never expires**
and may set the download (opening) limit to **0, meaning no limit**, on web,
iOS and Android. Such a link keeps working until it is revoked from Sharing.
Request (upload) links always expire and always have a file limit. Apps from
before this change show a never-expiring share's expiry as blank and its limit
as 0.

## App behavior

Tapping a supported link opens the shared-file screen. An unpaired phone can
read the link but must pair a node before saving. **Save on my node** recursively
pins the CID on that paired node and attaches a reference to Files. Existing
files with different content are never overwritten; the recipient can choose
another name. Repeating a completed save is safe. A failed reference update
reports that the CID was pinned and offers retry through the same save action.

The screen does not download to the iPhone. After saving, the existing Files
context menu handles that operation. Files refreshes after a confirmed save.

Starting with 0.7.25, household users create managed token links from the iOS
Share screen, matching the web client's expiry, optional password, and limit
settings. The matching identity service persists the registry and viewer
receipts, and the MApp delegates public token resolution to it. The app and
both node components must be updated together. Old direct CID links remain
readable; existing copies cannot be recalled. Household anonymous upload links
remain unavailable.

## Domain configuration

`deploy/inoku-deeplink/wrangler.toml` claims `/share/*`, `/ipfs/*`, `/download`,
`/download/*`, the help-page routes (`/support*`, `/privacy*`, `/delete-data*`,
`/help-assets/*`), and the two Apple association paths on `lepan.org`. The existing root website is
preserved. Help pages use an allowlisted Static Assets build from `apps/lepan-site`;
see its README for deployment and GitHub Pages compatibility hosting. The three allowlisted installer paths stream the latest GitHub Release
assets through Cloudflare's cache; the Worker cannot be used as an open proxy.
The installer route and `https://lepan.org/download/` chooser were deployed and
verified on 2026-09-29. The public site source also links to that chooser.
The chooser supports English, Simplified Chinese, Traditional Chinese, and
Japanese. It follows the browser's system-language preferences (`navigator.languages`)
by default, with `Accept-Language` as the server-rendered fallback. A compact picker
in the download card's top-right corner shows only a globe and downward arrow,
letting visitors choose an override, remembered locally,
or return to the system language. Old `?lang=` parameters no longer override system
detection. The picker is enabled by a same-origin script; without JavaScript, the
server-selected translation remains readable. Localized responses use private revalidation and declare
`Content-Language` and `Vary: Accept-Language`. The existing compact app icon is
bundled into the Worker at `/download/app-icon.png`; platform icons are inline
SVGs. These page changes do not require a LifeDrive installer release.
The association names `96LBXG78A7.uk.inoku.lifedrive`; the app entitlement contains
`applinks:lepan.org` and `applinks:ledrive.org`. The Worker also serves
`/.well-known/assetlinks.json` for Android App Links with three signers: Play's
original and upgraded app-signing keys and the direct APK key (lepan.org served
none before 2026-11-30, so Android never verified its links). `ledrive.org` is a
Worker custom domain: `/share/*`, `/ipfs/*` and the two association files are
served there exactly as on lepan.org, and every other path redirects (301) to
lepan.org. All three clients accept either host; links they create still use
lepan.org. See Apple's [associated-domain documentation](https://developer.apple.com/documentation/xcode/supporting-associated-domains).

For token shares the Worker redirects desktop browsers to the HTTP client
with the sender node ID and the token in the URL fragment. On iOS the landing
page offers both `lifedrive://share/...` and the HTTP client. The IPFS landing
page offers `lifedrive://ipfs/...`. Share landing responses are not cached.

The domain routes and association file were deployed and verified on 2026-09-11.
The iOS app is installed on cPhone, and the matching identity service and MApp
are deployed on MiniPC. The public installer is `@inoku/lifedrive@0.7.23`;
the static browser fallback is also updated. The separate domain publication
does not itself update an installed app or node. See the
[deployment receipt](LIFEDRIVE_RELEASE_2026-09-11.md), including MiniPC's outstanding
`last` interpreter-cache limitation and the absence of interactive pin tests.
