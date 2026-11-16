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
request links. Its browser destination is the LePan HTTPS gateway's
`/n/<sender-node-id>/entry` route. The sender node serves the client and
resolves the token. Legacy browser URLs on `http://drive.lepan.org/` still
resolve the sender from `n` when the browser allows HTTP.

For a live network-drive folder, **Download ZIP** uses the sender's public
download address. The viewer requests a short-lived ticket over HTTPS.
On a node with direct TLS configured, the browser streams the archive from
that node's HTTPS listener. On other nodes the viewer passes the ticket to
the node's HTTP entry page in the URL fragment and starts the archive on
the node's relay at port 8010 or 3000.
Individual file downloads in the HTTPS viewer still use the gateway's
`/n/<sender-node-id>/tus/<port>/lifedrive/download/<ticket>` route.

An upload request opened through the HTTPS gateway first checks the link
password. **Open the sender’s upload page** then opens the verified sender's
HTTP entry page before any files are selected. The recipient enters the
password again there. File chunks go directly to the sender's node.

The HTTPS entry page loads its JavaScript modules under a build-specific URL
so a cached `:last` asset cannot keep an older viewer active after publication.

The [direct download listener](../deploy/download-https/main.go) runs beside
the node's existing transfer relay. Set the public hostname in the
certificate, use a DNS-only record, and allow TCP 8443 on
the node. The root-owned `lifeDrive.download-https.json` next to the running
Leither binary advertises the listener, for example

```json
{"remote":"https://downloads.example.com:8443"}
```

The bundled systemd units use Lego to renew a DNS-validated certificate
daily. The credential remains in a root-only environment file. A certificate
reload leaves in-progress ZIP streams open.
See the [gen8 direct HTTPS runbook](LEPAN_GEN8_DOWNLOAD_HTTPS.md) for the
live DNS records, firewall rule and certificate renewal setup.

The sender node ID is required to resolve a token. The app resolves the public
share with no recipient credentials, checks the sender's password/expiry gate,
and uses its content CID. Older nodes can supply the CID through `FilesStat`
on the isolated share MiMei. Neither URL includes a private drive MID or session.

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
`applinks:lepan.org`. See Apple's [associated-domain documentation](https://developer.apple.com/documentation/xcode/supporting-associated-domains).

For token shares the Worker redirects desktop browsers to the HTTPS viewer
with the sender node ID and the token in the URL fragment. On iOS the landing
page offers both `lifedrive://share/...` and the HTTPS viewer. The IPFS landing
page offers `lifedrive://ipfs/...`. Share landing responses are not cached.

The domain routes and association file were deployed and verified on 2026-09-11.
The iOS app is installed on cPhone, and the matching identity service and MApp
are deployed on MiniPC. The public installer is `@inoku/lifedrive@0.7.23`;
the static browser fallback is also updated. The separate domain publication
does not itself update an installed app or node. See the
[deployment receipt](LIFEDRIVE_RELEASE_2026-09-11.md), including MiniPC's outstanding
`last` interpreter-cache limitation and the absence of interactive pin tests.
