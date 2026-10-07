#!/usr/bin/env bash
set -euo pipefail

# Publishes the LifeDrive application. Run on the node that holds the publishing
# identity; every other node syncs what this one publishes.
#
# The shape follows tweet1.sh, which is how the other applications on that node
# are published: request the mimei service, upload the app directory, back it up
# to create a version, then publish the resulting MiMei.
#
# The application MID is decoded from the backup output rather than written into
# this script. A hardcoded MID is wrong in two directions: it goes stale when the
# application is republished under a different identity, and it silently
# publishes the wrong object when the app name changes.
#
# That second case is not hypothetical. A MID is derived from the publisher
# identity and the app name, so `lifeDrive` and `LifeDrive` are different
# applications. Renaming the directory renames the application, which strands
# every paired device and leaves every provider serving the old one. So the
# expected MID is resolved before anything is uploaded, and the MID the backup
# reports has to match it.
#
# Exit status:
#   0  published
#   1  something went wrong
#   3  this node does not publish LifeDrive -- see below, this is not an error

# This script lives in the Leither root, beside the application directory it
# publishes -- as tweet1.sh sits beside tweet1/ -- so its own directory is the
# working directory. A hardcoded path was wrong on any node that installed
# Leither somewhere else.
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
LEITHER_WORKDIR="${LIFEDRIVE_WORKDIR:-$SCRIPT_DIR}"
LEITHER_BIN="${LIFEDRIVE_LEITHER_PATH:-$LEITHER_WORKDIR/Leither}"
APP_NAME="${LIFEDRIVE_APP_NAME:-lifeDrive}"
# Optional retained publishing key. Named, never read by this script and never
# copied. Without one Leither signs with the node's own hostkey.cfg, which
# publishes a different application -- which is the case handled by exit 3.
PUBLISHER_KEY="${LIFEDRIVE_PUBLISHER_KEY:-}"
PUBLISHER_KEY_STATE="${LIFEDRIVE_PUBLISHER_KEY_STATE:-$LEITHER_WORKDIR/$APP_NAME.publisher-key}"
# Optional node to upload to. Omitted, Leither uses the local one.
SERVICE_NODE="${LIFEDRIVE_SERVICE_NODE:-}"
SERVICE_REQUEST="${LIFEDRIVE_SERVICE_REQUEST:-RequestService=mimei}"
STATE_FILE="${LIFEDRIVE_PUBLICATION_STATE:-$LEITHER_WORKDIR/$APP_NAME.appid}"

if [[ -z "$PUBLISHER_KEY" && -s "$PUBLISHER_KEY_STATE" ]]; then
  PUBLISHER_KEY=$(tr -d '\r\n' < "$PUBLISHER_KEY_STATE")
fi

cd "$LEITHER_WORKDIR"

[[ -d "$LEITHER_WORKDIR/$APP_NAME" ]] || {
  echo "LifeDrive publication stopped: no application directory $LEITHER_WORKDIR/$APP_NAME." >&2
  exit 1
}

run_leither() {
  local args=("$@")
  [[ -n "$PUBLISHER_KEY" ]] && args+=(-k "$PUBLISHER_KEY")
  [[ -n "$SERVICE_NODE" ]] && args+=(-n "$SERVICE_NODE")
  "$LEITHER_BIN" "${args[@]}"
}

# Pulls "<field>":"<value>" out of a Leither --json reply, without depending on
# jq being installed on a node.
json_field() {
  sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p" <<<"$2" | head -1
}

# What this identity and this name resolve to, before anything is written.
app_json=$(run_leither lapp showapp -a "$APP_NAME" --json 2>&1 || true)
expected_mid=$(json_field app_id "$app_json")

if [[ -s "$STATE_FILE" ]]; then
  saved_mid=$(tr -d '[:space:]' < "$STATE_FILE")
  if [[ -n "$saved_mid" && "$saved_mid" != "$expected_mid" ]]; then
    # The ordinary case on every node but one.
    #
    # LifeDrive is published once and synced by every node that runs it, so a
    # household node holds the application's MID without holding the identity
    # that publishes it. Publishing here would not update $saved_mid -- it would
    # create a second application nobody is paired with -- so the right thing is
    # to do nothing. The node already tracks the published version by syncing it.
    #
    # This deliberately does not suggest obtaining the publishing key. Nobody
    # running a household node should have it.
    echo "This node does not publish LifeDrive."
    echo "It runs the published application $saved_mid and receives new versions by syncing."
    exit 3
  fi
fi

if [[ -z "$expected_mid" ]]; then
  echo "LifeDrive publication stopped: could not resolve an application MID for name '$APP_NAME'." >&2
  echo "$app_json" >&2
  exit 1
fi

echo "Publishing '$APP_NAME' as $expected_mid"

[[ -n "$SERVICE_NODE" ]] && run_leither lpki reqservice -m "$SERVICE_REQUEST"
# Resolve the installed layout link before archiving; keep the final directory
# name unchanged because Leither derives the app identity from that name.
app_directory=$(cd "$LEITHER_WORKDIR/$APP_NAME" && pwd -P)
[[ "$(basename "$app_directory")" == "$APP_NAME" ]] || {
  echo "LifeDrive publication stopped: application directory name differs from $APP_NAME." >&2
  exit 1
}
run_leither lapp uploadapp "$app_directory"

# Not --json: showapp honours that flag, backup does not and answers a human
# report.
backup_out=$(run_leither lapp backup -a "$APP_NAME")
echo "$backup_out"

# The MID the backup reports is the one that gets published. It appears there
# twice, as "AppID\t: <mid>" and as "appid= <mid>", so take either and refuse to
# guess when neither is present.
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

publish_args=(mimei publish --mid "$app_mid")
[[ -n "$PUBLISHER_KEY" ]] && publish_args+=(-k "$PUBLISHER_KEY")
"$LEITHER_BIN" "${publish_args[@]}"

umask 077
printf '%s\n' "$app_mid" > "$STATE_FILE"
if [[ -n "$PUBLISHER_KEY" ]]; then
  printf '%s\n' "$PUBLISHER_KEY" > "$PUBLISHER_KEY_STATE"
fi

echo "LifeDrive published"
echo "App MID: $app_mid"
