#!/usr/bin/env bash
# Run on an existing Linux/nginx node after its own or managed hostname resolves.
# Certificate private keys remain on that node. No Cloudflare token is needed.
set -euo pipefail
umask 077

usage() {
  cat <<'USAGE'
Usage on an installed Linux/systemd node:
  sudo bash setup-photo-https.sh --domain photos.example.com --agree-acme-terms [--https-listen 443]

Explicit installation/candidate (managed hostname if --domain is omitted):
  sudo bash setup-photo-https.sh LEITHER_ROOT SERVICE_USER CANDIDATE_BINARY HTTPS_LISTEN --agree-acme-terms [--domain photos.example.com]

Pair at least one iPhone with this node before creating its photo DNS record.
Then create a DNS-only A record pointing to the node. Ports 80 and 443 must
reach nginx. Use a dedicated hostname; no DNS-provider credentials are needed.
HTTPS_LISTEN must match nginx's HTTPS bind (for example 192.168.5.4:443).
--agree-acme-terms accepts Let's Encrypt's subscriber agreement.
USAGE
}
if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then usage; exit 0; fi
owner_domain=''
https_listen=''
root=''
account=''
candidate=''
if (( $# )) && [[ "$1" != --* ]]; then
  (( $# >= 4 )) || { usage >&2; exit 2; }
  root=$1; account=$2; candidate=$3; https_listen=$4
  shift 4
fi
agree=0
while (( $# )); do
  case "$1" in
    --domain|--https-listen)
      option=$1
      [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || { echo "$option needs a value." >&2; exit 2; }
      if [[ "$option" == --domain ]]; then owner_domain=$2; else https_listen=$2; fi
      shift 2 ;;
    --agree-acme-terms) agree=1; shift ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done
(( agree )) || { usage >&2; exit 2; }
[[ $(id -u) == 0 ]] || { echo "Administrator access is required to install the nginx route." >&2; exit 1; }
[[ $(uname -s) == Linux ]] || { echo "Automatic setup requires Linux with systemd and nginx. See README for other platforms." >&2; exit 1; }
for command in nginx systemctl runuser flock openssl curl python3; do
  command -v "$command" >/dev/null || { echo "Missing prerequisite: $command" >&2; exit 1; }
done
case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) echo "Unsupported architecture." >&2; exit 1 ;; esac
if [[ -z "$root" ]]; then
  [[ -n "$owner_domain" ]] || { echo "Choose --domain for your node." >&2; exit 2; }
  root=$(systemctl show lifedrive-identity --property=WorkingDirectory --value)
  account=$(systemctl show lifedrive-identity --property=User --value)
  [[ -n "$root" && -n "$account" ]] || { echo "Install the LifeDrive identity service before configuring photo HTTPS." >&2; exit 1; }
  candidate="$root/lifedrive-identity/lifedrive-identity-linux-$arch"
fi
root=$(cd -- "$root" && pwd)
candidate=$(realpath -- "$candidate")
[[ "$account" =~ ^[a-z_][a-z0-9_-]*$ && "$account" != root ]] || { echo "Use the existing non-root identity-service account." >&2; exit 1; }
[[ "$root" =~ ^/[a-zA-Z0-9_./-]+$ && "$candidate" =~ ^/[a-zA-Z0-9_./-]+$ ]] || { echo "Paths must not contain shell/nginx metacharacters." >&2; exit 1; }
exec 9>/run/lock/lifedrive-photo-setup.lock
flock -n 9 || { echo "Another photo setup is running." >&2; exit 1; }
config="$root/.lifedrive-household/identity.json"
binary="$root/lifedrive-identity/lifedrive-identity-linux-$arch"
[[ -f "$config" && -x "$candidate" && -f "$binary" ]] || { echo "Missing existing configuration/binary or candidate." >&2; exit 1; }
[[ $(systemctl show lifedrive-identity --property=User --value) == "$account" ]] || { echo "Service account does not match." >&2; exit 1; }
running_command=$(systemctl show lifedrive-identity --property=ExecStart --value)
[[ "$running_command" == *"$binary"* && "$running_command" == *"$config"* ]] || { echo "The running service belongs to another installation." >&2; exit 1; }
if [[ -n "$owner_domain" ]]; then
  # Reject URLs, wildcards, IP literals and nginx/shell syntax before any change.
  host=$(python3 - "$owner_domain" <<'PYTHON'
import ipaddress, re, sys
value = sys.argv[1].lower()
labels = value.split('.')
valid = (len(value) <= 253 and len(labels) >= 2 and
         all(re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', label) for label in labels)
         and not labels[-1].isdigit())
try:
    ipaddress.ip_address(value)
    valid = False
except ValueError:
    pass
if not valid:
    sys.exit('Use a DNS hostname such as photos.example.com, without https://, a port, path or wildcard. Use punycode for international domains.')
print(value)
PYTHON
  )
else
  host=$(runuser -u "$account" -- "$candidate" -config "$config" -photo-upload-hostname)
  [[ "$host" =~ ^[a-z2-7]{44}\.nodes\.lepan\.org$ ]] || { echo "Candidate returned an unexpected hostname." >&2; exit 1; }
fi
getent ahostsv4 "$host" >/dev/null || { echo "Create this node's DNS-only A record first: $host" >&2; exit 1; }
group=$(id -gn "$account")
# Domain-specific copies preserve a working endpoint's certificate on rollback.
tls_dir="$root/.lifedrive-household/photo-tls/$host"
renew_hook=/etc/letsencrypt/renewal-hooks/deploy/lifedrive-photo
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
hook_changed=0
route_changed=0
probe_file=''
had_hook=0
if [[ -f "$renew_hook" ]]; then cp -p -- "$renew_hook" "$work/previous-hook"; had_hook=1; fi
backup="$root/.lifedrive-household/photo-setup-backup-$(date +%Y%m%d%H%M%S)"
cleanup() {
  if (( ! success )); then
    if (( route_changed )); then
      if (( had_vhost )); then cp -p -- "$work/previous.conf" "$vhost"; else rm -f -- "$vhost"; fi
    fi
    if (( hook_changed )); then
      if (( had_hook )); then cp -p -- "$work/previous-hook" "$renew_hook"; else rm -f -- "$renew_hook"; fi
    fi
    if (( activated )); then
      cp -p -- "$backup/identity.json" "$config"
      install -m 700 -o "$account" -g "$group" "$backup/identity-binary" "$binary.rollback"
      mv -f -- "$binary.rollback" "$binary"
      systemctl restart lifedrive-identity || true
    fi
    if (( route_changed )) && nginx -t; then systemctl reload nginx || true; fi
    echo "Photo setup did not complete. Previous routing and any replaced identity configuration were restored." >&2
  fi
  if [[ -n "$probe_file" ]]; then rm -f -- "$probe_file"; fi
  rm -f -- "$work/previous.conf" "$work/http.conf" "$work/https.conf" "$work/renew-hook" "$work/nginx.conf" "$work/previous-hook" "$work/challenge.conf"
  rmdir -- "$work"
}
trap cleanup EXIT
# Inspect existing binds and reject an exact hostname already owned by another
# vhost. Keep the dump private; it may contain unrelated operator settings.
nginx -T > "$work/nginx.conf"
https_listen=$(python3 - "$work/nginx.conf" "$vhost" "$host" "$https_listen" <<'PYTHON'
import ipaddress, re, sys
source, managed, host, requested = sys.argv[1:]
other = []
current = ''
for line in open(source):
    if line.startswith('# configuration file '):
        current = line[len('# configuration file '):].strip().removesuffix(':')
    elif current != managed:
        other.append(line.split('#', 1)[0])
for names in re.findall(r'\bserver_name\s+([^;]+);', ''.join(other)):
    if host in [n.strip("\"'").lower() for n in names.split()]:
        sys.exit('This hostname already belongs to another nginx site. Choose a dedicated photo hostname.')
binds = set()
for address in re.findall(r'\blisten\s+([^\s;]+)', open(source).read()):
    if address in ('443', '*:443', '0.0.0.0:443'):
        binds.add('443')
    elif re.fullmatch(r'[0-9.]+:443', address):
        binds.add(address)
if not requested:
    if len(binds) > 1:
        sys.exit('Multiple HTTPS binds exist. Specify --https-listen with the correct IPv4 address:443.')
    requested = next(iter(binds), '443')
if requested != '443':
    try:
        address, port = requested.rsplit(':', 1)
        ipaddress.IPv4Address(address)
        if port != '443':
            raise ValueError('port')
    except ValueError:
        sys.exit('Use port 443, optionally bound to an IPv4 address.')
print(requested)
PYTHON
)
# Include room for nginx's aligned hostname entry and terminating bytes.
required_bucket=128
while (( required_bucket < ${#host} + 32 )); do required_bucket=$((required_bucket * 2)); done
hash_bucket=$(awk -v managed="$vhost:" '
  /^# configuration file / { in_managed = ($4 == managed); next }
  !in_managed && $1 == "server_names_hash_bucket_size" { gsub(/;/, "", $2); print $2 }
' "$work/nginx.conf")
# Never shrink a previously managed bucket while the old hostname still serves
# in parallel with a new ACME challenge route.
if (( had_vhost )); then
  previous_bucket=$(awk '$1 == "server_names_hash_bucket_size" { gsub(/;/, "", $2); print $2 }' "$work/previous.conf")
  if [[ "$previous_bucket" =~ ^[0-9]+$ ]] && (( 10#$previous_bucket > required_bucket )); then required_bucket=$((10#$previous_bucket)); fi
fi
hash_config="server_names_hash_bucket_size $required_bucket;"
if [[ -n "$hash_bucket" ]]; then
  if [[ ! "$hash_bucket" =~ ^[0-9]+$ ]] || (( 10#$hash_bucket < required_bucket )); then
    echo "An existing server_names_hash_bucket_size must be at least $required_bucket for this hostname. No operator settings were changed." >&2
    exit 1
  fi
  hash_config=''
fi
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
# Keep existing HTTPS available during issuance, including when changing domains.
# Add the new HTTP challenge route only when the saved route lacks that name.
if (( ! had_vhost )); then
  route_changed=1
  install -m 644 "$work/http.conf" "$vhost"
elif ! grep -Fq "server_name $host;" "$work/previous.conf"; then
  { printf '%s\n' '# Managed by LifeDrive photo HTTPS setup' "$hash_config"; sed '/^server_names_hash_bucket_size /d' "$work/previous.conf";
    sed '/^server_names_hash_bucket_size /d' "$work/http.conf"; } > "$work/challenge.conf"
  route_changed=1
  install -m 644 "$work/challenge.conf" "$vhost"
fi
nginx -t
systemctl reload nginx
# Ensure the new HTTP vhost is active before asking the CA to validate it.
https_address=${https_listen%:443}
[[ "$https_listen" == 443 || "$https_address" == 0.0.0.0 ]] && https_address=127.0.0.1
probe=$(python3 -c 'import secrets; print(secrets.token_hex(16))')
probe_file="$webroot/.well-known/acme-challenge/lifedrive-$probe"
printf '%s' "$probe" > "$probe_file"
chmod 644 "$probe_file"
challenge_ready=0
for attempt in {1..15}; do
  if [[ $(curl --fail --silent --max-time 3 --resolve "$host:80:$https_address" \
      "http://$host/.well-known/acme-challenge/lifedrive-$probe") == "$probe" ]]; then
    challenge_ready=1; break
  fi
  sleep 1
done
(( challenge_ready )) || { echo "The hostname's HTTP certificate-validation route is not ready." >&2; exit 1; }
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
route_changed=1
install -m 644 "$work/https.conf" "$vhost"
nginx -t
install -d -m 700 -o "$account" -g "$group" "$backup"
cp -p -- "$config" "$backup/identity.json"
cp -p -- "$binary" "$backup/identity-binary"
activated=1
runuser -u "$account" -- "$candidate" -config "$config" -configure-photo-upload "https://$host" \
  -photo-upload-listen 127.0.0.1:8443 -photo-upload-cert "$tls_dir/fullchain.pem" -photo-upload-key "$tls_dir/privkey.pem"
install -m 700 -o "$account" -g "$group" "$candidate" "$binary.next"
mv -f -- "$binary.next" "$binary"
systemctl restart lifedrive-identity
systemctl reload nginx
ready=0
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
hook_changed=1
install -m 700 "$work/renew-hook" "$renew_hook"
systemctl enable --now certbot.timer
success=1
echo "Photo HTTPS configured: https://$host"
echo "Certificate renewal is enabled. Leither was not restarted."
echo "Open LePan on each paired iPhone, enable photo sync with Full Access, and check Auto sync for photo-change backup enabled."
echo "The iPhone must have an app build containing LifeDrivePhotos; its upload address is discovered automatically."
