# Reaching a household node by its node id

Status: the service is built and serving. `apps/lifedrive-gateway` runs on AV1
behind `gw.lepan.org`. It replaces the per-household subdomain that `useHomeNode`
introduced, and it assumes the reader already knows
`LIFEDRIVE_UNIVERSAL_APP_AND_HTTPS.md`.

**The clients have since moved off it.** The web client holds no gateway at all
and reaches the household node directly; the iOS client uses it for discovery
and as a last resort, never as a settled address. The reason is in this
document's own argument: the gateway proxies every byte of a household's files
through a machine that is not theirs, and it drops `Range`, so video cannot
seek. What the clients do instead, and the browser rules that shape it, are in
`LIFEDRIVE_REACHING_A_NODE.md`. Everything below still describes the service
accurately.

## What is wrong with what runs today

The published client is one static page served from `drive.lepan.org`. It belongs
to no household, so after pairing it has to find the household's own node.

It used to do that by name, and no longer does; this section describes what was
removed and why. The identity file carries `public_username`, and
`useHomeNode` builds `https://<public_username>.lepan.org`. That name has to
resolve, and it has to terminate somewhere that can reach the node, so each
household costs a DNS record and an nginx `server` block on AV1 forwarding to
that household's address. `minipc.lepan.org` was exactly that: a vhost whose only
job was to carry TLS for one machine. It has been deleted.

Three things are wrong with it.

- **It does not scale.** Every household is a DNS record plus a vhost plus a
  certificate name, all created by hand, all on one machine.
- **It puts a node's address in DNS.** A household on a dynamic address has to
  update a record it does not own. Moving a household to another node is an
  operator task, not the household's.
- **It is not how Leither addresses anything else.** Leither already resolves a
  node from its id. Introducing a second, DNS-shaped naming system beside it
  means two sources of truth about where a node is.

The subdomain was the shortest path to a working `drive.lepan.org` and it did its
job. It is not the design.

## The constraint that forces a gateway

The obvious fix is for the client to resolve the node itself and talk to it
directly. It cannot, and the reason is not Leither's.

`drive.lepan.org` is HTTPS, because LifeDrive signs in with a WebCrypto Ed25519
device key and WebCrypto requires a secure origin. Leither advertises node
addresses as bare `host:port` — `get_node_ips.js` splits a comma-separated list
of exactly that shape — which resolve to `http://`. A browser blocks every
`http://` subresource from an HTTPS page as mixed content. So the client can
learn the correct address and still not be allowed to use it.

TweetWeb does not hit this because it is served over HTTP. That is not a
precedent to follow: its authentication is the old scheme and is being migrated
to the same device-key method LifeDrive uses, which will put TweetWeb behind the
same secure-origin requirement.

So something with a certificate has to sit between the browser and the node.
The question is only what it keys on. Keying on a hostname is what we have.
Keying on the node id is this design.

## The design

One gateway, one certificate, no per-household configuration.

The browser addresses a node by putting the node id in the request path:

```
https://gw.lepan.org/n/<nodeid>/webapi/
wss://gw.lepan.org/n/<nodeid>/ws/
https://gw.lepan.org/n/<nodeid>/mm/<mid>:<ver>/<name>
```

The gateway strips `/n/<nodeid>`, resolves the id to a current address, and
proxies the rest of the request there over HTTP. It terminates TLS and nothing
else: it holds no household state, issues no credentials, and reads nothing it
forwards. Adding a household requires no change to it.

The client's side of this is small. `useHomeNode(publicUsername)` becomes
`useNode(nodeId)`, and `nodeUrl()` returns `https://gw.lepan.org/n/<nodeid>`
instead of `https://<username>.lepan.org`. Every call site already goes through
`nodeUrl()`, including `shareContentUrl`, so the shape of the change is a
one-line substitution plus deleting `homeNodeUrl` and `HOME_NODE_SUFFIX`.

`public_username` stops being routing and goes back to being a display name.

### Where the node id comes from

The identity file. It is written by `lifeDrive-owner.sh` at pairing time, on the
node itself, so the node can record its own id in the bundle — `lapi.GetVar("",
"hostid")` returns it, and it is the short first line of `Leither swarm id`. The
`health` entry already returns it today, which is how the Technical details row
is populated.

Adding `node_id` to the identity bundle is a new field beside `app_id` and
`uid`. Old identity files will not have it, and pairing must say so plainly
rather than guessing a node.

### How the gateway resolves an id

`lapi.GetVar("", "ips", "<nodeid>")` returns a comma-separated list of
`host:port`, which is what TweetWeb's `get_node_ip` and `get_node_ips` entries
already serve to browsers. The gateway does the same lookup, so the browser
never needs it and never sees an address.

The `node_ips` entry exposes it, and two things about it are now measured
rather than assumed.

`GetVar` is variadic — `GetVar(sid, name string, args ...string)` — and the
three-argument form works from interpreted Go, not only from the JavaScript
runtime TweetWeb uses. Verified against app version 112.

More usefully, a MApp entry answers a plain HTTP GET and returns JSON:

```
GET /entry?aid=<appid>&ver=<ver>&entry=node_ips&node_id=<nodeid>
{"success":true,"data":{"node_id":"5TVMyFk…","addresses":["125.229.161.122:8080", …]}}
```

So the gateway needs no hprose client. It makes one HTTP request to the Leither
node it sits beside and reads a JSON list. That removes the only part of this
design that looked like it needed a protocol implementation.

The gateway needs a Leither node of its own to ask. AV1 already runs one and is
already the machine terminating TLS for `drive.lepan.org`, so the gateway is a
small service beside it rather than new infrastructure.

