# Gen8 HTTPS download relay history

Gen8's policy limits public LePan exposure to the existing Leither port.
TCP 8443 was removed from gen8's ingress
rules and withdrawn from public share discovery on November 16, 2026.

This runbook records the earlier TLS deployment. The viewer obtained a
short-lived ticket and sent the ZIP request to TCP 8443 on gen8. The TLS
listener forwarded ticketed downloads to `127.0.0.1:8010`. Application revision
506 was the first deployment with direct HTTPS endpoint discovery.

## DNS

Create these records in the `lepan.org` zone with proxy status **DNS only**.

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

## Historical listener installation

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

Gen8 receives WAN traffic on `ppp0` and LAN traffic on `eno1`. TCP 8443 is
excluded from the persistent ingress rule in
`/etc/nftables.d/70-gen8-wan-guard.nft` and from the live
`inet gen8_wan_guard input` chain.

```nft
iifname { "eno1", "ppp0" } tcp dport { 220, 8002, 8010 } accept
```

Verify from a separate network such as AV1. The connection to TCP 8443
should fail before TLS negotiation.

```bash
dummy=$(printf '%043d' 0)
curl -q --noproxy '*' --connect-timeout 5 --max-time 8 \
  "https://gen8.lepan.org:8443/lifedrive/download/$dummy"
```

## Public share discovery

The root-owned `lifeDrive.download-https.json` in the verified running
Leither directory explicitly withdraws the old direct download addresses.

```json
{"remote":"","lan":[]}
```

Gen8's `node_ips` response exposes this as `download_https`. The empty endpoint
leaves public live network-drive downloads unavailable until they can use
gen8's existing Leither port. The shared-link design permits direct HTTP on
that same port when direct HTTPS is unavailable.

The existing certificate state can be inspected locally.

```bash
systemctl show lifedrive-download-certificate.service -p Result
systemctl list-timers lifedrive-download-certificate.timer
openssl x509 -in /etc/lifedrive-download-https/tls/cert.pem \
  -noout -issuer -dates -ext subjectAltName
```
