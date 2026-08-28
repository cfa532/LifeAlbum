#!/usr/bin/env bash
set -euo pipefail

LEITHER_WORKDIR="${INOKU_REGISTRY_WORKDIR:-$PWD}"
LEITHER_BIN="${INOKU_REGISTRY_LEITHER_PATH:-$LEITHER_WORKDIR/Leither}"
APP_NAME="${INOKU_REGISTRY_APP_NAME:-inokuRegistry}"
STATE_FILE="${INOKU_REGISTRY_APP_STATE:-$LEITHER_WORKDIR/$APP_NAME.appid}"

cd "$LEITHER_WORKDIR"
"$LEITHER_BIN" lapp uploadapp "$APP_NAME"
"$LEITHER_BIN" lapp backup -a "$APP_NAME"

app_json=$("$LEITHER_BIN" lapp showapp -a "$APP_NAME" --json)
app_id=$(sed -n 's/.*"app_id":"\([^"]*\)".*/\1/p' <<<"$app_json")
reported_name=$(sed -n 's/.*"name":"\([^"]*\)".*/\1/p' <<<"$app_json")
if [[ -z "$app_id" || "$reported_name" != "$APP_NAME" ]]; then
  echo "Registry publication stopped: Leither did not return the expected application MID." >&2
  exit 1
fi

"$LEITHER_BIN" mimei publish --mid "$app_id"
umask 077
printf '%s\n' "$app_id" > "$STATE_FILE"

echo "Inoku AV1 username registry published"
echo "Registry app MID: $app_id"
