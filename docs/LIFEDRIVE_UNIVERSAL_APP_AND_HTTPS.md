# LifeDrive: one published app, and HTTPS without a certificate on the node

This note records a design and the measurements behind it, so neither has to be
re-derived. Everything stated as a fact here was tested on the live nodes
(`sequoia` on macOS, `minipc`/`ksbox`, `gen8`) and on AV1 (`47.245.61.67`); where
something is inferred rather than measured it says so.

Two problems drove it. LifeDrive could not be reached over its public
`<name>.lepan.org` address at all, and every node had to publish its own copy of
the application, which made an upgrade an N-node operation.

## Why LifeDrive cannot do what TweetWeb does

TweetWeb runs over plain HTTP. Its nginx vhost deliberately downgrades:
`add_header Strict-Transport-Security "max-age=0"` then
`return 302 http://$host$request_uri`. Its client resolves a user's home host to
an address and connects straight to it, building `http://<ip>` URLs. Mixed
content never arises because no page is served over HTTPS.

LifeDrive cannot follow that. Its device identities are WebCrypto Ed25519 keys,
and browsers expose `crypto.subtle` Ed25519 only on a secure origin. On `http://`
a browser cannot import the identity, cannot sign a PPT, and cannot sign in.
HTTPS is therefore a requirement of the authentication design, not a preference.

## Measured constraints

**Leither has no TLS.** `SystemVars.json` exposes `ServicePort` only; there is no
certificate or SSL setting in the CLI or the config. A node cannot serve HTTPS
itself.

**Leither's entry page cannot work over HTTPS.** The injector hardcodes the
scheme -- `window.LeitherInject=function(h,L,d,w){var g="http://"+L+"/", ...}` --
and the addresses it probes are bare `host:port`. From an HTTPS page a browser
blocks every one:

```text
Mixed Content: The page at 'https://minipc.lepan.org/' was loaded over HTTPS,
but requested an insecure XMLHttpRequest endpoint
'http://192.168.5.4:8080/entry?mid=...'. This request has been blocked.
```

This affects every household, not one. A public address appears to work only
when the visitor can reach a node address on their own network and clicks the
page's manual fallback link.

**Households cannot open ports 80 or 443.** Measured from AV1, outside China,
with a working listener bound on the node and its firewall open:

| host | 80 | 443 | Leither port |
|---|---|---|---|
| gen8 (China Telecom) | filtered | filtered | 8002 open |
| minipc (Chunghwa) | open | open | 8080 open |

For gen8 the listener answered locally at the same moment
(`raw GET to 127.0.0.1:80 -> HTTP/1.0 404`), so the packets are dropped in
transit, not refused by the host. High ports pass; the two privileged web ports
do not. This rules out ACME HTTP-01 and TLS-ALPN-01 for such a household, and it
rules out serving on 443 there.

## HTTPS design: Cloudflare terminates TLS

The browser must have a secure origin; the node can only speak HTTP. Cloudflare
resolves this, and the pattern already exists in this codebase as the
`dtweet-deeplink` Worker:

```js
const ORIGIN = "http://dl.dtweet.com";
return fetch(originUrl, new Request(originUrl, request));
```

The browser never issues the HTTP request -- the edge does. Mixed content is a
browser policy and does not apply to a server-side subrequest.

For LifeDrive no Worker is needed, because each household already has its own
hostname. A **proxied** DNS record for `<name>.lepan.org` pointing at that
household's node is sufficient: Cloudflare terminates HTTPS and connects to the
origin over HTTP.

```text
browser --https--> Cloudflare edge --http--> household node (Leither)
```

