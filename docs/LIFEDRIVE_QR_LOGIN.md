# Signing in a browser by scanning a code with the phone

Status: design. Nothing here is built. It replaces the device-key pairing the
web client uses today, and it is the piece that lets the web client stop
requiring HTTPS -- see `LIFEDRIVE_NODE_ID_GATEWAY.md` for what that costs today.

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

A pending record should be single-use, deleted on claim, and expire in a minute
or two regardless.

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
