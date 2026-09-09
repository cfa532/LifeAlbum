# Signing in a browser by scanning a code with the phone

## Household pairing (current source)

Household mode uses **Settings → My devices → Pair a browser**. Copy or share the node-hosted HTTP address, open it in the browser, then scan and approve its QR code in the phone app. Browser completion is automatic; no invitation file is transferred. **Pair another device** separately shares an invitation file through the system share sheet.

The browser creates its own Ed25519 session key. Its ten-minute QR is signed over `lifedrive-browser-pair/v1`, request ID, node ID, app ID, public key, expiry, and label, joined with newline separators. The QR also carries the public node transport key, which the phone checks against its pinned key. `devices.pair_browser` requires an active mobile device manager, verifies the browser proof, and binds the browser key to that manager's user. `devices.browser_status` returns the binding only to that browser's signed requests. The browser receives a revocable session without device-management permission, expiring after seven days without successful authenticated use. Repeated approval is idempotent for the same user and browser request.

Approved browser sessions are saved in IndexedDB, scoped to the app and node within the current browser origin, and survive page reloads and browser restarts. Only the browser’s own session key and binding are stored; phone authority keys are never copied. On reopening, `identity.get` validates the saved binding with the node before showing the drive. Successful signed requests reset the server expiry to seven days from that request and return `session_expires_at`; the browser stores that deadline. Public discovery, failed requests, and simply leaving a tab open do not renew it. Expired/revoked sessions are discarded and require phone approval again. Network failures retain the saved pairing for retry. Clearing site storage or using a different browser origin requires pairing again. HTTP-compatible persistence uses the browser’s origin-isolated storage, not a non-exportable WebCrypto key; it retains the existing HTTP-delivery trust limitation.

The browser client and identity service must both be upgraded for this policy. An existing eight-hour server session can adopt the seven-day rolling deadline on its next successful request while it is still active; expired sessions are not revived.

Public `household_info` supplies the node/app IDs, public transport key, and capability only. Phone authority keys and Leither sessions are never passed to the browser. Ed25519/X25519 and AES-GCM run through the existing HTTP-compatible browser libraries; the browser displays the QR and does not need camera access. HTTP-delivered JavaScript retains its existing active-replacement risk.

Implementation: `apps/lifedrive-identity/browser_pairing.go`, `apps/inoku-web-demo/src/householdClient.ts`, `HouseholdApp.vue`, and iOS `BrowserPairingView.swift`. Static builds passed; live QR acceptance remains pending on matching updated clients and identity service. The initial activation stalled before upload, but the later deployment published MApp version `172` and installed the iOS update. The matching service is now restarted, the QR screen renders on the LAN, and npm `0.7.21` is published as `latest`. This QR flow is not included in npm `0.7.20`; see the [session implementation record](LIFEDRIVE_SESSION_2026-09-08.md).

## Legacy single-owner implementation

The remaining sections describe the older passport handoff, which is not enabled for household users.

Status: built. The node entries are `qr_login_deposit` and `qr_login_claim` in
`apps/lifedrive-server/qr_login_entries.go`; the browser half is
`apps/inoku-web-demo/src/qrLogin.ts` and the sign-in panel in `App.vue`; the
phone half is `apps/lifedrive-ios`. It replaces the device-key pairing the web
client uses today, and it is the piece that lets the web client stop requiring
HTTPS -- see `LIFEDRIVE_NODE_ID_GATEWAY.md` for what that costs today.

Two things below were decided differently once it was built; both are marked
where they occur, and both are recorded in "What was decided in building it".

## Why

The web client holds a private key. That is the root of most of this project's
infrastructure, and the chain is short:

1. The key is held as a WebCrypto `CryptoKey`, so it cannot be read back by
   script even if the page is compromised.
2. WebCrypto is only available on a secure origin.
3. So the page must be HTTPS.
4. So it cannot address a household node, which speaks plain HTTP -- a browser
   blocks that as mixed content.
