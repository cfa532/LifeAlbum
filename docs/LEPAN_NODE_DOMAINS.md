# LePan node domains

Why this design, and the alternatives with and without SSL: [LePan download options](LEPAN_DOWNLOAD_OPTIONS.md).

Every LePan node gets its own DNS name under `drive.lepan.org` and its own
certificate, so browsers can download from it directly over HTTPS on TCP 8443,
or on the port the owner sets as `download_https_port`
(the identity service's download relay, `apps/lifedrive-identity/README.md`).
Only the page `https://lepan.org/share/...` → `http://drive.lepan.org/` is
shared by all nodes; file bytes always go straight to the node.

## Who needs one

Only a node whose Leither port is reachable from the internet. Most LePan
nodes sit behind a firewall with nothing forwarded; they never get a record,
use none of the quota, and keep working as they do now (on the LAN, and
through bounded reads on the Leither port). The registrar decides this itself:
it gives a record only to a node it can reach on a public address, and
otherwise answers `lifedrive.domain.not_public`; the node then asks again after
6 hours, so opening the port later is picked up without any action.

## Names

A node's name is

```text
<label>.drive.lepan.org
label = lowercase RFC 4648 base32, no padding, of the first 10 bytes of SHA-256(node ID)
```

for example a 16-character label such as `k3m9...`. Node IDs are 27
case-sensitive characters that may contain `_`; DNS ignores case and
certificates reject `_`, so the ID itself cannot be the label. The label is
derived from the ID, so the node and the registrar compute the same name with
no lookup. The node advertises it in `lifeDrive.download-https.json` (its
`node_ips` `download_https.remote`), which is how clients find it.

## Records and quota

Each node uses one Cloudflare record in the `lepan.org` zone: an `A` record,
DNS-only (never proxied), TTL 60 s, pointing at the node's public IPv4 address.
Certificate validation adds a short-lived `TXT` record
`_acme-challenge.<label>.drive.lepan.org` that is removed when issuance ends.

The `lepan.org` zone allows 200 records on its current Cloudflare plan. The registrar keeps
at most `max_nodes` node records (180, leaving room for LePan's own
records) and refuses further nodes with `lifedrive.domain.quota`. Beyond that
quota a node owner either pays for a `lepan.org` name (a later paid feature) or
uses their own domain and certificate (`download_https_cert`/`key` and their own
`lifeDrive.download-https.json`). A node that has not re-registered for 30 days
loses its record.

## Registrar

`apps/lepan-node-dns` runs on AV1 and holds the only Cloudflare credential: an
API token limited to DNS edit on `lepan.org`, kept in a root-only file on AV1
and created by the owner. Nodes never hold it. It listens on loopback and is
reached at `https://gw.lepan.org/node-dns/v1/` (control requests only; no file
bytes).

- `POST /node-dns/v1/register` `{"node_id": ...}`: the registrar asks AV1's
  Leither for the node's advertised addresses (`GetVar ips <node>`), keeps the
  public IPv4 ones that answer `node_ips` on the node's Leither port with
  `node_id` equal to the ID, and sets the `A` record to the first. It answers
  `{"name": "<label>.drive.lepan.org", "address": ..., "https": <port reachable>}`
  (TCP connection to the address's HTTPS download port, three tries; the node
  sends it as `https_port`, and 8443 is assumed when it does not). Calling it again moves
  the record when the node's address changes.
- `POST /node-dns/v1/acme` `{"node_id": ...}`: the registrar fetches the node's
  challenge values **through Leither's node-to-node transport**, which reaches
  the node by ID rather than by address. Leither refuses an anonymous
  `/entry?...&nid=<node>` ("GetMApp want System user!", checked on AV1
  2026-11-16), so the registrar calls the LifeDrive application on AV1
  (`entry=node_dns_fetch&node=<node>` on loopback), and that entry makes the
  cross-node `RunMApp("node_dns_challenge", {nid: <node>})` the way Tweet's
  peer calls do (verified minipc → gen8 on 2026-11-16). `RunMApp` needs a login
  session: a `BEOpenAppDataNode(ver, mark)` handle is refused ("mmsid is a data-area
  session, not a login identity"). That API is not withdrawn; it opens the node
  identity's own data area, and its second argument is the area's name (`mark`), not an
  application ID, so passing the app ID opens, and with `cur` creates, a separate area. The
  reply arrives with `interface{}` map keys that the entry converts before encoding, and the reply arrives with `interface{}` map keys that
  the entry converts before encoding. The call needs the application's author session
  (`BELoginAsAuthor`, the existing `authSID` helper); the maintainers froze that
  API on 2026-09-03 against new dependencies, so this is a second use of an
  existing one and must move when Leither offers a replacement. It
  publishes the returned values as the `TXT` record, waits until Cloudflare's
  name servers serve them, and answers. The `TXT` record is deleted on
  `POST /node-dns/v1/acme-done` or after 10 minutes.

Why this is safe: a certificate can be issued for a name only with the values
the real node returns over Leither's transport. A forged address in the DHT, or
a stale one, can only point the name at a host that has no certificate for it,
so a visitor's TLS fails instead of reaching an impostor. This relies on
Leither routing `nid` calls to the node that owns that ID; confirm that with
the Leither maintainers before charging for the feature.

Each node may register at most once a minute and request issuance at most six
times a day. Let's Encrypt allows about 50 new certificates per registered
domain per week (renewals are exempt); past that, new nodes wait or LePan asks
Let's Encrypt for a higher limit.

## Node side

The identity service (`node_domain.go`):

1. At start and every 5 minutes, calls `register` and keeps the name. A home
   address can change at any time; the record follows within those 5 minutes
   (plus its 60 s TTL), which is shorter than gen8's own 10-minute DDNS timer.
2. Proceeds only if the registrar's answer says its HTTPS download port is
   reachable from the internet (`"https": true`; the relay opens the port before it has a
   certificate so the registrar can test it). A name without a reachable port
   would send visitors' downloads to a closed port with no fallback, so
   otherwise the node requests no certificate and advertises no HTTPS origin;
   after three misses in a row (15 minutes) it withdraws one it advertised, and
   downloads use bounded reads on the Leither port.
3. Keeps an ACME account key and the certificate under
   `<state_dir>/node-domain/`. When there is no certificate, or it expires
   within 30 days, it orders one for the name from Let's Encrypt (DNS-01),
   holds the challenge values for `node_dns_challenge`, calls `acme`, completes
   the order, writes `cert.pem` and `key.pem`, and calls `acme-done`.
4. Writes `lifeDrive.download-https.json` in its Leither directory with
   `{"remote": "https://<name>:<port>", "lan": []}`, or with an empty `remote`
   when the port is unreachable.

The download relay uses, in order: `download_https_cert`/`key` from the config,
then the node-domain certificate, then the legacy
`/etc/lifedrive-download-https/tls` pair (gen8's `gen8.lepan.org`). Setting
`node_domain: false` in the config turns all of this off.

The node still needs its HTTPS download port (8443 unless `download_https_port`
says otherwise) open on its router or firewall; that is the
owner's action.

## At home

The name points at the node's public address. A browser on the node's own
network reaches it only if the router forwards its own public address back
inside (hairpin NAT); most do. When it does not, the download falls back to
bounded reads over the Leither port. There is no separate LAN record.

## Status

Deployed 2026-11-16 (source uncommitted): `apps/lepan-node-dns` (registrar),
`apps/lifedrive-identity/node_domain.go`, and the `node_dns_challenge` /
`node_dns_fetch` entries (`apps/lifedrive-server/node_domain_entries.go`, app
version 547). Operations: [administrator's manual](LEPAN_NODE_DOMAINS_ADMIN.md).

- The registrar runs on AV1 with a Cloudflare token limited to DNS Edit on
  lepan.org and to AV1's address (token `lepan-node-dns`, no expiry), reached at
  `https://gw.lepan.org/node-dns/v1/`.
- AV1's Leither was upgraded from V0.24.14 to V0.24.74 for this: V0.24.14
  refused the application's cross-node `RunMApp` ("GetMApp want System user!").
  On V0.24.74 it works with the author login (`authSID`). A
  `BEOpenAppDataNode(ver, mark)` handle is a data-area session, not a login,
  and is refused for `RunMApp`; the API itself is not withdrawn. An earlier
  test called it as `("cur", <app ID>)` on minipc (app version 539), which may
  have created a stray node data area named after the app ID there.
- First node: gen8 registered as `ensojervtabjyxlx.drive.lepan.org` →
  183.156.240.213, obtained a Let's Encrypt certificate on the first attempt
  (DNS-01 values read from gen8 over Leither by node ID), and serves it on
  8443; the temporary `TXT` record was removed. gen8's firewall accepts 8443
  from the internet since 2026-11-16; checked from minipc and AV1.
- gen8 keeps its identity state on an NTFS-over-FUSE disk that ignores file
  modes, so `node-domain/key.pem` is readable by any local account there, as
  the rest of that state directory is.
