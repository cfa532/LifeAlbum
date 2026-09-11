# LifeDrive shared-file links

## URLs

Direct IPFS file or folder:

```text
https://inoku.uk/ipfs/<cid>?name=<url-encoded-filename>&n=<provider-node-id>
```

`name` and `n` are optional for a direct CID. LifeDrive can pin a known CID on
the recipient's paired node without contacting the provider named by `n`.
Leither must still be able to retrieve the blocks from some provider. Without
`name`, the CID is the default filename; the recipient can edit it before saving.

Existing token-based share:

```text
https://inoku.uk/share/<token>?n=<sender-node-id>
```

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

Household users share items with known IPFS CIDs directly from the Share screen.
These links do not promise a password, expiry, or revocation: anyone with the
CID can retain a copy. Legacy token sharing keeps its existing controls.
Household token-share registries and anonymous upload links remain unavailable.

## Domain configuration

`deploy/inoku-deeplink/wrangler.toml` claims only `/share/*`, `/ipfs/*`, and the
two Apple association paths on `inoku.uk`. The existing root website is preserved.
The association names `96LBXG78A7.uk.inoku.lifedrive`; the app entitlement contains
`applinks:inoku.uk`. See Apple's [associated-domain documentation](https://developer.apple.com/documentation/xcode/supporting-associated-domains).

The link landing page supplies an explicit `lifedrive://share/...` or
`lifedrive://ipfs/...` button for browsers that stay on the web. Token shares also
offer the existing HTTP browser client, with the sender node ID and `#share=`
token retained. Landing pages have no analytics and do not cache share links.

The domain routes and association file were deployed and verified on 2026-09-11.
The iOS app and node adapters are source changes: distribute a newly signed app
with the Associated Domains capability and deploy the updated identity service
for household saves, or the updated MApp for legacy Files imports. No npm
installer release or node publication is implied by deploying the link worker.
