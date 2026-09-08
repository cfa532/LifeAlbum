# Reaching a household node

Status: running. The web client no longer routes through the node-id gateway;
the iOS client uses it only when discovery fails. This supersedes the client
half of `LIFEDRIVE_NODE_ID_GATEWAY.md`, which still describes the gateway
service itself accurately.

A household's node has no certificate and no stable address. Every client has to
answer the same question — where is this household's node, and by which of its
addresses — and the answers differ because a browser is bound by rules a native
app is not.

## What both clients do

`node_ips` is a DHT lookup, not a registry: it wraps
`lapi.GetVar("", "ips", <node id>)`, so **any** node running the application can
resolve **any** other. Measured against minipc, gen8 and AV1 for two different
household ids, all three answered for both.

So resolution is: ask a node that runs LifeDrive for the household node's
advertised addresses, check that one of them answers `health` with the expected
`node_id`, and use it. The identity check is not optional — `192.168.1.5` exists
on every network, so away from home an address may not fail but answer, from
somebody else's machine.

Addresses are filtered and ordered before they are tried:

| range | treatment | why |
|---|---|---|
| `127.0.0.0/8`, `::1`, `169.254.0.0/16` | dropped | can only mean this device |
| `100.64.0.0/10` | dropped | Tailscale's range; reachable only from inside that tailnet, a full timeout to discover otherwise |
| `10/8`, `172.16/12`, `192.168/16` | tried **first** | the household's own network |
| everything else | tried after | the public address |

Household addresses go first so that a router which hairpins its own public
address cannot send local traffic out to the internet and back.

## Why the address matters more than anything else

Measured on one household's own Mac, on the same LAN as the node, fetching the
same 388 KB file:

| route | throughput | TCP connect |
|---|---|---|
| `192.168.5.4:8080` (LAN) | 11.6 MB/s | 4.9 ms |
| `125.229.161.122:8080` (its public address) | 31.8 KB/s | **1.5 s** |
| the node's own loopback | 230 MB/s | — |

364× between the two routes, from one machine, over one file. The node is not
slow and the household's bandwidth is not the limit: the public address is
reached by the router sending traffic out and back to a machine beside it, and a
consumer router hairpins on its CPU. A second and a half to complete a handshake
with a node in the same room is the shape of the problem.

From a well-connected server 39 ms away, a single connection to the public
address moved about 2.5 KB per round trip (65 KB/s), while four connections in
parallel moved ~314 KB/s. That path is latency-bound per connection rather than
bandwidth-bound. It does not generalise: from a congested path, four connections
were no faster than one. Parallel range requests were tried and dropped for
exactly that reason.

## What a browser may not do

A native client dials whatever address it likes. A page carries an **origin**,
and the browser enforces rules between address classes.

- **An HTTPS page may not load `http://<host>:<port>`.** Every address Leither
  advertises is exactly that, so a client served over HTTPS can only reach a
  drive through something holding a certificate — which means a machine in the
  middle of a household's files.
- **An insecure page served from a public address may not reach a private one.**
  Chrome states it plainly:

  > Access to fetch at `http://192.168.5.4:8080/…` from origin
  > `http://drive.inoku.uk` has been blocked by CORS policy: The request client
  > is not a secure context and the resource is in more-private address space
  > `local`.

Private Network Access only *considers* such a request when the initiator is a
secure context, and then the device opts in with
`Access-Control-Allow-Private-Network: true`. Leither V0.24.14 does not send
that header on any path, and `strings` on the binary finds no occurrence of it,
so the feature is not compiled in.

The two rules close on each other: HTTP reaches the public address and never the
LAN; HTTPS could reach the LAN, with a Leither change, but never the public
address. **A shared client on a public name cannot have both.** What escapes it
is a page whose own origin is already private — served by the node itself, where
the question never arises.

## What each client does

**iOS** (`NodeEndpoint`) remembers the last direct address and returns it with no
lookup at all. On a miss it asks the gateway's `node_ips`, and if the gateway
says nothing, walks the published entry pages instead. Only a direct address is
remembered; the gateway is a way through, never an answer.

