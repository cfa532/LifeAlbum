# LePan node domains: system administrator's manual

This manual is for whoever runs LePan's infrastructure (AV1 and the
`lepan.org` Cloudflare zone) and for node owners who open their node to the
internet. The design and its reasoning are in
[LePan node domains](LEPAN_NODE_DOMAINS.md).

## 1. What the service does

A LePan node whose Leither port is reachable from the internet gets:

- a name, `<label>.drive.lepan.org`, where `label` is derived from its node ID;
- one Cloudflare `A` record for that name, DNS-only, pointing at its public IPv4;
- its own Let's Encrypt certificate for that name, renewed automatically;
- HTTPS downloads of any size on TCP 8443, or a port the owner chooses (the identity service's download relay).

A node behind a firewall with nothing forwarded gets none of this and needs
none of it. It keeps working on its LAN, and its shares download through
bounded reads on the Leither port.

The pieces:

| Piece | Where | What it does |
| --- | --- | --- |
| `lepan-node-dns` (`apps/lepan-node-dns`) | AV1 | The registrar. Holds the only Cloudflare token. Writes `A` and ACME `TXT` records. |
| nginx location `/node-dns/v1/` | AV1, `gw.lepan.org` | Publishes the registrar. Control requests only. |
| LifeDrive app entries `node_dns_challenge`, `node_dns_fetch` | every node (published app) | Let the registrar read a node's certificate challenge through Leither, by node ID. |
| Identity service (`node_domain.go`, `download_relay.go`) | every household node | Registers, obtains and renews the certificate, serves HTTPS on 8443, advertises the name. |

## 2. One-time setup on AV1

Do these as root on AV1 (`ssh root@47.245.61.67`).

### 2.1 Cloudflare token (owner)

The owner creates the token in the Cloudflare dashboard; nobody else types,
copies or stores it.

1. **My Profile → API Tokens → Create Token → Custom token.**
2. Permissions: **Zone → DNS → Edit**. Zone resources: **Include → Specific
   zone → lepan.org**. Nothing else.
3. Optional: **Client IP Address Filtering → Is in → 47.245.61.67**.
4. Copy the token once, into the file in 2.3. Cloudflare will not show it again.

Also note the **Zone ID** of `lepan.org` (zone Overview page, right column).
It is not secret.

### 2.2 Install the binary

From a source checkout (on the build machine):

```bash
cd apps/lepan-node-dns
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags='-s -w' -o lepan-node-dns .
scp lepan-node-dns deploy/lepan-node-dns.service deploy/config.example.json deploy/nginx-node-dns.conf root@47.245.61.67:/root/
```

On AV1:

```bash
useradd --system --no-create-home --shell /usr/sbin/nologin lepan-node-dns
install -m 0755 /root/lepan-node-dns /usr/local/libexec/lepan-node-dns
install -d -m 0750 -o root -g lepan-node-dns /etc/lepan-node-dns
install -d -m 0700 -o lepan-node-dns -g lepan-node-dns /var/lib/lepan-node-dns
install -m 0640 -o root -g lepan-node-dns /root/config.example.json /etc/lepan-node-dns/config.json
install -m 0644 /root/lepan-node-dns.service /etc/systemd/system/lepan-node-dns.service
```

### 2.3 Configure

Edit `/etc/lepan-node-dns/config.json` and set `zone_id`. The other values are
correct for AV1:

| Key | Value | Meaning |
| --- | --- | --- |
| `listen` | `127.0.0.1:8095` | Loopback only; the service refuses anything else. |
| `zone_id` | lepan.org's zone ID | From 2.1. |
| `token_file` | `/etc/lepan-node-dns/cloudflare.token` | The token, nothing else in the file. |
| `zone` | `drive.lepan.org` | Names are `<label>.drive.lepan.org`. |
| `leither` | `http://127.0.0.1:4801` | AV1's own Leither (it runs the LifeDrive app). |
| `app_id` | `FKI2uZtAp6ZjUeecxQ4PvBq4bvK` | LifeDrive's application ID. |
| `max_nodes` | `180` | Node records allowed; the zone holds 200 records on the current plan, and LePan's own use about a dozen. |
| `state_file` | `/var/lib/lepan-node-dns/nodes.json` | Node records; back it up. |

Create the token file without the token appearing in shell history or the
process list (the owner types it at the prompt):

```bash
install -m 0640 -o root -g lepan-node-dns /dev/null /etc/lepan-node-dns/cloudflare.token
read -rs -p 'Cloudflare token: ' t && printf '%s\n' "$t" > /etc/lepan-node-dns/cloudflare.token; unset t; echo
```

### 2.4 Start it and publish it

```bash
systemctl daemon-reload
systemctl enable --now lepan-node-dns
journalctl -u lepan-node-dns -n 5 --no-pager
```

The log should end with `lepan-node-dns listening on 127.0.0.1:8095 for drive.lepan.org (0 of 180 node records)`.

Add the contents of `/root/nginx-node-dns.conf` inside the `server` block of
`/etc/nginx/sites-enabled/lifedrive-gw` (the `gw.lepan.org` server), then:

```bash
nginx -t && systemctl reload nginx
curl -s -X POST -d '{}' https://gw.lepan.org/node-dns/v1/register
```

The last command must answer `{"error":"lifedrive.request.invalid_node_id"}`.

## 3. What a node needs

The node runs a LifeDrive release whose identity service has
`node_domain.go`, and the published LifeDrive app has the
`node_dns_challenge` entry. Then it needs only its router or firewall:

- **The Leither port forwarded from the internet** (gen8: 8002). Without it the
  node is refused as `not_public` and nothing else happens.
- **TCP 8443 forwarded** to the node, for the HTTPS downloads themselves, or the
  port set in 3.1.

Nothing has to be configured on the node. Within 5 minutes of starting (or 6
hours after the port was opened, if it was refused before), the identity
service logs:

```text
node domain: <label>.drive.lepan.org at <public address>
download relay: listening on :8443 (HTTPS)
```

Check from outside the node's network:

```bash
curl -s -o /dev/null -w '%{http_code}\n' "https://<label>.drive.lepan.org:8443/lifedrive/download/$(printf '%043d' 0)"
```

`403` means the name, the certificate and the port all work.

To compute a node's name without asking anyone:

```bash
python3 -c 'import hashlib,base64,sys; print(base64.b32encode(hashlib.sha256(sys.argv[1].encode()).digest()[:10]).decode().lower().rstrip("=")+".drive.lepan.org")' <node-id>
```

### 3.1 Using a port other than 8443

Use another port when 8443 is already taken on the node or cannot be forwarded
on the router. The identity service's iPhone photo listener also defaults to
8443 (`photo_upload_listen`), so a node with photo upload set up needs one of the
two moved; minipc is such a node. In the identity config
(`<Leither root>/.lifedrive-household/identity.json`, or `/etc/lifedrive/identity.json`
on gen8), set:

```json
"download_https_port": 8444
```

Any TCP port from 1 to 65535 that is free on the node; the service refuses to
start with a value outside that range. Then forward that port on the router, open
it in the node's firewall, and restart only the identity service:

```bash
sudo systemctl restart lifedrive-identity
```

Within 5 minutes the node registers again, the registrar tests the new port from
the internet, and the node advertises `https://<name>:<port>`. Remove the setting
to go back to 8443. The certificate does not depend on the port.

### Opting out, or using your own domain

In the identity config (`/etc/lifedrive/identity.json` on gen8):

- `"node_domain": false` turns registration off. The node keeps any
  certificate it already has.
- `"download_https_cert"` and `"download_https_key"` point at your own
  certificate for your own domain. That also turns registration off. Write
  your own `lifeDrive.download-https.json` in the Leither directory:
  `{"remote": "https://<your-name>:<port>", "lan": []}`.

Restart the identity service after changing its config (`sudo systemctl restart lifedrive-identity`).

## 4. Day-to-day operation

### Where things are

| What | Where |
| --- | --- |
| Registrar log | AV1: `journalctl -u lepan-node-dns` |
| Registered nodes | AV1: `/var/lib/lepan-node-dns/nodes.json` (node ID → name, address, record ID, last seen) |
| Node's status | node: `journalctl -u lifedrive-identity \| grep 'node domain'` |
| Node's certificate | node: `<state_dir>/node-domain/cert.pem`, `key.pem`, ACME `account.key` |
| What clients are told | node: `lifeDrive.download-https.json` in the Leither directory |

Count the records in use:

```bash
python3 -c 'import json; print(len(json.load(open("/var/lib/lepan-node-dns/nodes.json"))))'
```

### Automatic behaviour

- Each node re-registers every 5 minutes; a changed public address moves its
  `A` record within that time (TTL 60 s).
- A node not seen for 30 days loses its record and its place in the quota.
- Certificates are renewed when they have less than 30 days left. Renewal needs
  no restart: the relay loads the new pair on the next connection.
- ACME `TXT` records are deleted when issuance finishes, or after 10 minutes.

### Limits

| Limit | Value | What happens |
| --- | --- | --- |
| Node records | `max_nodes` (180) | New nodes get `lifedrive.domain.quota` and retry daily. Raise only if the zone has room; beyond that, a paid name or the node's own domain. |
| Registration rate | 1 per node per minute | `lifedrive.domain.too_often` |
| Issuance rate | 6 per node per day | `lifedrive.domain.too_often` |
| Let's Encrypt new certificates | ~50 per week for `lepan.org` | New nodes' issuance fails and is retried 6 hours later. Renewals are exempt. Ask Let's Encrypt for a higher limit before a large rollout. |

### Removing a node

Stop its registration first (`"node_domain": false`, or uninstall), then on AV1:

```bash
systemctl stop lepan-node-dns
python3 - <<'EOF'
import json; p="/var/lib/lepan-node-dns/nodes.json"; d=json.load(open(p))
r=d.pop("<node-id>"); json.dump(d,open(p,"w"),indent=2); print("delete record", r["record_id"], r["name"])
EOF
systemctl start lepan-node-dns
```

Delete the printed record in the Cloudflare dashboard (DNS → Records, comment
`lepan-node-dns`). Its certificate stays valid until it expires; there is no
need to revoke it unless the node's key was exposed.

### Rotating the Cloudflare token

Create the new token (2.1), write it with the command in 2.3, run
`systemctl restart lepan-node-dns`, and then delete the old token in Cloudflare.
No node is affected.

### Backups

Back up `/var/lib/lepan-node-dns/nodes.json`. Without it the service still
works: nodes re-register within 5 minutes and existing records are found by
name. Only the quota count and record IDs are rebuilt from scratch.

## 5. Troubleshooting

| Symptom | Where | Cause and fix |
| --- | --- | --- |
| `node domain: not reachable from the internet; no name` | node | The registrar could not reach the Leither port at any public address the node advertises, or `hostid` there was another node. Forward the port; it is retried every 6 hours. |
| `node domain: registrar unavailable: ...` | node | AV1, nginx or `lepan-node-dns` is down, or the node has no internet. Check 2.4. |
| `node domain: lepan.org name quota is full` | node | `max_nodes` reached. See Limits. |
| `node domain: certificate not issued: registrar acme: lifedrive.domain.no_challenge` | node | The registrar read no challenge from the node: the published LifeDrive app lacks `node_dns_challenge`, or the node's identity service is older. Update both. |
| `node_dns_fetch: ... unreachable` | AV1 log | Leither on AV1 could not reach the node by ID. Check `Leither` on both; retried after 6 hours. |
| `TXT record not served in time` | AV1 log | Cloudflare slow to publish. Retried after 6 hours. |
| `ACME authorization: ...` | node | Let's Encrypt rejected the challenge, or a rate limit. Read the message; retried after 6 hours. |
| HTTPS download fails from home but works outside | browser | The home router does not hairpin its own public address. Downloads fall back to the Leither port; nothing to fix on LePan's side. |
| `download relay: listening on :8443, no usable certificate yet` | node | Normal before the first issuance; the port is open so the registrar can test it. |
| `node domain: ...; TCP <port> is not reachable from the internet, so HTTPS downloads are not offered` | node | The Leither port is open but the HTTPS download port is not forwarded. Forward it, or choose another port (3.1); the next round (5 minutes) picks it up. |
| `download relay: off: listen tcp :8443: bind: address already in use` | node | Another listener (often the photo listener's default) holds the port. Set `download_https_port` (3.1). |

## 6. Security notes

- The Cloudflare token exists only in `/etc/lepan-node-dns/cloudflare.token` on
  AV1, readable by root and the service. Never put it in a command line, a log,
  a repository, a node, or a support message.
- Certificates are issued only with challenge values read from the node itself,
  through Leither's node-to-node transport, addressed by node ID. A forged or
  stale address can only point a name at a host without its certificate, which
  visitors see as a TLS error. This depends on Leither delivering `nid` calls to
  the node that owns the ID: confirm with the Leither maintainers before
  charging for the feature.
- That cross-node call uses the application's author session
  (`BELoginAsAuthor`), an API Leither has frozen against new dependencies. Move
  to its replacement when Leither provides one.
- Each node's certificate key stays on that node, in its identity state
  directory (mode 0600). A compromised node exposes only its own name.
- The HTTPS download port (8443 or `download_https_port`) serves only `/lifedrive/download/<ticket>`; tickets are short-lived
  capabilities issued by the node and rechecked on every request.
