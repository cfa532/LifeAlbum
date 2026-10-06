#!/usr/bin/env bash
set -euo pipefail
umask 077
root=$(cd -- "${1:?Leither root required}" && pwd)
identity_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) echo "Unsupported platform" >&2; exit 1 ;; esac
case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) echo "Unsupported architecture" >&2; exit 1 ;; esac
binary="$identity_dir/lifedrive-identity-$os-$arch"
[[ -f "$binary" ]] || { echo "The release is missing the identity service for this platform." >&2; exit 1; }
chmod 700 "$binary"
if [[ $(id -u) == 0 ]]; then
  echo "Run household setup as the account running Leither; sudo is used only to install its identity service." >&2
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
if [[ "$os" == darwin ]]; then
  for required in node launchctl plutil lsof; do
    command -v "$required" >/dev/null || { echo "macOS setup requires $required." >&2; exit 1; }
  done
  label=uk.inoku.lifedrive-identity
  service_target="system/$label"
  installed_plist="/Library/LaunchDaemons/$label.plist"
  account=$(id -un)
  # A system daemon survives logout and works on Macs managed over SSH, but
  # runs as the Leither account. Never take over another node's service.
  if [[ -e "$installed_plist" ]]; then
    saved_config=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:2' "$installed_plist")
    saved_account=$(/usr/libexec/PlistBuddy -c 'Print :UserName' "$installed_plist")
    saved_binary=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$installed_plist")
    if [[ "$saved_config" != "$config" || "$saved_account" != "$account" || "$saved_binary" != "$binary" ]]; then
      echo "A LifeDrive identity daemon for another installation already exists at $installed_plist." >&2
      exit 1
    fi
  elif launchctl print "$service_target" >/dev/null 2>&1; then
    echo "An unmanaged LifeDrive identity daemon is already loaded; stop it before setup." >&2
    exit 1
  fi
  macos_identity_ready() {
    local service_pid
    service_pid=$(launchctl print "$service_target" 2>/dev/null | awk '/^[[:space:]]*pid = / {print $3; exit}') || return 1
    [[ "$service_pid" =~ ^[0-9]+$ ]] || return 1
    # A different process answering /health must not make startup look successful.
    lsof -nP -a -p "$service_pid" -iTCP:4811 -sTCP:LISTEN -t >/dev/null 2>&1 || return 1
    curl --fail --silent --max-time 2 http://127.0.0.1:4811/health | node -e '
      const fs = require("node:fs");
      try {
        const expected = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
        const health = JSON.parse(fs.readFileSync(0, "utf8"));
        process.exit(health.service === "lifedrive-identity" && health.node_id === expected.node_id ? 0 : 1);
      } catch { process.exit(1); }
    ' "$config"
  }
  if launchctl print "$service_target" >/dev/null 2>&1; then
    if macos_identity_ready; then
      echo "LifeDrive identity service is already running. Existing users were preserved."
      echo "After an upgrade, load the new executable with: sudo launchctl kickstart -k $service_target"
      exit 0
    fi
    echo "The LifeDrive identity daemon is loaded but not ready. Check $root/.lifedrive-household/identity.log." >&2
    echo "Stop only this daemon with: sudo launchctl bootout $service_target" >&2
    echo "Then rerun household setup." >&2
    exit 1
  fi
  if lsof -nP -iTCP:4811 -sTCP:LISTEN -t >/dev/null 2>&1; then
    echo "Port 4811 is already in use. Stop the foreground identity service before installing its macOS daemon." >&2
    exit 1
  fi
fi
setup_work=$(mktemp -d)
trap 'rm -f -- "$setup_work/invitation.json" "$setup_work/lifedrive-identity.service" "$setup_work/identity.plist"; rmdir -- "$setup_work"' EXIT
# Do not print a usable invitation until its service has started successfully.
if ! "$binary" -config "$config" -issue-setup > "$setup_work/invitation.json"; then
  exit 1
fi
show_invitation() {
  cat "$setup_work/invitation.json"
  printf '\nKeep the invitation above private. It expires in ten minutes.\n'
  if [[ -n "${LIFEDRIVE_PAIRING_RESULT:-}" ]]; then
    cp -- "$setup_work/invitation.json" "$LIFEDRIVE_PAIRING_RESULT"
    printf '%s' "$root" > "$LIFEDRIVE_PAIRING_RESULT.directory"
  fi
}
if [[ "$os" == linux ]] && command -v systemctl >/dev/null; then
  # Fixed line structure; reject paths that systemd could interpret as directives.
  case "$root$binary$config" in *$'\n'*|*$'\r'*|*'"'*|*'%'*|*'\\'*) echo "Unsupported service path" >&2; exit 1 ;; esac
  unit="$setup_work/lifedrive-identity.service"
  account=$(id -un)
  cat > "$unit" <<UNIT
[Unit]
Description=LifeDrive household identity
After=network-online.target lifedrive-leither.service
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
elif [[ "$os" == darwin ]]; then
  plist="$setup_work/identity.plist"
  # JSON-to-plist conversion preserves spaces and XML metacharacters in paths.
  node - "$label" "$account" "$root" "$binary" "$config" <<'NODE' > "$plist"
const [label, account, root, binary, config] = process.argv.slice(2);
process.stdout.write(JSON.stringify({
  Label: label,
  UserName: account,
  ProgramArguments: [binary, "-config", config],
  WorkingDirectory: root,
  EnvironmentVariables: {
    HOME: process.env.HOME,
    PATH: "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  },
  RunAtLoad: true,
  KeepAlive: true,
  ThrottleInterval: 5,
  Umask: 63,
  StandardOutPath: `${root}/.lifedrive-household/identity.log`,
  StandardErrorPath: `${root}/.lifedrive-household/identity.log`
}));
NODE
  plutil -convert xml1 "$plist"
  plutil -lint "$plist" >/dev/null
  if ! sudo install -o root -g wheel -m 644 "$plist" "$installed_plist" ||
     ! sudo launchctl enable "$service_target" ||
     ! sudo launchctl bootstrap system "$installed_plist"; then
    echo "Identity service failed to start. Pairing is not ready; correct the launchd error and rerun setup." >&2
    exit 1
  fi
  ready=0
  for attempt in {1..30}; do
    if macos_identity_ready; then ready=1; break; fi
    sleep 1
  done
  if (( ! ready )); then
    echo "Identity service is not ready. Check $root/.lifedrive-household/identity.log before pairing." >&2
    echo "Inspect it with: sudo launchctl print $service_target" >&2
    exit 1
  fi
  show_invitation
  echo "On iPhone or Android: Settings → Set up users. Paste the invitation above."
  echo "LifeDrive identity now starts automatically at boot, under $account. Leither was not restarted."
else
  show_invitation
  echo "Start the service in another terminal before pairing:"
  printf '%q -config %q\n' "$binary" "$config"
fi
