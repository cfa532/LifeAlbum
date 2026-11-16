# Gen8 HTTPS downloads

Gen8 serves LifeDrive's streamed downloads over HTTPS on TCP 8443, the one
public port besides Leither's that the transfer rules allow, for a node with
its own certificate (`AGENTS.md`). Since 2026-11-16 the listener is part of
the LifeDrive identity service (`apps/lifedrive-identity/download_relay.go`);
it serves only `/lifedrive/download/<ticket>` and streams files and folder
ZIP64s of any size, resumable. Since 2026-11-16 its name is
`ensojervtabjyxlx.drive.lepan.org` with a certificate the identity service
obtains itself ([LePan node domains](LEPAN_NODE_DOMAINS.md)); the
`gen8.lepan.org` setup below is retired.

History: on 2026-11-15 a separate `lifedrive-download-https` listener on 8443
forwarded tickets to dTweet's tus-server on `127.0.0.1:8010`. On 2026-11-16
it was withdrawn under a one-public-port rule, then the rule gained the 8443
exception and the identity service took the port over; the separate listener
is stopped and disabled. On 2026-11-16 the `gen8.lepan.org` setup was retired
too: its DNS records (including the two `_acme-challenge` aliases) were
deleted and `lifedrive-download-certificate.timer` was stopped and disabled.
The certificate files under `/etc/lifedrive-download-https/tls` remain until
they expire on 2027-02-13; the relay prefers the node-domain certificate. The
sections below record how that setup was built.

## DNS (retired 2026-11-16)

These records were in the `lepan.org` zone, DNS only. All four are deleted.

| Type | Name | Target |
| --- | --- | --- |
| CNAME | `gen8.lepan.org` | `gen8.leither.uk` |
| A | `gen8-lan.lepan.org` | `192.168.1.2` |
| CNAME | `_acme-challenge.gen8.lepan.org` | `_acme-challenge.gen8-download.leither.uk` |
| CNAME | `_acme-challenge.gen8-lan.lepan.org` | `_acme-challenge.gen8-download-lan.leither.uk` |

Gen8's existing `gen8-cloudflare-ddns.timer` keeps the DNS-only
`gen8.leither.uk` A record current as its WAN address changes. The public
download CNAME follows that address. The LAN record resolves to gen8's
`eno1` address and needs to be updated if that address changes. LAN clients
use a resolver that returns the private A record.

The two challenge aliases delegate certificate validation to the
`leither.uk` zone. Lego creates and removes the target TXT records during
issuance and renewal. The aliases stay in place and carry DNS queries only.
Clients see a certificate for the two `lepan.org` names.

## Certificate and historical listener installation

