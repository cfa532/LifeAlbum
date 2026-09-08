#!/usr/bin/env bash
set -euo pipefail
umask 077
root=$(cd -- "${1:?Leither root required}" && pwd)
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
setup_work=$(mktemp -d)
trap 'rm -f -- "$setup_work/invitation.json" "$setup_work/lifedrive-identity.service"; rmdir -- "$setup_work"' EXIT
# Do not print a usable invitation until its service has started successfully.
if ! "$binary" -config "$config" -issue-setup > "$setup_work/invitation.json"; then
  exit 1
fi
show_invitation() {
  cat "$setup_work/invitation.json"
  printf '\nKeep the invitation above private. It expires in ten minutes.\n'
}
if [[ "$os" == linux ]] && command -v systemctl >/dev/null; then
  # Fixed line structure; reject paths that systemd could interpret as directives.
  case "$root$binary$config" in *$'\n'*|*$'\r'*|*'"'*|*'%'*|*'\\'*) echo "Unsupported service path" >&2; exit 1 ;; esac
  unit="$setup_work/lifedrive-identity.service"
  account=$(id -un)
  cat > "$unit" <<UNIT
[Unit]
Description=LifeDrive household identity
After=network-online.target
[Service]
User=$account
WorkingDirectory=$root
ExecStart="$binary" -config "$config"
UMask=0077
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
[Install]
WantedBy=multi-user.target
UNIT
  # WorkingDirectory takes a path, not ExecStart-style quoted arguments.
  if command -v systemd-analyze >/dev/null && ! systemd-analyze verify "$unit"; then
    echo "Identity service configuration is invalid; setup stopped." >&2
    exit 1
  fi
  if ! sudo install -m 644 "$unit" /etc/systemd/system/lifedrive-identity.service ||
     ! sudo systemctl daemon-reload ||
     ! sudo systemctl enable --now lifedrive-identity.service; then
    echo "Identity service failed to start. Pairing is not ready; rerun setup after correcting the service error." >&2
    exit 1
  fi
  # enable --now can report success before the process exits during startup.
  ready=0
  for attempt in 1 2 3 4 5; do
    if systemctl is-active --quiet lifedrive-identity.service &&
       curl --fail --silent --max-time 2 http://127.0.0.1:4811/health >/dev/null; then
      ready=1
      break
    fi
    sleep 1
  done
  if (( ! ready )); then
    echo "Identity service is not ready. Check systemctl status lifedrive-identity.service before pairing." >&2
    exit 1
  fi
  show_invitation
  echo "On iPhone: Settings → Set up users. Paste the invitation above."
else
  show_invitation
  echo "Start the service in another terminal before pairing:"
  printf '%q -config %q\n' "$binary" "$config"
fi
