#!/usr/bin/env bash
set -euo pipefail
umask 077
root=${1:?Leither root required}
identity_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) echo "Unsupported platform" >&2; exit 1 ;; esac
case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) echo "Unsupported architecture" >&2; exit 1 ;; esac
binary="$identity_dir/lifedrive-identity-$os-$arch"
chmod 700 "$binary"
if [[ $(id -u) == 0 ]]; then
  echo "Run household setup as the account running Leither; sudo is used only to install its service unit." >&2
  exit 1
fi
config=$("$binary" -configure-node "$root")
if [[ "$os" == linux ]] && command -v systemctl >/dev/null; then
  # This owns only LifeDrive's identity process, never the Leither service.
  if systemctl is-active --quiet lifedrive-identity.service; then
    running_command=$(systemctl show lifedrive-identity.service --property=ExecStart --value)
    if [[ "$running_command" != *"$config"* ]]; then
      echo "An identity service for another configuration already owns the local port." >&2
      exit 1
    fi
    echo "LifeDrive identity service is already running. Existing users were preserved."
    exit 0
  fi
fi
"$binary" -config "$config" -issue-setup
printf '\nKeep the invitation above private. It expires in ten minutes.\n'
if [[ "$os" == linux ]] && command -v systemctl >/dev/null; then
  # Fixed line structure; reject paths that systemd could interpret as directives.
  case "$binary$config" in *$'\n'*|*'"'*|*'%'*|*'\\'*) echo "Unsupported service path" >&2; exit 1 ;; esac
  unit=$(mktemp)
  trap 'rm -f -- "$unit"' EXIT
  account=$(id -un)
  cat > "$unit" <<UNIT
[Unit]
Description=LifeDrive household identity
After=network-online.target
[Service]
User=$account
WorkingDirectory="$root"
ExecStart="$binary" -config "$config"
UMask=0077
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
[Install]
WantedBy=multi-user.target
UNIT
  sudo install -m 644 "$unit" /etc/systemd/system/lifedrive-identity.service
  sudo systemctl daemon-reload
  sudo systemctl enable --now lifedrive-identity.service
  echo "On iPhone: Settings → Set up household users. Paste the invitation above."
else
  echo "Start the service in another terminal before pairing:"
  printf '%q -config %q\n' "$binary" "$config"
fi
