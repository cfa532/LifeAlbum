# LePan download options: with and without SSL

How a visitor downloads what a LePan owner shares, which designs were tried
between 2026-11-14 and 2026-11-16, and why the current one was chosen. The
transfer rules this follows are in `AGENTS.md` ("Public file transfer rules");
the details of each piece are in the documents linked at the end.

## The rules every option had to meet

- File bytes go **directly between the visitor and the node** that holds them.
  The share page may come from AV1, but no file byte passes through
  Cloudflare, AV1 or any other relay.
- The node exposes **its Leither port** to the internet and nothing else, with
  one exception: a node with its own certificate may serve HTTPS downloads on
  **TCP 8443**, or on another port its owner sets (`download_https_port`) when
  8443 is taken or cannot be forwarded. "8443" below means that port.
- Leither runs **one call at a time per application**. Measured on gen8 on
  2026-11-16: a `health` call waited 28.6 s behind a 29.6 s, 688 MB download
  served by one LifeDrive entry. Anything long-running must not hold that slot.
- Leither does not serve TLS on its own port, and has no streaming proxy
  (`Proxyget` returns the whole body as one string).
- The share page is plain HTTP (`http://drive.lepan.org`), so it can reach a
  node's plain-HTTP Leither port. An HTTPS page could not.

## What LePan does now (0.7.92)

There are three kinds of share, and two kinds of node.

| | Node **with** SSL (own certificate, 8443 open) | Node **without** SSL |
|---|---|---|
| **Files share** (published snapshot) | Each file downloads from Leither's `/mm/` route on the Leither port. Any size. | Same. Any size. |
| **Network-drive share**, one file | Streamed over HTTPS from `https://<name>:8443`. Any size, resumable. | Read in the browser in 4 MiB calls on the Leither port, then saved. Any size the browser can hold. |
| **Network-drive share**, folder ZIP | One ZIP64 streamed over HTTPS from 8443. No size limit, resumable. | ZIP built in the browser from 4 MiB reads. **Up to 4 GiB** or 65,535 entries; a larger folder is refused at once, and its files can still be downloaded one by one. |
| **Owner's own downloads** (Files, Synced devices) | Folder ZIP64 or file streamed from 8443, no limit. | Read over the Leither port; folder ZIP built in the browser, up to 4 GiB. |

For most owners, who have no certificate, the 4 GiB folder limit on a
network-drive share is enough. **An owner who needs to share a larger folder
without SSL shares it from Files instead**: each file then downloads at any
size straight from the node, and a LePan recipient can save the whole share to
their own node. What a Files share does not offer is one ZIP of the whole
folder.

"With SSL" means one of:

- a **lepan.org name**: `<label>.drive.lepan.org` with a Let's Encrypt
  certificate, obtained automatically by a node whose Leither port and 8443
  are reachable from the internet
  ([node domains](LEPAN_NODE_DOMAINS.md), [admin manual](LEPAN_NODE_DOMAINS_ADMIN.md));
  the lepan.org zone holds 200 records, so this is limited to 180 nodes and is
  planned as a paid feature beyond that;
- the owner's **own domain and certificate** (`download_https_cert`/`key` in
  the identity config and their own `lifeDrive.download-https.json`).

Network-drive shares are not switched to Files shares automatically. When a
node offers no HTTPS, the share screen on web, iOS and Android says that a
folder downloads as a ZIP of up to 4 GB, names the port to forward to lift that,
and suggests copying the folder to Files instead (owner's decision,
2026-11-17). The Help page's "Use LePan away from home" section and the
installer README describe the same three levels: nothing forwarded (LAN only),
the Leither port, and the Leither port plus the HTTPS port.

A node advertises HTTPS only while the registrar can reach its 8443 from the
internet, so a visitor is never sent to a closed port. Without SSL, nothing
needs to be opened beyond the Leither port, and a node behind a firewall with
nothing forwarded needs none of this.

## Options considered

### Without SSL

**Streaming LifeDrive entry on the Leither port** (tried and withdrawn
2026-11-16). One `household_download` entry streamed a network-drive file or
ZIP over 8002 with no size limit. It held the application's only call slot for
the whole download, which stalled every other LifeDrive request on the node
(the 28.6 s `health` wait above).

