# Reaching a household node

Status: the current web and iOS source both resolve direct node addresses without
routing through the node-id gateway. The iOS implementation described here was
installed on cPhone on 2026-10-06; the user confirmed shared-drive access over 5G.
This supersedes the client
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
address is less likely to send local traffic out to the internet and back.
On iOS, LAN addresses get a 250 ms head start; public addresses then race
independently rather than waiting for every private address to fail.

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

**iOS** (`NodeEndpoint`) returns a cached direct address immediately while
refreshing discovery at most once a minute. Without a cached route, callers
wait for shared discovery. It reads the published Leither entry pages in parallel, asks
the advertised providers through public HTTP `GetVar("", "ips", nodeID)`, and
checks candidate identity with `GetVar("", "hostid")`. These checks do not load
the interpreted LifeDrive app. Old gateway cache entries are discarded; there
is no gateway lookup or fallback. Concurrent calls share one resolution task.
LAN and public candidates race in separate groups, each probing at most four
addresses at a time. The public group starts after a 250 ms LAN head start,
or immediately when no LAN addresses exist. The first matching node wins.
`NWPathMonitor` clears the cached address and cancels obsolete discovery after
a network change; a generation check prevents a waiting caller from accepting
a result from the old network. The monitor's initial callback establishes the
baseline without discarding the startup cache.

A household transport failure retires the address used by that request before
the existing read-only retry. If another request has already found a different
address, the late failure leaves that newer route intact. Cancelling a screen
does not retire its route. These changes apply to the shared iOS resolver and
household transport, including network-drive operations.

**Web** (`leitherRuntime.ts`) keeps the page origin when the page is served by a
node, and otherwise resolves as above from the entry pages. It probes candidate
addresses four at a time and takes the first that answers as the node; one at a
time, every dead address cost its whole 6 s
timeout in turn. It holds no gateway at all. A remembered wide address is re-checked once per load against the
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

## Remote shared drives through the node (iOS, 2026-10-06)

The always-on household node is the SMB client. The phone can be on another
Wi-Fi network or mobile data: only the node needs a route to the shared drive's
private address. This reuses the existing network-drive service and household
transport; the October 6 change improves iOS discovery and recovery without
requiring a new server API or node deployment.

```mermaid
flowchart LR
    Phone["Paired iOS app · Wi-Fi or mobile data"]
    Node["Household node · Leither endpoint"]
    Service["Identity service · node loopback"]
    Share["NAS or shared folder · node's LAN"]
    Phone <-->|"Signed requests in encrypted household envelopes"| Node
    Node <-->|"household_request"| Service
    Service <-->|"SMB · TCP 445"| Share
```

### Requests and file access

The Files menu's **New connection** searches the node's LAN using
`network.discover`, enumerates shares with `network.shares`, and saves a
connection with `network.add`. A native device manager must authorize connection
management. Discovery and setup therefore do not require the phone to be on the
share's LAN either.

`network.list` returns the caller's linked drives; `network.browse` lists a
folder, `network.preview` obtains a derivative, and `network.read` fetches a
bounded file range. iOS sends these through `DriveClient.householdCall` and
`HouseholdClient`, with the node ID and enrolled device proof. In Leither mode,
network-file bytes return inside the encrypted household response. They do not
use the ordinary personal-drive HTTP media route. The node opens SMB locally;
the phone never receives a direct SMB URL or needs to mount the share.

The originals remain on the source share. Browsing and streaming do not first
import the entire drive into LifeDrive. Existing iOS listing and media caches
remain scoped to the account, drive connection, path and file version; explicit
downloads can retain local copies. Reads check file size/modification version
so a changing source produces a refresh error instead of silently mixing ranges.

### Authority and recovery

SMB passwords are stored as authenticated ciphertext in the node's protected
state, bound to the node key, user and connection. Listing a connection does
not return its password. Explicit guest connections store no account credentials.
The node checks ownership and active device access, and rechecks access after
SMB I/O before returning bytes. SMB targets are restricted to private addresses
on port 445. No public SMB listener or SMB port forwarding is introduced.

