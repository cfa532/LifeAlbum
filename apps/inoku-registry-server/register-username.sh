#!/usr/bin/env bash
set -euo pipefail

LEITHER_WORKDIR="${INOKU_REGISTRY_WORKDIR:-$PWD}"
LEITHER_BIN="${INOKU_REGISTRY_LEITHER_PATH:-$LEITHER_WORKDIR/Leither}"
REGISTRY_STATE_FILE="${INOKU_REGISTRY_APP_STATE:-$LEITHER_WORKDIR/inokuRegistry.appid}"
REGISTRY_LOCK_FILE="${INOKU_REGISTRY_LOCK_FILE:-$LEITHER_WORKDIR/inokuRegistry.lock}"
NODE_BIN="${INOKU_REGISTRY_NODE_PATH:-}"

if [[ -z "$NODE_BIN" ]]; then
  NODE_BIN=$(command -v node 2>/dev/null || true)
fi
if [[ -z "$NODE_BIN" ]]; then
  USER_HOME_DIR=""
  if command -v getent >/dev/null 2>&1; then
    USER_HOME_DIR=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6 || true)
  fi
  USER_HOME_DIR="${USER_HOME_DIR:-${HOME:-}}"
  for candidate in "$USER_HOME_DIR"/.nvm/versions/node/*/bin/node; do
    if [[ -x "$candidate" ]]; then
      NODE_BIN="$candidate"
      break
    fi
  done
fi
if [[ -z "$NODE_BIN" || ! -x "$NODE_BIN" ]]; then
  echo "Username registration stopped: Node.js was not found." >&2
  echo "Set INOKU_REGISTRY_NODE_PATH to the installed node executable and run registration again." >&2
  exit 1
fi

operation="register"
if [[ "${1:-}" == "--check" ]]; then
  operation="check"
  shift
fi

username="${1:-${INOKU_USERNAME:-}}"
app_mid="${2:-${INOKU_LIFEDRIVE_APP_ID:-}}"
username=$(printf '%s' "$username" | tr '[:upper:]' '[:lower:]')

is_identifier() {
  local value="$1"
  (( ${#value} >= 8 && ${#value} <= 256 )) && [[ "$value" =~ ^[A-Za-z0-9_-]+$ ]]
}

if [[ ! "$username" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
  echo "Use a DNS-safe username with 1-63 lowercase letters, numbers, or interior hyphens." >&2
  exit 1
fi
if [[ "$operation" == "register" ]] && ! is_identifier "$app_mid"; then
  echo "A valid published LifeDrive app MID is required." >&2
  exit 1
fi
if [[ ! -s "$REGISTRY_STATE_FILE" ]]; then
  echo "The AV1 username registry app has not been published." >&2
  exit 1
fi

registry_app_id=$(tr -d '[:space:]' < "$REGISTRY_STATE_FILE")
if ! is_identifier "$registry_app_id"; then
  echo "The saved AV1 registry application MID is invalid." >&2
  exit 1
fi

parse_reply() {
  INOKU_REGISTRY_OUTPUT="$1" "$NODE_BIN" -e '
    const lines=process.env.INOKU_REGISTRY_OUTPUT.trim().split(/\r?\n/).filter(Boolean);
    let outer;
    for(let index=lines.length-1;index>=0;index-=1){try{outer=JSON.parse(lines[index]);break}catch{}}
    let reply=outer?.data?.result;
    if(typeof reply==="string")reply=JSON.parse(reply);
    if(!reply||reply.success!==true){console.error(reply?.error?.code||outer?.error?.message||"inoku.registry.unavailable");process.exit(1)}
    process.stdout.write(JSON.stringify(reply.data));'
}

exec 9>"$REGISTRY_LOCK_FILE"
flock -x 9
cd "$LEITHER_WORKDIR"

if [[ "$operation" == "check" ]]; then
  check_request="api_version=v1&request_id=username_check&operation=check&username=$username"
  check_output=$("$LEITHER_BIN" lpki runapp --id "$registry_app_id" --app-ver last username_register -r "$check_request" --json)
  check_data=$(parse_reply "$check_output")
  available=$(INOKU_REGISTRY_DATA="$check_data" "$NODE_BIN" -e 'const value=JSON.parse(process.env.INOKU_REGISTRY_DATA);process.stdout.write(value.available===true?"true":"false")')
  if [[ "$available" != "true" ]]; then
    echo "The username '$username' is already registered." >&2
    exit 1
  fi
  username_mid=$(INOKU_REGISTRY_DATA="$check_data" "$NODE_BIN" -e 'const value=JSON.parse(process.env.INOKU_REGISTRY_DATA);if(typeof value.username_mid!=="string")process.exit(1);process.stdout.write(value.username_mid)')
  echo "Inoku username available"
  echo "Username: $username"
  echo "Username MID: $username_mid"
  exit 0
fi

reserve_request="api_version=v1&request_id=username_reserve&operation=reserve&username=$username&app_mid=$app_mid"
reserve_output=$("$LEITHER_BIN" lpki runapp --id "$registry_app_id" --app-ver last username_register -r "$reserve_request" --json)
reserve_data=$(parse_reply "$reserve_output")
username_mid=$(INOKU_REGISTRY_DATA="$reserve_data" "$NODE_BIN" -e 'const value=JSON.parse(process.env.INOKU_REGISTRY_DATA);if(value.reserved!==true||typeof value.username_mid!=="string")process.exit(1);process.stdout.write(value.username_mid)')

# No -k option is used: AV1's protected hostkey.cfg is the domain authority.
# Reservation is idempotent for the same app MID, so a failed setdomain can be
# retried without losing the username.
"$LEITHER_BIN" mimei setdomain "$app_mid" "$username.lepan.org"

echo "Inoku username registered"
echo "Username: $username"
echo "Username MID: $username_mid"
echo "LifeDrive app MID: $app_mid"
echo "Domain: https://$username.lepan.org/"