**Bounded reads, ZIP built in the browser** (chosen for nodes without SSL).
The download is assembled in the visitor's browser from the same 4 MiB
`network_share read` calls that previews and video use; each is a short call,
so other requests run in between. Measured on gen8: a 283 MB video in 37 s
(about 7.7 MB/s, byte-identical), with `health` calls answering in a median of
91 ms and at most 222 ms meanwhile. Limits: the classic ZIP format stops at
4 GiB, and the browser holds the archive in memory until it is saved. Writing
straight to disk or ZIP64 streaming in the page would need the File System
Access API or a service worker, which need a secure (HTTPS) page; the share
page is HTTP.

**dTweet's tus-server relay on TCP 8010** (how LePan worked until 2026-11-16).
The identity service built the ZIP64 and dTweet's tus-server relayed it from
port 8010. This is how a 76 GB, 1,700-file folder was downloaded. Rejected: it
depends on another project's service and opens a second public port. The
owner chose to stay on the Leither port.

**A LAN-only relay in the identity service** (built and dropped 2026-11-16).
The relay moved into LifeDrive itself, bound only to private addresses on a
port of 8000 or above that it chose and cached, for the owner's downloads at
home. Dropped once 8443 became the HTTPS download port, which serves home and
internet alike.

**Share from Files** (kept, and the answer for large folders without SSL). A
published share is content on the node's Leither, served by Leither's own
`/mm/` route without the application, so each file downloads at any size.

### With SSL

**HTTPS share page through the gateway** (`https://gw.lepan.org`, 2026-11-14
to 11-16). The page had no browser warning, but an HTTPS page cannot reach a
node's plain-HTTP port, so every byte went through Cloudflare and AV1.
Rejected by the direct-transfer rule; share links went back to the HTTP page,
and the owner accepted Chrome's "not secure" warning there.

**A separate HTTPS listener in front of the tus-server** (gen8, 2026-11-15).
`lifedrive-download-https` on 8443 with a certificate for `gen8.lepan.org`,
forwarding to 8010. Superseded by the identity service's own relay; it is
stopped and disabled, and its DNS records are deleted.

**The identity service's HTTPS relay on 8443** (chosen). It serves only
`/lifedrive/download/<ticket>`, streams ZIP64s of any size, resumes, and loads
its certificate on every handshake, so renewal needs no restart.

**One name, `drive.lepan.org`, for every node** (not possible). A name
resolves to one address and a browser checks the certificate against the name
it connected to, so a direct HTTPS connection needs a name that points at that
node. Under one name every byte would pass through AV1.

**A name per node** (chosen). Plain DNS records and Let's Encrypt
certificates are free; the limits are the zone's 200 records, Let's Encrypt's
roughly 50 new certificates a week per domain, and home addresses that
change. A node re-registers every 5 minutes, so its record follows an ISP
address change within about 5 minutes. Pointing the name at a node's own
dynamic-DNS name (gen8's `gen8.leither.uk`) was considered: it only helps
nodes that already have one, and gen8's updates every 10 minutes, so it would
not have been faster.

**Running our own DNS for `drive.lepan.org`** (considered, not needed). Names
that carry the address, answered by a small DNS server on AV1, would avoid
per-node records entirely. Not needed while the zone has room.

**How the registrar proves a certificate request comes from the node**
(chosen: Leither's cross-node call). The registrar on AV1 reads the node's
challenge values through the LifeDrive application's cross-node
`RunMApp("node_dns_challenge", {nid: <node>})`, which Leither delivers to the
node that owns the ID. An anonymous `/entry?...&nid=` is refused ("GetMApp want
System user!"); a `BEOpenAppDataNode` handle is a data-area session, not a
login, and is refused for `RunMApp`; the application's author login works on
Leither V0.24.74, and AV1's Leither was upgraded from V0.24.14 for it. Logging
the registrar in as AV1's system user with its host key was considered and not
needed.

## Where the details are

- [Shared links](LIFEDRIVE_SHARED_LINKS.md): the share page, links and transfer design.
- [LePan node domains](LEPAN_NODE_DOMAINS.md) and the [administrator's manual](LEPAN_NODE_DOMAINS_ADMIN.md).
- [gen8 HTTPS downloads](LEPAN_GEN8_DOWNLOAD_HTTPS.md): gen8's firewall, certificate history and discovery file.
- `apps/lifedrive-identity/README.md`: tickets, the relay, ZIP64 and resuming.
- Leither's one-call-at-a-time behaviour: section "One Call at a Time per
  Application" in `Leither/cfa532-docs/reference/LEITHER_AND_MIMEI.md`.