The existing single retry covers read-only network operations, now including
share enumeration. Each retried household request gets a fresh signed envelope.
Connection add, rename and removal are not automatically replayed. Network
changes invalidate routing rather than clearing the user's linked drives or
requiring pairing again. A failed remote refresh can retain cached listings;
it does not mean the share is reachable or that uncached bytes are available.

This is read-only access inside the app. Writing files to the SMB share and
mounting it as a remote operating-system drive are separate capabilities.
The node and share must both be online, with an internet path from the phone to
the node. Address discovery does not traverse arbitrary NAT or carrier NAT;
no relay, VPN or automatic router configuration was added. Throughput depends
on the node's upstream connection, the mobile path and the SMB server. The node
is trusted to read the share; this does not hide its contents from the node owner.

### Installation and verification

On 2026-10-06 (Asia/Taipei), the iOS Simulator build, signed iPhone Release
build, signature verification, localization consistency check and whitespace
check passed. The updated **LePan 0.7.26 (74)** was installed in place on
**cPhone (iPhone 13)**, and device inventory confirmed the installed bundle.
The build number was unchanged, so version 74 alone does not distinguish this
installation from the earlier build with the same number.

After installation, the user reported: **“it worked over 5G mobile network.”**
This records user-confirmed remote shared-drive access on a physical iPhone.
It does not establish throughput, uninterrupted Wi-Fi/5G switching during a
transfer, every preview/media format, or operation behind otherwise unreachable
NAT. No automated tests were run. Web behavior was not changed, and Android received the same discovery and
recovery changes afterwards with the shared-drive module (see its README);
their generated translation catalogs include the shared new help text. No
installer, node update or App Store release was published for this change.

Implementation: [node discovery](../apps/lifedrive-ios/LifeDrive/Core/NodeEndpoint.swift),
[household transport](../apps/lifedrive-ios/LifeDrive/Core/HouseholdIdentity.swift),
[retry policy](../apps/lifedrive-ios/LifeDrive/Core/HproseClient.swift),
[network media](../apps/lifedrive-ios/LifeDrive/Core/NetworkMedia.swift), and
[SMB service](../apps/lifedrive-identity/network_drives.go).

## Addressing today

All of these serve the **same client**. None of them is a particular household's
node: a browser or phone is tied to a node only when it is paired by an app
device, and a share link carries its node as `?n=<node-id>`.

| name | serves | scheme | notes |
|---|---|---|---|
| `drive.lepan.org` | the client, as a Leither boot page: nginx on AV1 proxies it to AV1's Leither | **http only**, DNS-only at Cloudflare | Bound to the application with `mimei setdomain` on 2026-10-05, so its page source carries the node list in `window.setParam`. The international entry name. |
| `drive.lepan.org.cn` | the same client, as a Leither boot page: nginx on the Shanghai mirror proxies it to that server's own Leither (port 4803) | **http only**, Aliyun DNS on the ICP-filed domain | Bound 2026-10-30; the Mainland counterpart of `drive.lepan.org`, so first-run discovery does not depend on reaching AV1. The current iOS and Android clients fetch both names in parallel. |
| `lifedrive.lepan.org` | the same client, from AV1's Leither | http | legacy: still hardcoded in already-installed iOS and Android builds, so it stays until they age out |
| `minipc.lepan.org` | the same client, from minipc's Leither | http | legacy, as above |
| `<base32 of node id>.nodes.lepan.org` | one node's own address | https | per-node Cloudflare record, DNS-only; used for photo upload |
| `gw.lepan.org` | legacy node-id gateway on AV1 | https | not used by current web or updated iOS source; old iOS builds may still contact it |

`drive.lepan.org` answers HTTPS with a `*.cnvpn.us` certificate, which fails
validation for that name. That is deliberate: browsers upgrade `http://` links
when HTTPS works, and an upgraded page cannot reach a node at all.

### Where the node list comes from