Resolution should be cached briefly — a household's address changes rarely, and
a lookup per request would make every RPC pay for a DHT round trip. A short TTL
with a re-resolve on connection failure is enough; the failure path matters more
than the TTL, because a household on a dynamic address will change underneath a
cached entry.

## What this fixes and what it does not

It removes per-household DNS, per-household vhosts, and the hairpin through a
named front. It makes moving a household to another node a matter of pairing a
new identity, not an operator editing records. It leaves exactly one place that
knows how to reach a node, and it is the place Leither already knows.

It does not remove the gateway itself. A browser on an HTTPS origin cannot talk
to an `http://` node, and no amount of node-id routing changes that. What
changes is that one gateway serves every household instead of one vhost serving
one. If nodes ever serve HTTPS themselves the client can address them directly
and the gateway becomes optional; nothing here prevents that.

It also does not hide a node's address from the network. `GetVar("", "ips", …)`
is public and TweetWeb already exposes it to browsers. The gateway keeps the
address out of the *browser's* requests, which is a smaller claim.

## Superseded in part: the browser need not hold a key

This note assumes the web client holds a WebCrypto device key, which forces a
secure origin and therefore this gateway. `LIFEDRIVE_QR_LOGIN.md` removes that
assumption: the phone holds the key and the browser receives only a short-lived
passport, so the page needs no secure context and can address a node directly.
The gateway remains what is deployed and what the HTTPS client needs today.

## What runs

`apps/lifedrive-gateway`, a Go service on AV1 listening on `127.0.0.1:4810`,
fronted by nginx as `gw.lepan.org`. `*.lepan.org` already resolves through
Cloudflare to AV1, so the name needed no DNS change. `systemd` unit
`lifedrive-gateway`.

Measured through `https://gw.lepan.org/n/5TVMyFk.../`:

- a proxied `entry` call returns minipc's own `node_id`, confirming the request
  reached minipc rather than the gateway's own node;
- `OPTIONS` returns 204 with allow-origin, credentials, methods and headers;
- a `/ws/` upgrade returns `101 Switching Protocols`, which settles the question
  of carrying a WebSocket through a rewritten path prefix.

## Not yet verified

- **Whether Leither's own responses ever contain absolute node URLs.** If any
  response embeds `http://host:port`, the browser will follow it out of the
  gateway and hit mixed content. The entry loader already does this — it builds
  `http://` from the bootstrap `ips` — which is why the shared client bypasses
  it. Other responses have not been audited.

## Rights are enforced natively, and grants work

Measured on gen8, whose drive `9yRvL7oHQ4qaxPFDwDljKeb5pZ0` is authored by the
node itself (`ReyCU...`) because it predates caller-session drives.

The paired device `q9Xd5zys...` began with `Effective Right: 0x04
(DataRight_Read)` and could not commit. After
`mimei setright --mid <drive> <uid> 7` gave it `0x07 (DataRight_Operate)`, the
same device created a folder through the client and `MFSetCid` accepted it. The
drive's author did not change.

The masks are small and `getright` decodes them: `1` Execute, `2` Write, `4`
Read, `7` Operate. The MiMei creation right (`0x07276704`) is a different thing
and is not a per-user mask -- passing it grants something unrelated.

This settles a question that was open since the device registry was removed:
**a device that is not a drive's author can commit to it if granted.** So
per-device identities, multi-device households and real revocation are all
available through Leither's own rights, with no application-level registry. It
also supersedes an earlier note claiming `MMGetRight` reports the same read-only
default for granted and ungranted uids; `getright` reported the grant correctly
here.

The consequence for `lifeDrive-owner.sh --add-device` is that it should grant on
the *recorded* drive MID rather than on a drive it creates itself.

## Traps already paid for

- **A node address is no longer an origin.** `new URL(nodeUrl())` followed by
  `pathname = "/ws/"` threw away the `/n/<nodeid>` prefix and attempted sign-in
  against the gateway root. Append to the node URL; never set its path.
- **A node's published addresses include ones only it can reach.** Leither
  returns LAN, VPN and carrier-NAT addresses beside the public one, in an order
  that varies between lookups. Go's `net.IP.IsPrivate` does not cover RFC 6598
  (100.64.0.0/10), which is what Tailscale hands out, so a filter by range
  picked gen8's Tailscale address and the household returned 502 on some
  requests and 101 on others. Reachability is not a property of an address:
  dial the candidates and keep the one that answers.
- **A wildcard preflight fails a credentialed request.** hprose sets
  `withCredentials` unconditionally, so every LifeDrive call is credentialed, and
  a browser rejects `Access-Control-Allow-Origin: *` on the preflight for one.
  Leither answers OPTIONS with the wildcard, so the gateway answers preflight
  itself, echoing the origin. It touches no other response: the node sets its own
  CORS headers there, and two `Access-Control-Allow-Origin` values are rejected
  exactly like none.

- **A vhost that answers is not the node.** `minipc.lepan.org` returned 200 for
  weeks while terminating on AV1's own Leither, because a wildcard `*.lepan.org`
  block matched it. A marked request appeared twice in AV1's log and never in
  minipc's. Verify a route by looking at the destination's log, not the status
  code.
- **CORS preflight is not implied by CORS.** Leither answers `OPTIONS` with an
  allow-origin but names no allowed headers or methods, so a cross-origin POST
  with `Content-Type: application/json` is blocked before it leaves the browser.
  The client falls back to its local cache and still reports itself connected.
  The gateway must answer preflight itself.
- **`ver=last` serves a compiled MApp until the service restarts.** Republishing
  does not displace it. Test with an explicit `&ver=<n>`.