5. So something with a certificate must sit in between: today a gateway, which
   every byte of every upload and download crosses.

Take the key out of the browser and the chain never starts.

There is a second reason, and in practice it has been the worse one. Pairing a
browser today means moving a **private key** to it -- by file, or by pasting the
block the installer prints. Both happened during development, and both times the
key ended up somewhere it should not have been. A scheme where the key never
moves removes that hazard rather than warning about it.

## The shape

The phone is the identity. It holds the device key in Keychain or Keystore,
where a private key belongs. The browser holds only a session, which is what it
holds today anyway.

```
browser                         node                          phone
  |  ephemeral keypair (JS)                                     |
  |  show QR: node id + addresses + ephemeral public key        |
  |                                          scan -------------->|
  |                                            mint short PPT signed
  |                                            with the device key
  |                                            encrypt it to the
  |                                            ephemeral public key
  |                          <---- deposit ---------------------|
  |  <---- claim ------------                                   |
  |  decrypt, LoginWithPPT --->                                 |
  |  <---- sid ---------------                                  |
```

The passport the phone mints is the same object the web client signs for itself
today -- `CertFor=Self;EndTime=…;SignTime=…` signed with Ed25519, wrapped as
`{Signature, SignerID, SignerInfo, KeyType, Version, Data}` -- with a short
`EndTime`. It authenticates the phone's uid, so the browser signs in as the same
owner. No new Leither API is required: the phone already holds everything
needed to produce it, and `LoginWithPPT` already accepts it.

`SignPPT(sid, info, period)` in `Auth.md` §6 would do the same job with the
node's endorsement, and may be preferable if a session should be revocable at
the node. Its `period` is in **hours**, which is coarse for a hand-off token,
and whether it is reachable from a client over hprose is unverified. Minting the
passport on the phone needs neither answer.

## Where the hand-off lives

The phone cannot push to the browser, so the node has to hold the encrypted
passport between deposit and claim. Leither offers no general key-value store to
an application: `GetVar` is read-only over system variables, `Act` is a
catch-all, and `Set`/`Get` operate inside a database MiMei via an `mmsid`.
LifeDrive reports `database_mimei_allowed: false` and stores everything in
file-type MiMeis.

So the hand-off is a small MiMei the owner authors, holding one record per
pending request, in the same shape as the share registry: the phone writes it
because the phone is authenticated as the owner, and the browser reads it
without a session because a MiMei's default right is read.

That public readability is exactly why the passport is **encrypted to the
browser's ephemeral public key** rather than merely stored. Anyone who can read
the record gets ciphertext they cannot use. It also means the design does not
depend on gating reads, which is still an open question.

A pending record expires in two minutes. It is **not** deleted on claim -- see
"What was decided in building it".

## What the browser needs

Only an ephemeral keypair and the ability to decrypt one small payload. Both are
available in plain JavaScript on an insecure origin -- `crypto.getRandomValues`
works there, and Ed25519/X25519 libraries do not need `crypto.subtle`. Nothing
in this flow requires a secure context, which is the whole point.

## What it does and does not give

It removes the private key from the browser, so:

- the web client can be served over HTTP and address household nodes directly;
- the gateway, the certificates and the per-household DNS all become
  unnecessary for the web client, as they already are for mobile;
- pairing stops involving a key at all, which fixes the worst part of the
  current UX.

It does not give confidentiality on the wire. Over HTTP the session id crosses
in clear, and someone on the path can act as that browser until it expires. That
is strictly better than today -- a stolen session expires, a stolen key does not
-- but it is not the same as TLS. If drive contents ever stop being
non-sensitive, this trade has to be revisited, and the gateway comes back with
it.

It also does not authenticate reads. Reads are open because a MiMei's default
right is read; see the open question below.

## The envelope

Written out in both clients rather than shared, so keep them in step:
`apps/inoku-web-demo/src/qrLogin.ts` and
`apps/lifedrive-ios/LifeDrive/Core/QRLoginEnvelope.swift`.

