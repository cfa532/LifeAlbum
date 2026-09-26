#!/usr/bin/env bash
# Run on an existing Linux/nginx node after its managed hostname resolves.
# Certificate private keys remain on that node. No Cloudflare token is needed.
set -euo pipefail
umask 077

if [[ $# != 5 || $5 != --agree-acme-terms ]]; then
  echo "Usage: sudo setup-photo-https.sh LEITHER_ROOT SERVICE_USER CANDIDATE_BINARY HTTPS_LISTEN --agree-acme-terms" >&2
  echo "HTTPS_LISTEN must match nginx's existing HTTPS bind (for example 192.168.5.4:443), or 443 on a new listener." >&2
  echo "The last flag accepts Let's Encrypt's subscriber agreement for certificate issuance/renewal." >&2
  exit 2
fi
[[ $(id -u) == 0 ]] || { echo "Administrator access is required to install the nginx route." >&2; exit 1; }
root=$(cd -- "$1" && pwd)
account=$2
candidate=$(realpath -- "$3")
https_listen=$4
[[ "$account" =~ ^[a-z_][a-z0-9_-]*$ && "$account" != root ]] || { echo "Use the existing non-root identity-service account." >&2; exit 1; }
[[ "$https_listen" == 443 || "$https_listen" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}:443$ ]] || { echo "Use port 443, optionally bound to an IPv4 address." >&2; exit 1; }
[[ "$root" =~ ^/[a-zA-Z0-9_./-]+$ && "$candidate" =~ ^/[a-zA-Z0-9_./-]+$ ]] || { echo "Paths must not contain shell/nginx metacharacters." >&2; exit 1; }
for command in nginx systemctl runuser flock openssl curl python3; do
  command -v "$command" >/dev/null || { echo "Missing prerequisite: $command" >&2; exit 1; }
done
exec 9>/run/lock/lifedrive-photo-setup.lock
flock -n 9 || { echo "Another photo setup is running." >&2; exit 1; }
case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) echo "Unsupported architecture." >&2; exit 1 ;; esac
config="$root/.lifedrive-household/identity.json"
binary="$root/lifedrive-identity/lifedrive-identity-linux-$arch"
[[ -f "$config" && -x "$candidate" && -f "$binary" ]] || { echo "Missing existing configuration/binary or candidate." >&2; exit 1; }
[[ $(systemctl show lifedrive-identity --property=User --value) == "$account" ]] || { echo "Service account does not match." >&2; exit 1; }
running_command=$(systemctl show lifedrive-identity --property=ExecStart --value)
[[ "$running_command" == *"$binary"* && "$running_command" == *"$config"* ]] || { echo "The running service belongs to another installation." >&2; exit 1; }
host=$(runuser -u "$account" -- "$candidate" -config "$config" -photo-upload-hostname)
[[ "$host" =~ ^[a-z2-7]{44}\.nodes\.lepan\.org$ ]] || { echo "Candidate returned an unexpected hostname." >&2; exit 1; }
getent ahostsv4 "$host" >/dev/null || { echo "Create this node's DNS-only A record first: $host" >&2; exit 1; }
# Install prerequisites before touching nginx. On current Ubuntu/Debian, use
# only the distribution's deb822 source file for these commands: an unrelated
# third-party repository must not block Certbot or supply its dependencies.
# This preserves system source files and keeps normal signature verification.
if ! command -v certbot >/dev/null; then
  apt_sources=()
  for distro_sources in /etc/apt/sources.list.d/ubuntu.sources /etc/apt/sources.list.d/debian.sources; do
    if [[ -f "$distro_sources" ]]; then
      apt_sources=(-o "Dir::Etc::sourcelist=$distro_sources" -o 'Dir::Etc::sourceparts=-' -o 'APT::Get::List-Cleanup=0')
      break
    fi
  done
  apt-get "${apt_sources[@]}" update
  apt-get "${apt_sources[@]}" install -y --no-install-recommends certbot