A Leither node serves a **boot page** for any domain bound to an application with
`mimei setdomain`. That page's source carries `window.setParam({...})`, whose
`addrs` lists, grouped by node, the addresses of every node running the
application, and whose `mid` is the application. This is how TweetWeb works: the
page is its own bootstrap, so a client needs no hardcoded list of nodes to ask.
`index.html` here already reads it through `window.getParam()`, and
`leitherRuntime.ts` uses `param.ips` as its first seeds.

`lifedrive.lepan.org` and `minipc.lepan.org` existed only because
`drive.lepan.org` was a static host with no `setParam`, so the clients hardcoded
these two names as places to read the list from. `drive.lepan.org` is now itself a
Leither boot page, and the web, iOS and Android clients read the list from it:
the web client from its own page (`param.ips`), iOS and Android by fetching
`http://drive.lepan.org` and, in parallel, its Mainland mirror
`http://drive.lepan.org.cn`. No client names any other node. Operator
overrides remain (`lifedrive.entry-nodes` in the web client's `localStorage`,
`lifedrive.bootstrap-pages` in iOS defaults).

**Binding `drive.lepan.org`, done 2026-10-05 on AV1.** Run in `/root/demo` on AV1's
Leither:

```
./Leither mimei setdomain --mid FKI2uZtAp6ZjUeecxQ4PvBq4bvK drive.lepan.org
```

`setdomain` verifies a name before binding it by requesting
`GET http://<name>/getvar?name=hostid` and recording the host id that answers. A
static nginx host answers that request with its `index.html`, and the bind fails
with `cannot get hostid ... is not a nomarl leither node!`. Like
`minipc.lepan.org` (see `deploy/nginx/lifedrive-entry-minipc.conf`), the name must
resolve to the machine running the command at the moment it is bound, because the
host id is read from whatever answers.

**AV1 nginx** (`/etc/nginx/sites-enabled/lifedrive-web`) now sends everything for
`drive.lepan.org` to Leither, with `Host` passed through because Leither matches
a bound name on it:

```nginx
server_name drive.lepan.org;
location / {
    proxy_pass http://127.0.0.1:4801;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    add_header Cache-Control "no-cache, must-revalidate";
}
```

`/var/www/lifedrive` is no longer served, so the hand-copied static snapshot can
no longer drift behind the published application: a publish on the publisher node
is the only deploy, and AV1's Leither syncs it. The old static vhost is saved at
`/root/demo/deploy-backups/lifedrive-web.enabled.nginx.20261005-static-final`.

**The bundle.** Leither answers `/lifedrive.js` at a bound domain's root with the
boot page, so the build's loader no longer special-cases `drive.lepan.org`. Every
page loads the bundle from the node's own `/mm/<aid>:last/lifedrive.js`, the
first node in the page's `ips`. That is served uncompressed (about 884 KB); from
AV1 to minipc it took 0.3 s, and from a LAN browser 0.1 s. nginx's gzip no longer
applies to it.

**Consequences to remember:**

- Installed iOS and Android builds still hardcode `lifedrive.lepan.org` and
  `minipc.lepan.org`, so those names and their vhosts stay until those builds
  have aged out.
- A first-time lookup depends on an entry page — `drive.lepan.org` on AV1 or
  `drive.lepan.org.cn` on the Shanghai mirror — so on one of them being
  reachable. A remembered node address still works without either.
- `inoku.uk` is no longer used. Its names (`drive`, `registry`, `gw`, the bare
  domain and `*.inoku.uk`) were removed from the AV1 nginx `server_name` lists on
  2026-10-05; the matching `lepan.org` names are unchanged. Backups are in
  `/root/demo/deploy-backups/nginx-pre-inoku-removal-20261005/`.

### Seeing where a share link's time goes

A web share link (`#share=<token>`) shows a corner readout with a running clock
from the start of navigation and one line per step: page load, each address tried
during node lookup (and whether it answered), the node lookup total, and
`share_open`. It removes itself as soon as the lookup returns a usable address, so
it remains only when something is wrong. It lives in `src/openTrace.ts`.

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
