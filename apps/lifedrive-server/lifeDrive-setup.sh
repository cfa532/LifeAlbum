#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
LEITHER_WORKDIR="${LIFEDRIVE_WORKDIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"
LEITHER_BIN="${LIFEDRIVE_LEITHER_PATH:-$LEITHER_WORKDIR/Leither}"
REGISTRY_URL="${LIFEDRIVE_REGISTRY_URL:-}"
RESET_PASSWORD=0
SKIP_DOMAIN=0

usage() {
  cat <<'EOF'
Usage: lifeDrive-setup.sh [options]

Options:
  --recover                 Reset the saved owner's password and restore its drive grant.
  --skip-domain             Finish local setup without registering an inoku.uk address.
  --registry-url URL        AV1 public-address registration endpoint.
  --publisher-key FILE      Publish with a retained key instead of hostkey.cfg.
  --stream-host ADDRESS     Stream listener address (default: 0.0.0.0).
  -h, --help                Show this help.
EOF
}

while (( $# )); do
  case "$1" in
    --recover) RESET_PASSWORD=1 ;;
    --skip-domain) SKIP_DOMAIN=1 ;;
    --registry-url)
      shift
      [[ $# -gt 0 ]] || { echo "--registry-url requires a URL" >&2; exit 2; }
      REGISTRY_URL="$1"
      ;;
    --publisher-key)
      shift
      [[ $# -gt 0 ]] || { echo "--publisher-key requires a file" >&2; exit 2; }
      export LIFEDRIVE_PUBLISHER_KEY="$1"
      ;;
    --stream-host)
      shift
      [[ $# -gt 0 ]] || { echo "--stream-host requires an address" >&2; exit 2; }
      export LIFEDRIVE_STREAM_HOST="$1"
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [[ ! -x "$LEITHER_BIN" ]]; then
  echo "LifeDrive setup stopped: Leither was not found at $LEITHER_BIN." >&2
  echo "Run this installer from the Leither root or set LIFEDRIVE_WORKDIR." >&2
  exit 1
fi

version_json=$(cd "$LEITHER_WORKDIR" && "$LEITHER_BIN" version --json 2>/dev/null || true)
version=$(sed -n 's/.*"version":"V\{0,1\}\([0-9][0-9.]*\)".*/\1/p' <<<"$version_json")
if [[ ! "$version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  echo "LifeDrive setup stopped: the Leither version could not be verified." >&2
  exit 1
fi
if (( BASH_REMATCH[1] == 0 && (BASH_REMATCH[2] < 24 || (BASH_REMATCH[2] == 24 && BASH_REMATCH[3] < 4)) )); then
  echo "LifeDrive requires Leither V0.24.04 or newer; this node has V$version." >&2
  exit 1
fi

export LIFEDRIVE_WORKDIR="$LEITHER_WORKDIR"
export LIFEDRIVE_LEITHER_PATH="$LEITHER_BIN"
export LIFEDRIVE_APP_NAME="lifeDrive"

echo "Publishing LifeDrive with this node's retained identity..."
"$SCRIPT_DIR/lifeDrive.sh"

if (( RESET_PASSWORD )); then
  export LIFEDRIVE_RESET_PASSWORD=1
fi
"$SCRIPT_DIR/lifeDrive-owner.sh"
unset LIFEDRIVE_RESET_PASSWORD

"$SCRIPT_DIR/lifeDrive-install-service.sh"

domain_state="$LEITHER_WORKDIR/lifeDrive.domain"
if [[ -s "$domain_state" ]]; then
  domain=$(tr -d '\r\n' < "$domain_state")
  echo "Public address already registered: https://$domain/"
elif (( SKIP_DOMAIN )); then
  echo "Public-address registration skipped."
else
  if [[ -z "$REGISTRY_URL" ]]; then
    read -r -p "AV1 registration URL (leave blank to finish locally): " REGISTRY_URL
  fi
  if [[ -n "$REGISTRY_URL" ]]; then
    export LIFEDRIVE_REGISTRY_URL="$REGISTRY_URL"
    "$SCRIPT_DIR/lifeDrive-register.sh"
  else
    echo "Local LifeDrive setup is complete."
    echo "Rerun with --registry-url when the AV1 registration endpoint is available."
  fi
fi

echo
echo "LifeDrive setup finished."
if [[ -s "$domain_state" ]]; then
  domain=$(tr -d '\r\n' < "$domain_state")
  echo "Open https://$domain/"
else
  app_mid=$(tr -d '\r\n' < "$LEITHER_WORKDIR/lifeDrive.appid")
  echo "App MID: $app_mid"
fi