fi
group=$(id -gn "$account")
tls_dir="$root/.lifedrive-household/photo-tls"
webroot=/var/lib/lifedrive-photo-acme
vhost=/etc/nginx/conf.d/lifedrive-photo-upload.conf
if [[ -e "$vhost" ]] && ! head -1 "$vhost" | grep -Fxq '# Managed by LifeDrive photo HTTPS setup'; then
  echo "Refusing to replace an unmanaged nginx configuration: $vhost" >&2; exit 1
fi
work=$(mktemp -d /var/tmp/lifedrive-photo-setup.XXXXXX)
had_vhost=0
if [[ -f "$vhost" ]]; then cp -p -- "$vhost" "$work/previous.conf"; had_vhost=1; fi
success=0
activated=0
backup="$root/.lifedrive-household/photo-setup-backup-$(date +%Y%m%d%H%M%S)"
cleanup() {
  if (( ! success )); then
    if (( had_vhost )); then cp -p -- "$work/previous.conf" "$vhost"; else rm -f -- "$vhost"; fi
    if (( activated )); then
      cp -p -- "$backup/identity.json" "$config"
      install -m 700 -o "$account" -g "$group" "$backup/identity-binary" "$binary.rollback"
      mv -f -- "$binary.rollback" "$binary"
      systemctl restart lifedrive-identity || true
    fi
    if nginx -t; then systemctl reload nginx || true; fi
    echo "Photo setup did not complete. Previous routing and any replaced identity configuration were restored." >&2
  fi
  rm -f -- "$work/previous.conf" "$work/http.conf" "$work/https.conf" "$work/renew-hook" "$work/nginx.conf"
  rmdir -- "$work"
}
trap cleanup EXIT
# The encoded node hostname is longer than a default 64-byte hash bucket can
# hold. This conf.d file is included at http scope, where nginx accepts the
# tuning directive. Keep it with the managed route so rollback restores both.
# Respect an explicit operator setting elsewhere instead of duplicating it.
nginx -T > "$work/nginx.conf"
hash_bucket=$(awk -v managed="$vhost:" '
  /^# configuration file / { in_managed = ($4 == managed); next }
  !in_managed && $1 == "server_names_hash_bucket_size" { gsub(/;/, "", $2); print $2 }
' "$work/nginx.conf")
hash_config='server_names_hash_bucket_size 128;'
if [[ -n "$hash_bucket" ]]; then
  if [[ ! "$hash_bucket" =~ ^[0-9]+$ ]] || (( 10#$hash_bucket < 128 )); then
    echo "An existing server_names_hash_bucket_size setting must be at least 128 for the node hostname. No operator settings were changed." >&2
    exit 1
  fi
  hash_config=''
fi
install -d -m 755 "$webroot/.well-known/acme-challenge"
cat > "$work/http.conf" <<NGINX
# Managed by LifeDrive photo HTTPS setup
$hash_config
server {
    listen 80;
    listen [::]:80;
    server_name $host;
    location ^~ /.well-known/acme-challenge/ { root $webroot; default_type text/plain; }
    location / { return 404; }
}
NGINX
# A configured node already serves the challenge path. Keep its HTTPS route
# active while checking renewal instead of temporarily removing working TLS.
if (( ! had_vhost )); then install -m 644 "$work/http.conf" "$vhost"; fi
nginx -t
systemctl reload nginx
# No personal email is inferred or sent to the CA. The operator explicitly
# accepts ACME terms through the command's required final argument.
certbot certonly --webroot --webroot-path "$webroot" --domain "$host" --cert-name "$host" \
  --non-interactive --agree-tos --register-unsafely-without-email --keep-until-expiring
install -d -m 700 -o "$account" -g "$group" "$tls_dir"
install -m 600 -o "$account" -g "$group" "/etc/letsencrypt/live/$host/fullchain.pem" "$tls_dir/fullchain.pem"
install -m 600 -o "$account" -g "$group" "/etc/letsencrypt/live/$host/privkey.pem" "$tls_dir/privkey.pem"
cat "$work/http.conf" > "$work/https.conf"
cat >> "$work/https.conf" <<NGINX
server {
    listen $https_listen ssl;
    server_name $host;
    ssl_certificate $tls_dir/fullchain.pem;
    ssl_certificate_key $tls_dir/privkey.pem;
    ssl_protocols TLSv1.3;
    client_max_body_size 64g;
    client_body_timeout 1800s;
    proxy_request_buffering off;
    proxy_buffering off;
    proxy_http_version 1.1;
    proxy_set_header Host \$host;
    proxy_set_header Connection "";
    proxy_ssl_server_name on;
    proxy_ssl_name $host;
    proxy_ssl_verify on;
    proxy_ssl_verify_depth 4;
    proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
    proxy_ssl_protocols TLSv1.3;
    proxy_connect_timeout 10s;
    proxy_read_timeout 1800s;
    proxy_send_timeout 1800s;
    proxy_next_upstream off;
    location = /v1/photo-control { proxy_pass https://127.0.0.1:8443; }
    location ^~ /v1/photo-upload/ { proxy_pass https://127.0.0.1:8443; }
    location / { return 404; }
}
NGINX
install -m 644 "$work/https.conf" "$vhost"
nginx -t
install -d -m 700 -o "$account" -g "$group" "$backup"
cp -p -- "$config" "$backup/identity.json"
cp -p -- "$binary" "$backup/identity-binary"
activated=1
runuser -u "$account" -- "$candidate" -config "$config" -configure-photo-upload auto \
  -photo-upload-listen 127.0.0.1:8443 -photo-upload-cert "$tls_dir/fullchain.pem" -photo-upload-key "$tls_dir/privkey.pem"
install -m 700 -o "$account" -g "$group" "$candidate" "$binary.next"
mv -f -- "$binary.next" "$binary"
systemctl restart lifedrive-identity
systemctl reload nginx
ready=0
https_address=${https_listen%:443}
[[ "$https_listen" == 443 || "$https_address" == 0.0.0.0 ]] && https_address=127.0.0.1
for attempt in {1..15}; do
  # Validate the complete nginx -> identity TLS route, not only the backend.
  # No photo, user key or signed request is sent.
  if [[ $(curl --silent --output /dev/null --write-out '%{http_code}' --max-time 3 \
      --resolve "$host:443:$https_address" "https://$host/v1/photo-control") == 405 ]]; then
    ready=1; break
  fi
  sleep 1
done
(( ready )) || { echo "Photo HTTPS route is not ready." >&2; exit 1; }
cat > "$work/renew-hook" <<HOOK
#!/usr/bin/env bash
set -euo pipefail
[[ "\${RENEWED_LINEAGE:-}" == "/etc/letsencrypt/live/$host" ]] || exit 0
install -m 600 -o '$account' -g '$group' "\$RENEWED_LINEAGE/fullchain.pem" '$tls_dir/fullchain.pem.next'
install -m 600 -o '$account' -g '$group' "\$RENEWED_LINEAGE/privkey.pem" '$tls_dir/privkey.pem.next'
mv -f '$tls_dir/privkey.pem.next' '$tls_dir/privkey.pem'
mv -f '$tls_dir/fullchain.pem.next' '$tls_dir/fullchain.pem'
nginx -t
systemctl reload nginx
HOOK
install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
install -m 700 "$work/renew-hook" /etc/letsencrypt/renewal-hooks/deploy/lifedrive-photo
systemctl enable --now certbot.timer
success=1
echo "Photo HTTPS configured: https://$host"
echo "Certificate renewal is enabled. Leither was not restarted."
echo "A new signed iOS app containing LifeDrivePhotos is still required."
