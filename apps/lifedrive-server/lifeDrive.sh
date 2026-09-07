#!/usr/bin/env bash
set -euo pipefail

# Publishes the LifeDrive application from the node holding the publisher key.
#
# The shape follows tweet1.sh, which is how the other applications on this node
# are published: request the mimei service, upload the app directory, back it up
# to create a version, then publish the resulting MiMei.
#
# The application MID is decoded from the backup output rather than written into
# this script. A hardcoded MID is wrong in two directions -- it goes stale when
# the app is republished under a different identity, and it silently publishes
# the wrong object if the app name changes.
#
# That last case is not hypothetical. A MID is derived from the publisher
# identity and the app name, so `lifeDrive` and `LifeDrive` are different
# applications: on this node they resolve to FKI2uZtAp6ZjUeecxQ4PvBq4bvK and
# 1_Oq9RrPsrZp7Pc_-h9KHzXBqPP respectively. Renaming the directory renames the
# application, which strands every paired device and every provider. So the
# expected MID is resolved before anything is uploaded, and the MID that comes
# back from the backup has to match it.

LEITHER_WORKDIR="${LIFEDRIVE_WORKDIR:-/home/pi/tweet}"
LEITHER_BIN="${LIFEDRIVE_LEITHER_PATH:-$LEITHER_WORKDIR/Leither}"
APP_NAME="${LIFEDRIVE_APP_NAME:-lifeDrive}"
# The retained publisher key. Named, never read by this script and never copied.
PUBLISHER_KEY="${LIFEDRIVE_PUBLISHER_KEY:-$LEITHER_WORKDIR/gen8.key}"
# The node the application is uploaded to and served from.
SERVICE_NODE="${LIFEDRIVE_SERVICE_NODE:-5TVMyFk-DsUH8n_FeF927OEoZSZ}"
SERVICE_REQUEST="${LIFEDRIVE_SERVICE_REQUEST:-RequestService=mimei}"
STATE_FILE="${LIFEDRIVE_PUBLICATION_STATE:-$LEITHER_WORKDIR/$APP_NAME.appid}"

cd "$LEITHER_WORKDIR"

[[ -s "$PUBLISHER_KEY" ]] || {
  echo "LifeDrive publication stopped: no publisher key at $PUBLISHER_KEY." >&2
  exit 1
}
[[ -d "$LEITHER_WORKDIR/$APP_NAME" ]] || {
  echo "LifeDrive publication stopped: no application directory $LEITHER_WORKDIR/$APP_NAME." >&2
  exit 1
}

# Pulls "<field>":"<value>" out of a Leither --json reply. The CLI answers a
# flat envelope, and this avoids depending on jq being installed on a node.
json_field() {
  sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p" <<<"$2" | head -1
}

run_leither() {
  "$LEITHER_BIN" "$@" -k "$PUBLISHER_KEY" -n "$SERVICE_NODE"
}

# What this key and this name resolve to, before anything is written.
app_json=$(run_leither lapp showapp -a "$APP_NAME" --json 2>&1 || true)
expected_mid=$(json_field app_id "$app_json")
if [[ -z "$expected_mid" ]]; then
  echo "LifeDrive publication stopped: could not resolve an application MID for name '$APP_NAME'." >&2
  echo "$app_json" >&2
  exit 1
fi

# A recorded MID that disagrees is the rename trap above: stop rather than
# publish a second application nobody is paired with.
if [[ -s "$STATE_FILE" ]]; then
  saved_mid=$(tr -d '[:space:]' < "$STATE_FILE")
  if [[ -n "$saved_mid" && "$saved_mid" != "$expected_mid" ]]; then
    echo "LifeDrive publication stopped: name '$APP_NAME' resolves to $expected_mid," >&2
    echo "but $STATE_FILE records $saved_mid." >&2
    echo "Publishing would create a separate application. Check the app name and the publisher key." >&2
    exit 1
  fi
fi

echo "Publishing '$APP_NAME' as $expected_mid to $SERVICE_NODE"

run_leither lpki reqservice -m "$SERVICE_REQUEST"
run_leither lapp uploadapp "$APP_NAME"

# Not --json: showapp honours it, backup does not and answers a human report.
backup_out=$(run_leither lapp backup -a "$APP_NAME")
echo "$backup_out"

# The MID the backup reports is the one that gets published. It appears twice in
# that report -- once in the app summary as "AppID\t: <mid>" and once on its own
# as "appid= <mid>" -- so take either, and refuse to guess when neither is there.
app_mid=$(sed -n 's/^[[:space:]]*AppID[[:space:]]*:[[:space:]]*\([A-Za-z0-9_-]\{20,\}\).*/\1/p' <<<"$backup_out" | head -1)
[[ -n "$app_mid" ]] || app_mid=$(sed -n 's/^appid=[[:space:]]*\([A-Za-z0-9_-]\{20,\}\).*/\1/p' <<<"$backup_out" | head -1)
if [[ -z "$app_mid" ]]; then
  echo "LifeDrive publication stopped: the backup did not report an application MID." >&2
  exit 1
fi
if [[ "$app_mid" != "$expected_mid" ]]; then
  echo "LifeDrive publication stopped: the backup produced $app_mid, not $expected_mid." >&2
  exit 1
fi

"$LEITHER_BIN" mimei publish --mid "$app_mid" -k "$PUBLISHER_KEY"

umask 077
printf '%s\n' "$app_mid" > "$STATE_FILE"

echo "LifeDrive published"
echo "App MID: $app_mid"