Follow the [node discovery procedure](LEPAN_AFTER_RELEASE_RUNBOOK.md#11-node-roles-and-access)
to identify gen8's running Leither directory and verify its node ID before
changing the node. The existing download relay must serve on TCP 8010.

From the source checkout, build the Linux amd64 listener and prepare the
systemd files in a staging directory.

```bash
stage=$(mktemp -d)
GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' \
  -o "$stage/lifedrive-download-https" ./deploy/download-https/main.go
cp deploy/download-https/renew-certificate.sh \
  deploy/download-https/lifedrive-download-https.service \
  deploy/download-https/lifedrive-download-certificate.service \
  deploy/download-https/lifedrive-download-certificate.timer "$stage/"
```

Add the `lego` executable from the [Lego v5.6.0 release](https://github.com/go-acme/lego/releases/tag/v5.6.0).
Verify the Linux amd64 archive before extracting it.

```text
f02fc11b6f56b97e387fa7caa0268f86f5a336953b22458e6430e4651fea439a  lego_v5.6.0_linux_amd64.tar.gz
```

Transfer the staged files to gen8. From that directory on gen8, install
them as root.

```bash
install -d -m 0755 /usr/local/libexec
install -d -o root -g pi -m 0750 \
  /etc/lifedrive-download-https /etc/lifedrive-download-https/tls
install -m 0755 lifedrive-download-https /usr/local/libexec/
install -m 0755 lego /usr/local/libexec/lifedrive-download-lego
install -m 0755 renew-certificate.sh /usr/local/libexec/lifedrive-renew-download-certificate
install -m 0644 lifedrive-download-https.service lifedrive-download-certificate.service \
  lifedrive-download-certificate.timer /etc/systemd/system/
```

Create `/etc/lifedrive-download-https/issuer.env` as root with mode
`0600`, using the operator's ACME contact address.

```dotenv
ACME_REMOTE=gen8.lepan.org
ACME_LAN=gen8-lan.lepan.org
ACME_EMAIL=operator@example.com
```

On gen8, `/etc/lifedrive-download-https/dns.env` is a symlink to the
existing root-owned `/etc/gen8-router/cloudflare-ddns.env` (mode `0600`).
Recreate the symlink if it is absent. The file supplies the existing
`CLOUDFLARE_API_TOKEN` for the `leither.uk` zone. Retain the credential
on gen8.

```bash
ln -s /etc/gen8-router/cloudflare-ddns.env /etc/lifedrive-download-https/dns.env
systemctl daemon-reload
systemctl start lifedrive-download-certificate.service
systemctl enable --now lifedrive-download-https.service lifedrive-download-certificate.timer
```

The certificate service obtains a single Let's Encrypt certificate for both
names using DNS-01. Its ACME account and certificate state live under
`/var/lib/lifedrive-download-acme`. The relay runs as `pi` and reads
`cert.pem` and `key.pem` under `/etc/lifedrive-download-https/tls`, with
ownership `root:pi` and mode `0640`. Both the parent and TLS directories
need group traverse permission. The daily timer checks certificate eligibility
for renewal. When the certificate changes, systemd signals the relay to load
the new pair for subsequent connections while existing streams continue.

## Firewall

Gen8 receives WAN traffic on `ppp0` and LAN traffic on `eno1`; the home
network on `eno2` is not filtered. The persistent ingress rule in
`/etc/nftables.d/70-gen8-wan-guard.nft` and the live
`inet gen8_wan_guard input` chain must accept TCP 8443:

```nft
iifname { "eno1", "ppp0" } tcp dport { 220, 8002, 8010, 8443 } accept
```

TCP 8010 in that rule is dTweet's tus-server; LifeDrive no longer uses it.
Changing the rule needs root. Verify from a separate network such as AV1 or
minipc: a made-up ticket should be refused with HTTP 403 after a valid TLS
handshake.

```bash
dummy=$(printf '%043d' 0)
curl -q --noproxy '*' --connect-timeout 5 --max-time 8 -o /dev/null -w '%{http_code}\n' \
  "https://gen8.lepan.org:8443/lifedrive/download/$dummy"
```

## Public share discovery

`lifeDrive.download-https.json` in the verified running Leither directory
advertises the HTTPS origins:

```json
{"remote":"https://gen8.lepan.org:8443","lan":["https://gen8-lan.lepan.org:8443"]}
```

Gen8's `node_ips` response exposes this as `download_https`. Owner downloads
and network-share downloads then stream from 8443; files in published shares
still download from Leither's `/mm/` on port 8002. With the file emptied
(`{"remote":"","lan":[]}`), clients fall back to bounded reads on port 8002
(see [shared links](LIFEDRIVE_SHARED_LINKS.md#public-transfer-design)). An
HTTPS name must be DNS-only and resolve to the node itself, never a
Cloudflare-proxied one such as `gw.lepan.org`.

The existing certificate state can be inspected locally.

```bash
systemctl show lifedrive-download-certificate.service -p Result
systemctl list-timers lifedrive-download-certificate.timer
openssl x509 -in /etc/lifedrive-download-https/tls/cert.pem \
  -noout -issuer -dates -ext subjectAltName
```