**Web** (`leitherRuntime.ts`) keeps the page origin when the page is served by a
node, and otherwise resolves as above from the entry pages. It holds no gateway
at all. A remembered wide address is re-checked once per load against the
household addresses the node itself advertises, because the first address that
answered is not necessarily the right one — a browser that resolved from outside
the house would otherwise keep the public address while sitting next to the node.

**The phone offers the browser its address.** The scan screen shows the link to
open on a computer: `http://drive.inoku.uk/?n=<node id>` by default, and — only
when this phone reached its node on a household address — a *Local network*
choice giving `http://<lan address>:8080/entry?aid=<app>&ver=last`. That second
page is served by the node, so its origin is private and the browser is fast for
the same reason the phone is.

## Addressing today

| name | serves | scheme | why |
|---|---|---|---|
| `drive.inoku.uk` | the published client, static, from nginx on AV1 | **http only**, DNS-only at Cloudflare | HTTPS would forbid it from reaching any node directly |
| `lifedrive.inoku.uk` | the same client, from AV1's Leither | http | entry page: its `setParam` names the application and every node running it |
| `minipc.inoku.uk` | the same client, from minipc's Leither | http | second entry page, so no single machine is the way in |
| `gw.inoku.uk` | the node-id gateway on AV1 | https | iOS discovery and last-resort route; no longer in the web client |

`drive.inoku.uk` answers HTTPS with a `*.cnvpn.us` certificate, which fails
validation for that name. That is deliberate: browsers upgrade `http://` links
when HTTPS works, and an upgraded page cannot reach a node at all.

## Sign-in and why the node id is in the link

`qr_login_deposit` requires `requireAccess(c, "modify", "drive")` **and**
`ownsDrive(c, access)`: the depositor must own the drive on the node receiving
the deposit. So the phone can only deposit at home, and the browser must poll
the same node — which means it has to know which node before anything is
scanned. Nothing flows back from the phone to tell it.

Hence `?n=<node id>` in the handed-out link, remembered afterwards so the bare
address works, and forgotten on sign-out. A rendezvous that let the browser know
nothing would need a new unauthenticated entry on the server, holding only the
sealed envelope; it is not built.

## Traps already paid for

- **hprose sets `withCredentials` on every cross-origin request** and offers no
  way to disable it (`hprose-html5.src.js:5526`). A node answers
  `Access-Control-Allow-Origin: *`, and a browser refuses a wildcard on a
  credentialed request — so every call reached the node and died in preflight,
  and the page reported a node it had just health-checked as unreachable. The
  flag is refused on `XMLHttpRequest.prototype`; nothing here uses cookies.
- **A static copy of the client drifts silently.** `/var/www/lifedrive` on AV1
  is a hand-copied snapshot and fell a whole feature behind the published
  application with no signal. Publish and copy together, or the URLs disagree.
- **The published application must be republished after every client build.**
  `~/tweet/lifeDrive/` on minipc holds the web bundle; `./lifeDrive.sh` uploads,
  backs up and publishes it. Copying to nginx updates one of three URLs.
- **A page served by Leither hands the client a bare `host:port`,** which is a
  different origin from the page. Everything then goes cross-origin, which is
  how the credentials trap above was found.
- **Cloudflare proxying hides which machine answers.** `minipc.inoku.uk`
  appeared to work while every request was being served by AV1's wildcard vhost;
  the probe that settled it was a unique query string and AV1's access log.

## Household enrollment extension (0.7.19)

The household identity service now has a Leither transport instead of requiring a new public HTTPS origin. `household_request` forwards an encrypted, device-signed envelope directly over Leither’s `lapi.InitStubByUrl` Hprose WebSocket client to the fixed loopback identity service (`127.0.0.1:4811/ws3/`). The service exposes only encrypted requests and authorized file chunks; the filesystem mailbox used in 0.7.19 has been removed from the source. Invitations pin a node transport key while clients retain the node-ID discovery described above. Browser sessions are per-tab and expire after eight hours; native device identities remain persistent for future photo/file sync. The normal `?n=<node-id>` URL selects the household client after node health reports activation.

See [service setup and sync considerations](../apps/lifedrive-identity/README.md). The 0.7.19 candidate was validated on MiniPC: the interpreted app renders and the browser encryption code completed a round trip through the local relay. Household enrollment and device/media acceptance remain separate from that compatibility check.
