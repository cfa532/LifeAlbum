#!/usr/bin/env bash
set -euo pipefail

LEITHER_WORKDIR="${LIFEDRIVE_WORKDIR:-/home/pi/demo}"
LEITHER_BIN="${LIFEDRIVE_LEITHER_PATH:-$LEITHER_WORKDIR/Leither}"
APP_NAME="${LIFEDRIVE_APP_NAME:-lifeDrive}"
SERVICE_NODE="${LIFEDRIVE_SERVICE_NODE:-}"
PUBLISHER_KEY="${LIFEDRIVE_PUBLISHER_KEY:-}"
PUBLISHER_CERT="${LIFEDRIVE_PUBLISHER_CERT:-}"
SERVICE_REQUEST="${LIFEDRIVE_SERVICE_REQUEST:-RequestService=mimei}"
STATE_FILE="${LIFEDRIVE_PUBLICATION_STATE:-$LEITHER_WORKDIR/$APP_NAME.appid}"
PUBLISHER_KEY_STATE="${LIFEDRIVE_PUBLISHER_KEY_STATE:-$LEITHER_WORKDIR/$APP_NAME.publisher-key}"

if [[ -z "$PUBLISHER_KEY" && -s "$PUBLISHER_KEY_STATE" ]]; then
  PUBLISHER_KEY=$(tr -d '\r\n' < "$PUBLISHER_KEY_STATE")
fi

identity_args=()
node_args=()
cert_args=()

if [[ -n "$PUBLISHER_KEY" ]]; then
  identity_args=(-k "$PUBLISHER_KEY")
fi
if [[ -n "$SERVICE_NODE" ]]; then
  node_args=(-n "$SERVICE_NODE")
fi
if [[ -n "$PUBLISHER_CERT" ]]; then
  cert_args=(-c "$PUBLISHER_CERT")
fi

cd "$LEITHER_WORKDIR"

if [[ -s "$STATE_FILE" ]]; then
  saved_app_id=$(tr -d '[:space:]' < "$STATE_FILE")
  identity_json=$("$LEITHER_BIN" lapp showapp -a "$APP_NAME" "${identity_args[@]}" "${node_args[@]}" --json 2>/dev/null || true)
  identity_app_id=$(sed -n 's/.*"app_id":"\([^"]*\)".*/\1/p' <<<"$identity_json")
  if [[ -z "$identity_app_id" || "$identity_app_id" != "$saved_app_id" ]]; then
    echo "LifeDrive publication stopped: the selected publisher identity does not match saved app MID $saved_app_id." >&2
    echo "Set LIFEDRIVE_PUBLISHER_KEY or restore $PUBLISHER_KEY_STATE before publishing." >&2
    exit 1
  fi
fi

if [[ -n "$SERVICE_NODE" ]]; then
  "$LEITHER_BIN" lpki reqservice "${identity_args[@]}" "${cert_args[@]}" -m "$SERVICE_REQUEST" "${node_args[@]}"
fi

"$LEITHER_BIN" lapp uploadapp "$APP_NAME" "${identity_args[@]}" "${node_args[@]}"
"$LEITHER_BIN" lapp backup -a "$APP_NAME" "${identity_args[@]}" "${node_args[@]}"

app_json=$("$LEITHER_BIN" lapp showapp -a "$APP_NAME" "${identity_args[@]}" "${node_args[@]}" --json)
app_id=$(sed -n 's/.*"app_id":"\([^"]*\)".*/\1/p' <<<"$app_json")
reported_name=$(sed -n 's/.*"name":"\([^"]*\)".*/\1/p' <<<"$app_json")

if [[ -z "$app_id" || "$reported_name" != "$APP_NAME" ]]; then
  echo "LifeDrive publication stopped: Leither did not return an application MID." >&2
  exit 1
fi

"$LEITHER_BIN" mimei publish --mid "$app_id" "${identity_args[@]}"

umask 077
printf '%s\n' "$app_id" > "$STATE_FILE"
if [[ -n "$PUBLISHER_KEY" ]]; then
  printf '%s\n' "$PUBLISHER_KEY" > "$PUBLISHER_KEY_STATE"
fi

echo "LifeDrive published"
echo "App MID: $app_id"
echo "The local setup page can now create the owner and request an Inoku address."
echo "For administrator recovery, create or restore the browser owner with:"
echo "$LEITHER_WORKDIR/$APP_NAME/lifeDrive-owner.sh"
echo "AV1 administrators can register an address manually with:"
echo "register-username.sh <username> $app_id"