**Origin port.** Cloudflare connects only to a fixed set of ports. HTTP: 80,
8080, 8880, 2052, 2082, 2086, 2095. HTTPS: 443, 2053, 2083, 2087, 2096, 8443.
Prefer `8880` or `2052` over `8080`: 8080 is the well-known HTTP alternate and is
filtered by the same ISP policies that filter 80, while obscure high ports pass
(gen8's 8002 does). Cloudflare disables caching by default on 2052, 2053, 2082,
2083, 2086, 2087, 2095, 2096, 8880 and 8443 -- which is correct here, since a
household's private media should not sit in a shared CDN cache.

The household change is one router forward, external `8880` to the node's
existing Leither port. Nothing is installed on the node, no certificate exists,
and there is no renewal lifecycle.

AV1 reserves the name and creates the DNS record at setup. It is not in the
request path and holds no per-user state beyond DNS itself.

**Client requirement.** `servingNode()` must return the page's own origin and
must not prefer a bootstrap `http://` address, which the browser would block. It
must also not require `location.port`, which is empty on 443. Fixed in `9c7c7ed`.

## One published app, owned by the user's key

**Corrected, 2026-09-06: a node can obtain an author session for an app it did
not publish.** This section used to assert the opposite, inferring it from a
share token that returned `open_failed` on AV1 after the app was synced there.
That inference was wrong -- something else on that path failed. Measured
directly since, by an entry that calls both and reports what comes back:

| node | relationship to the app | `BELoginAsAuthor` | `BELoginAsApp` |
|---|---|---|---|
| minipc | the upload's service node | session, uid `5lrADJp...` | session, uid = the app MID |
| gen8 | only ever synced it | session, uid `5lrADJp...` | session, uid = the app MID |

So neither session is a reason to publish per node. The reason to run mutations
on the caller's session is ownership: a drive should belong to the owner's key,
not to whoever published the application.

**A device key can do the whole drive lifecycle itself.** Run under a paired
device's session, with no author session involved:

| step, as the user | result |
|---|---|
| `MMCreate` | ok |
| `FilesMkdir` | ok |
| `FilesFlush` | ok |
| `MFSetCid` | ok, version 1 |
| `MMBackup` | `ver[cur] is not exist` |
| read back `mm://<mid>:last/` | ok |

The resulting MiMei is authored by the device key
(`KE-BUXZaAPjywHz9dxDz04J1sx3`), not by the app
(`9k81K7ksnPEDwIx4Z_2rwtpsbTM`).

The `MMBackup` failure is not a permission refusal and not a blocker: it is the
call that must never appear on a `MFSetCid` path at all, because `MFSetCid`
commits and backs up internally. `last` resolving to version 1 confirms the
commit succeeded without it. See the commit rules in `mutation_entries.go`.

**Therefore the application can be published once.** Drive operations run under
the caller's own session, so the app no longer needs to be authored on the node
that runs it, and each drive belongs to its owner's key rather than to the
machine. This is closer to Leither's own model than per-node publishing is.

### Publishing

One publisher key, one app MID, following TweetWeb's `tweet1.sh`:

```bash
KEYFILE=gen8
URL=<service node id>
MYAPP=lifeDrive

./Leither lpki reqservice -k $KEYFILE.key -m RequestService=mimei -n $URL
./Leither lapp uploadapp  $MYAPP        -k $KEYFILE.key -n $URL
./Leither lapp backup     -a $MYAPP     -k $KEYFILE.key -n $URL
./Leither mimei publish   --mid <app mid> -k $KEYFILE.key
```

The app MID follows the publisher key, not the node, so `-n` may target any
service node. `mimei publish` then announces that one MID, and it is the MID
every household uses.

### Installing on a household node

TweetWeb already works this way, and its setup notice is the whole of the
install:

```text
3. Enter the Leither installation directory and run the following command to
   synchronize the dTweet server app to your server:
       ./Leither mimei sync heWgeGkeBX2gaENbIBS_Iy1mdTS
```

One published MID, publicly known, and every node syncs it. Nothing is published
per node and nothing is per-household except the data.

For LifeDrive the installer reduces to the same shape: install Leither, sync the
published application MID, register the public name, and create the owner's
device identity and drive. It stops publishing an application, which removes the
publisher key, the app MID state file, and the `mimei publish` step from every
household -- and with them the version drift that made an upgrade an N-node
operation.

Syncing is a one-time step. Leither tracks the application's later versions on
its own, so publishing a new version reaches synced nodes without anyone
touching them -- which is what makes one published application an upgrade story
rather than a fan-out.

One observation from this work that looks like a counter-example, recorded so it
is not mistaken for one: AV1 held version 8 of a node's application and did not
show version 10 until `mimei sync` was run again, and then only after
`mimei publish` had been run on the publishing node. AV1 had synced that
application ad hoc without providing it, and the new version had never been
announced. Neither condition applies to a published application on a node that
installed it normally.

That this works at all is the point of the caller-session change -- though not
for the reason first given here. A node does have an author session; what it
does not have is any right to write a drive the owner's device authored. So
every mutation runs as the caller, and the one write with no caller behind it --
an upload link delivery -- runs as the author session, which the owner grants
`DataRight_Operate` on their drive and share registry when they publish the
link. The application identity would have been the tidier choice, but
`MFOpenTempFile` answers 1101 for it exactly as it does for the caller and for
anonymous; the author is the only identity that can open a node temp file.

Both identities can be assumed by any node running this application, so the
boundary here is the application's own code rather than a key -- the same
boundary as every other entry. The grant is per drive, and it lasts exactly as
long as a link that can still accept a file: `syncDeliveryGrant` sets
`deliverRight` while one is live and 0 otherwise, which returns the uid to the
MiMei's default of read. It runs wherever the set of links changes under the
owner's session -- create, list, revoke -- because only an author may set
rights, so a delivery cannot revoke its own grant when it exhausts a link; the
owner's next call does.

Measured: two live links, revoke one, right stays `0x07`; revoke the last, both
the drive and the registry drop to `0x04 (DataRight_Read)`; publish a new link,
both return to `0x07`.

Verified end to end on minipc: an owner published a link, a visitor with no
identity delivered a file through it, the file was committed to the drive as
`link-delivery-test (Z6rUbs8y).txt`, and the link's remaining count went from 5
to 4 -- which also exercises the registry grant. TweetWeb meets the same bar by
operating on MiMeis its users own.

### What has been built

Implemented on `codex/caller-session-drive` and verified on a wiped node.

**The drive is created by the owner's key.** `authorize` no longer calls
`BELoginAsAuthor`. `openDrive` creates the drive under the caller's own session
the first time an owner signs in, and records the MID in `lifeDrive.drivemid`
beside the Leither service.

It is recorded rather than derived. `MMCreate` is deterministic in its author,
so deriving it under the caller would give every paired device a different MiMei
and an owner's second device would open an empty drive. A recorded MID that will
not open is an error rather than grounds to mint a replacement, which would
strand the first drive's contents.

**This is a migration, not a switch.** An existing drive is authored by the node,
and only a MiMei's author may commit it with `MFSetCid`, so an installation that
predates this cannot simply start using the caller's session -- its drive rejects
the write. Existing content has to move into an owner-authored drive.

**Uploads stage in a MiMei the owner creates.** `MMCreate` under the caller's
session gives a staging object they author, chunks go in with `MFSetData`,
`MMBackup` commits it so its bytes can be addressed, `FilesCopy` moves the
committed object into the drive's staging tree, and the drive commits with
`MFSetCid`. The staging MiMei is then released with `MMDelVers`: the drive's copy
is content addressed, so dropping it reclaims the duplicate reference without
touching the file. Abandoned uploads release it too. It is marked with a token
the browser generates so two concurrent uploads cannot share one object. Avatar
uploads take the same treatment.

**The share registry is owned by the owner's key**, its MID recorded in
`lifeDrive.shares`. `share_open` reads it with no session at all, which is the
same property that lets a share link open in any browser, so resolving a link no
longer depends on an author existing anywhere.

**A published share no longer counts distinct viewers.** Counting is a write and
the registry belongs to the owner's key, so the choice was between counting and
being able to open the link at all. The count was already link management rather
than an access control boundary; expiry and revocation remain real, since both
delver the share's own MiMei and its content then stops resolving for everyone.
Upload links still count, because delivering a file is a write regardless.

**Two node-state files are new**: `lifeDrive.drivemid` is now written by the app
on first sign-in rather than only by setup, and `lifeDrive.shares` is written on
first publish. The installer does not create either.

### --add-device must grant on the recorded drive, from the owner

A second device pairs and reads, but cannot write: folder creation and the
drive commit both fail. Its effective right on the owner's drive is `0x04`,
read only.

The cause is in the installer, not the design. `lifeDrive-owner.sh` grants
through a lua script that derives the drive itself:

```lua
local mid = mimei.MMCreate(request.sid, appid, 'lifedrive.app-drive/v1', 'lifeDrive', 1, 0x07276704)
mimei.MMSetRight(request.sid, mid, uid, 0x07276704)
```

`request.sid` is the node's session, so this addresses the MiMei the *node*
would author and grants on that -- not on the drive the owner's key created and
recorded in `lifeDrive.drivemid`. The right it asks for is already correct; it
is applied to the wrong object.

Granting on the recorded MID directly restores multi-device entirely:

```text
Leither mimei setright --mid <recorded drive> <uid> 119689476
  -> Effective Right: 0x76 -- Write Read Backup Manager Super
```

With that in place the second device creates folders and uploads normally, so a
granted non-author *can* commit. The earlier note that "MMBackup is author-only
even for granted devices" reflected a grant that had never taken effect.

Two things follow. The grant must target the recorded drive rather than a
derived one. And it must be made by the drive's author, which is now the primary
device rather than the node -- so issuing a device becomes an action the owner
takes while signed in, not something the installer can do alone.

### The remaining author dependency

Accepting an upload-link delivery is a write, and a sender has no session of
their own. Somebody has to author it, and a node running an application it did
not publish has no author session -- so this is the one thing still standing
between the application and being published once. It is logged explicitly rather
than left to fail obscurely.

Everything an owner does now runs on their own key, and everything a visitor
reads needs no key. Only visitor writes remain. Solving it requires the sender to
carry some identity, which is a design question rather than a coding one.

### Temp files are author-only

`MFOpenTempFile` refuses both the caller's session and the anonymous session with
`1101:Permission denied`; only the author is accepted. Uploads stage into a temp
file, so the upload path is the one owner-side operation that still needs an
author and therefore still blocks a universally published application. Every
other owner-side operation now runs on the caller: creating the drive, staging
directories, flushing and committing with `MFSetCid`, all verified against a
drive authored by a device key.

The way around it uses only calls a device key is already known to be granted.
An owner can create a MiMei of their own, write the incoming chunks into it with
`MFSetData`, commit it, copy the committed object into the drive's staging tree
with `FilesCopy`, commit the drive, and drop the scratch MiMei with `MMDelVers`.
That replaces node scratch space with a MiMei the caller owns, which is the same
move that made the drive itself work.

### What this changes in the code

- Every mutation currently threads `access.authorSID` (`access_entries.go`,
  `mutation_entries.go`, `upload_entries.go`, `share_entries.go`,
  `upload_link_entries.go`). Each takes the caller's session instead.
- The drive MID stops being derived from a per-node app MID and is keyed to the
  owner.
- `device_registry.go` can go away. That fail-closed gate exists only because
  Leither exposed nothing to the MApp identifying an authorized caller; under
  the caller's own session Leither enforces rights natively.
- The installer stops publishing an application. It installs, registers the
  name, and provides the app.
- AV1's registry maps a name to a node, not to an app MID, and no longer needs
  to sync per-household application content.

## Superseded: reaching a household node

The per-household `<username>.lepan.org` name described here was the shortest
path to a working shared client and is what runs today. It does not scale and it
is not how Leither addresses a node. `LIFEDRIVE_NODE_ID_GATEWAY.md` replaces it
with one gateway that routes by node id.

## Not yet verified

- **Inbound 8880 on gen8.** Only 8002 is forwarded today, so any other port
  fails at the router regardless of the ISP. Needs a forward, then a probe.
- **WebSockets through Cloudflare's edge.** Only the edge hop is open. A
  Leither node serves both transports and TweetWeb already uses them together --
  `hprose.Client.create(node + "/webapi/", ["RunMApp"])` for calls and a
  `ws://.../ws/` client for `LoginWithPPT`, `GetVar` and `Logout` -- so the node
  side is proven in production. What is untested is `wss://` through Cloudflare
  to an `http://` origin, which the dtweet Worker never exercises because it
  carries no login. Cloudflare proxies WebSockets on proxied records, so this is
  expected to work, but sign-in fails completely if it does not.
- **Large uploads through the staging MiMei.** The path is verified to 12 KB,
  which is a single chunk. A multi-chunk file exercising `MFSetData` at
  successive offsets, and `FilesCopy` of a large committed object, has not been
  tried. `MFSetCid` on an IPFS CID is the documented fallback if copying a
  committed MiMei proves unreliable at size.
- **Migration of an existing installation** onto an owner-authored drive.

## Traps already paid for

- **`ver=last` served stale code.** Leither caches a compiled MApp per version
  string; republishing does not displace a pinned `last` until the service
  restarts, while the HTTP file server serves fresh bytes under the same name.
  Test with an explicit `&ver=<n>`, and restart Leither after publishing.
- **`$MID:last` in zsh** is the `:l` lowercase modifier. It silently lowercases
  the MID and eats `:l`, producing a mangled path and a 500 that looks like a
  server fault. Quote as `${MID}:last`.
- **A 200 from `/entry` is not the app.** Leither answers a bound domain with an
  address-picker page. Check the content, not the status code.
