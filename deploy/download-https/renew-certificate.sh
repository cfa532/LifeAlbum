#!/usr/bin/env bash
set -euo pipefail
umask 077

: "${ACME_REMOTE:?}" "${ACME_LAN:?}" "${ACME_EMAIL:?}"
export CLOUDFLARE_DNS_API_TOKEN="${CLOUDFLARE_DNS_API_TOKEN:-${CLOUDFLARE_API_TOKEN:?}}"
acme_dir=/var/lib/lifedrive-download-acme
tls_dir=/etc/lifedrive-download-https/tls
certificate="$acme_dir/certificates/$ACME_REMOTE.crt"
key="$acme_dir/certificates/$ACME_REMOTE.key"

/usr/local/libexec/lifedrive-download-lego run \
  --server https://acme-v02.api.letsencrypt.org/directory \
  --path "$acme_dir" --email "$ACME_EMAIL" --accept-tos \
  --domains "$ACME_REMOTE" --domains "$ACME_LAN" --dns cloudflare \
  --dns.propagation.disable-rns

if ! cmp -s "$certificate" "$tls_dir/cert.pem" || ! cmp -s "$key" "$tls_dir/key.pem"; then
  install -m 0640 -g pi "$certificate" "$tls_dir/cert.pem"
  install -m 0640 -g pi "$key" "$tls_dir/key.pem"
  if systemctl is-active --quiet lifedrive-download-https.service; then
    systemctl reload lifedrive-download-https.service
  fi
fi
