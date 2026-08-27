#!/usr/bin/env bash
set -euo pipefail

LEITHER_WORKDIR="${LIFEDRIVE_WORKDIR:-/home/pi/demo}"
LEITHER_BIN="${LIFEDRIVE_LEITHER_PATH:-$LEITHER_WORKDIR/Leither}"
STREAM_DIR="${LIFEDRIVE_STREAM_DIR:-$LEITHER_WORKDIR/lifeDriveStream}"
STREAM_HOST="${LIFEDRIVE_STREAM_HOST:-0.0.0.0}"
STREAM_PORT="${LIFEDRIVE_STREAM_PORT:-8011}"
NODE_BIN="${LIFEDRIVE_NODE_PATH:-}"

if [[ -z "$NODE_BIN" ]]; then
  NODE_BIN=$(command -v node 2>/dev/null || true)
fi

USER_HOME_DIR=""
if command -v getent >/dev/null 2>&1; then
  USER_HOME_DIR=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6 || true)
elif command -v dscl >/dev/null 2>&1; then
  USER_HOME_DIR=$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || true)
fi
USER_HOME_DIR="${USER_HOME_DIR:-${HOME:-}}"

if [[ -z "$NODE_BIN" ]]; then
  for candidate in "$USER_HOME_DIR"/.nvm/versions/node/*/bin/node /opt/homebrew/bin/node /usr/local/bin/node; do
    if [[ -x "$candidate" ]]; then
      NODE_BIN="$candidate"
      break
    fi
  done
fi
if [[ -z "$NODE_BIN" || ! -x "$NODE_BIN" ]]; then
  echo "LifeDrive service installation stopped: Node.js was not found." >&2
  exit 1
fi
if [[ ! -x "$LEITHER_BIN" || ! -f "$STREAM_DIR/server.js" ]]; then
  echo "LifeDrive service installation stopped: the release bundle is incomplete." >&2
  exit 1
fi

case "$(uname -s)" in
  Linux)
    if ! command -v systemctl >/dev/null 2>&1; then
      echo "LifeDrive service installation stopped: systemd was not found." >&2
      exit 1
    fi
    unit_dir="$USER_HOME_DIR/.config/systemd/user"
    unit_file="$unit_dir/lifedrive-stream.service"
    env_file="$LEITHER_WORKDIR/lifedrive-stream.env"
    mkdir -p "$unit_dir"
    umask 077
    {
      printf 'LIFEDRIVE_STREAM_HOST=%s\n' "$STREAM_HOST"
      printf 'LIFEDRIVE_STREAM_PORT=%s\n' "$STREAM_PORT"
      printf 'LIFEDRIVE_LEITHER_PATH=%s\n' "$LEITHER_BIN"
      printf 'LIFEDRIVE_WORKDIR=%s\n' "$LEITHER_WORKDIR"
    } > "$env_file"
    {
      printf '%s\n' '[Unit]'
      printf '%s\n' 'Description=LifeDrive streamed upload receiver'
      printf '%s\n' 'After=network-online.target'
      printf '%s\n' 'Wants=network-online.target'
      printf '\n%s\n' '[Service]'
      printf '%s\n' 'Type=simple'
      printf 'EnvironmentFile=%s\n' "$env_file"
      printf 'ExecStart=%s %s/server.js\n' "$NODE_BIN" "$STREAM_DIR"
      printf '%s\n' 'Restart=on-failure' 'RestartSec=2' 'NoNewPrivileges=true' 'PrivateTmp=false'
      printf '\n%s\n' '[Install]'
      printf '%s\n' 'WantedBy=default.target'
    } > "$unit_file"
    systemctl --user daemon-reload
    systemctl --user enable --now lifedrive-stream.service
    if command -v loginctl >/dev/null 2>&1 && [[ "$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null || true)" != "yes" ]]; then
      echo "Note: enable systemd user lingering if LifeDrive must start before this account logs in."
    fi
    ;;
  Darwin)
    plist_dir="$USER_HOME_DIR/Library/LaunchAgents"
    plist_file="$plist_dir/uk.inoku.lifedrive-stream.plist"
    label="uk.inoku.lifedrive-stream"
    mkdir -p "$plist_dir"
    LIFEDRIVE_PLIST_FILE="$plist_file" \
      LIFEDRIVE_PLIST_LABEL="$label" \
      LIFEDRIVE_PLIST_NODE="$NODE_BIN" \
      LIFEDRIVE_PLIST_SERVER="$STREAM_DIR/server.js" \
      LIFEDRIVE_PLIST_HOST="$STREAM_HOST" \
      LIFEDRIVE_PLIST_PORT="$STREAM_PORT" \
      LIFEDRIVE_PLIST_LEITHER="$LEITHER_BIN" \
      LIFEDRIVE_PLIST_WORKDIR="$LEITHER_WORKDIR" \
      "$NODE_BIN" -e '
        const fs=require("fs");
        const e=process.env;
        const value={
          Label:e.LIFEDRIVE_PLIST_LABEL,
          ProgramArguments:[e.LIFEDRIVE_PLIST_NODE,e.LIFEDRIVE_PLIST_SERVER],
          WorkingDirectory:e.LIFEDRIVE_PLIST_WORKDIR,
          EnvironmentVariables:{
            LIFEDRIVE_STREAM_HOST:e.LIFEDRIVE_PLIST_HOST,
            LIFEDRIVE_STREAM_PORT:e.LIFEDRIVE_PLIST_PORT,
            LIFEDRIVE_LEITHER_PATH:e.LIFEDRIVE_PLIST_LEITHER,
            LIFEDRIVE_WORKDIR:e.LIFEDRIVE_PLIST_WORKDIR
          },
          RunAtLoad:true,
          KeepAlive:true,
          StandardOutPath:"/tmp/lifedrive-stream.log",
          StandardErrorPath:"/tmp/lifedrive-stream.err"
        };
        fs.writeFileSync(e.LIFEDRIVE_PLIST_FILE,JSON.stringify(value));'
    plutil -convert xml1 "$plist_file"
    launch_domain="gui/$(id -u)"
    if ! launchctl print "$launch_domain" >/dev/null 2>&1; then
      launch_domain="user/$(id -u)"
    fi
    launchctl bootout "$launch_domain/$label" >/dev/null 2>&1 || true
    launchctl bootstrap "$launch_domain" "$plist_file"
    launchctl enable "$launch_domain/$label"
    ;;
  *)
    echo "LifeDrive service installation stopped: this operating system is not supported yet." >&2
    exit 1
    ;;
esac

echo "LifeDrive stream service is installed on port $STREAM_PORT."
echo "Restrict that port to the private LAN in the node firewall."
