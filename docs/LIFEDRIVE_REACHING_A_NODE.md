# Reaching a household node

Status: the current web and iOS source both resolve direct node addresses without
routing through the node-id gateway. The iOS change requires an updated app build. This supersedes the client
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

So resolution is: ask a node for the target node's advertised addresses, verify
the identity at a candidate address, and use it. The web resolver uses app
`health`; the updated iOS resolver uses public `GetVar("", "hostid")` without
loading the interpreted app. The identity check is not optional — `192.168.1.5` exists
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
  > `http://drive.lepan.org` has been blocked by CORS policy: The request client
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
lookup. On a miss it reads the published Leither entry pages in parallel, asks
the advertised providers through public HTTP `GetVar("", "ips", nodeID)`, and
checks candidate identity with `GetVar("", "hostid")`. These checks do not load
the interpreted LifeDrive app. Old gateway cache entries are discarded; there
is no gateway lookup or fallback. Concurrent calls share one resolution task.

**Web** (`leitherRuntime.ts`) keeps the page origin when the page is served by a
node, and otherwise resolves as above from the entry pages. It holds no gateway
at all. A remembered wide address is re-checked once per load against the
household addresses the node itself advertises, because the first address that
answered is not necessarily the right one — a browser that resolved from outside
the house would otherwise keep the public address while sitting next to the node.

**The phone offers the browser its address.** In the updated household flow,
**My devices → Pair a browser** offers
`http://<resolved-host>:<port>/entry?aid=<app>&ver=last&household=1&n=<node-id>`.
This loads the node's published bundle. A LAN address requires the computer to
be on the same network. The legacy scan screen retains the shared
`http://drive.lepan.org/?n=<node-id>` link and a local-network option. The new
household pairing MApp, identity service, and iOS app are installed, and the QR
screen loads through MiniPC’s LAN address. See the
[session implementation record](LIFEDRIVE_SESSION_2026-09-08.md).

## Addressing today

| name | serves | scheme | why |
|---|---|---|---|
| `drive.lepan.org` | the published client, static, from nginx on AV1 | **http only**, DNS-only at Cloudflare | HTTPS would forbid it from reaching any node directly |
| `lifedrive.lepan.org` | the same client, from AV1's Leither | http | entry page: its `setParam` names the application and every node running it |
| `minipc.lepan.org` | the same client, from minipc's Leither | http | second entry page, so no single machine is the way in |
| `gw.lepan.org` | legacy node-id gateway on AV1 | https | not used by current web or updated iOS source; old iOS builds may still contact it |

`drive.lepan.org` answers HTTPS with a `*.cnvpn.us` certificate, which fails
validation for that name. That is deliberate: browsers upgrade `http://` links
when HTTPS works, and an upgraded page cannot reach a node at all.

## Legacy sign-in and why the node id is in the link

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
- **Cloudflare proxying hides which machine answers.** `minipc.lepan.org`
  appeared to work while every request was being served by AV1's wildcard vhost;
  the probe that settled it was a unique query string and AV1's access log.

## Household enrollment extension (0.7.20 and MiniPC fixes)

The household identity service now has a Leither transport instead of requiring a new public HTTPS origin. `household_request` forwards an encrypted, device-signed envelope directly over Leither’s `lapi.InitStubByUrl` Hprose WebSocket client to the fixed loopback identity service (`127.0.0.1:4811/ws3/`). The service exposes only encrypted requests and authorized file chunks; the filesystem mailbox used in 0.7.19 has been removed from the source. Invitations pin a node transport key while clients retain the node-ID discovery described above. Browser sessions persist across restarts and expire after seven days without successful authenticated use; native device identities remain persistent for future photo/file sync. The normal `?n=<node-id>` URL selects the household client after node health reports activation.

Public iOS/browser calls enter Leither through Hprose HTTP `/webapi/`; the identity service also uses `/webapi/` for upstream MiMei operations. `InitStubByUrl` supplies only the local WebSocket connection described above. It is distinct from Leither's public outbound HTTP methods `Proxyget` and `Proxypost`; an anonymous `Proxyget` call on MiniPC requires administrator permission.

On 2026-09-08, the user confirmed successful iPhone household pairing on MiniPC after the systemd setup and native MiMei permission-check fixes. The corrected MApp was backed up and published as version `170` under the same app MID and loaded without restarting Leither. The identity-service binary was updated separately; these later service/installer fixes are not part of npm 0.7.20. Broader device, multi-user isolation, and media/sync acceptance remain separate. MiniPC is the active target until instructed otherwise. See [service setup, validation status, and sync considerations](../apps/lifedrive-identity/README.md).

### Separate household pairing actions

The household **Pair a browser** screen now offers the node-hosted HTTP `/entry?aid=…&ver=last&household=1&n=…` address and opens the scanner. This loads the published client directly; the static `drive.lepan.org` snapshot is a separate deployment and must not be assumed to contain a newly published UI. A LAN URL requires the browser to share that network. **Pair another device** immediately shares an invitation attachment. Both use independent device keys for the same personal drive; browser pairing uses signed QR approval instead of importing a file. These follow-up source changes are built but still need activation and interactive acceptance on the updated phone and service. MiniPC publication stalled before upload; the pending helper was stopped and the previously installed files were restored.