```text
sealed = base64url( senderPublicKey[32] || nonce[12] || ciphertext || tag[16] )
shared = X25519(senderPrivate, browserPublic)
key    = HKDF-SHA256(shared, salt = browserPublic || senderPublic,
                     info = "lifedrive.qr-login/v1", 32)
cipher = ChaCha20-Poly1305(key, nonce, aad = token)
plain  = {"ppt", "uid", "label", "public_username", "node_id"}
```

The token is the AEAD's associated data, so a sealed envelope cannot be replayed
under a different token. The identity travels **inside** the envelope rather
than beside it in the record, because the record is world-readable and a uid or
a household label stored in the clear would tell a passer-by who lives here.

Verified by sealing in Swift and opening with the browser's own code, including
that a wrong token is rejected.

The code the browser draws:

```text
lifedrive://qr-login/v1?t=<token>&k=<browser X25519 public key>&n=<node id>&e=<endpoint>
```

`n` is empty when the browser was served by a node directly and had no household
to name; the phone then trusts its own identity's node. `e` is the address the
browser reached the node on, and the phone refuses a code whose `n` is not its
own household.

## What was decided in building it

**The hand-off MiMei is authored by the owner, and the claim does not delete.**
The draft asked for a single-use record deleted on claim. That needs the claim to
write, and the claim has no session -- so the MiMei would have to be authored by
the application's own identity, which any node running LifeDrive can assume. A
deposit would then be open to anyone holding a Leither session, and a browser
could be handed a passport for somebody else's uid.

Authoring it with the owner's key instead means Leither refuses every write but
the owner's, so a deposit *is* proof that the household's owner scanned the code.
That is the property the flow rests on, and it costs deletion on claim. What
carries single use in its place is the pairing itself: the record expires in two
minutes, and it is ciphertext sealed to one ephemeral public key, so a second
reader gets bytes no key of theirs will open. The next deposit sweeps it.

**The deposit checks that the caller authored the drive.** `requireAccess`
cannot answer that question. Every other entry gets the answer for free, because
every mutation commits with `MFSetCid` on the caller's own session and Leither
admits only the drive's author -- an unauthorized device is refused by the node
rather than by the MApp. A deposit has no such moment: what it writes is the
hand-off, and what it decides is who a browser will be signed in as. Without the
check, the first caller to deposit on a node would become the hand-off MiMei's
author, and could then hand a browser a passport for their own uid.

`GetVar("", "mminfo", <drive mid>)` carries the author -- verified on a live
node, where it answers a `MiMeiInfo` whose `Author` is the creating uid.

**A scanned browser session cannot be renewed.** The web client renews a session
by signing a fresh passport, which a browser signed in this way cannot do -- it
holds no key, which is the point. `OwnerAuthMode` records which half of the
identity a session came from, and a `leither-qr` session simply runs until
Leither retires it, after which the owner scans again.

**The phone needs no WebSocket.** The web client opens `LoginWithPPT`, `GetVar`
and `Logout` over `/ws/`. Measured against a live node, `/webapi/` answers all
three, so the phone speaks one protocol to one endpoint.

## Not yet verified

- **Whether a `/mm/` read can be gated by a session at all.** Making reads
  require authentication means creating the drive with a restrictive right, and
  then giving the browser a way to present a session on that URL. Neither is
  established. The CLI's `mimei create` does not expose the right parameter, so
  the experiment needs an application entry.
- **Whether `SignPPT` is reachable from a client** over hprose, and whether an
  hour is really its minimum period.
- **Whether a node-minted passport can be revoked** before it expires, which
  decides whether "sign out everywhere" is possible.

## Traps already paid for

- **A private key in a paste buffer is a private key in a transcript.** Two
  development identities leaked this way. Any scheme that asks a person to move
  a key by hand will do this eventually.
- **`ws://` is blocked from an HTTPS page exactly like `http://`.** WebSocket is
  not a way around mixed content; only a certificate is.
