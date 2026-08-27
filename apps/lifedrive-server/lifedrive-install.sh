#!/usr/bin/env bash
set -euo pipefail

RELEASE_BASE="${LIFEDRIVE_RELEASE_BASE:-https://github.com/cfa532/lifedrive-installer/releases/latest/download}"
ARCHIVE_NAME="lifedrive-bundle.tar.gz"
CHECKSUM_NAME="$ARCHIVE_NAME.sha256"
LEITHER_WORKDIR="${LIFEDRIVE_WORKDIR:-}"
setup_command_args=()
setup_arg_count=0

usage() {
  cat <<'EOF'
Usage: lifedrive-install.sh [installer options] [setup options]

Installer options:
  --leither-root DIR        Leither working directory containing the executable.
  --release-base URL        Alternate GitHub Release asset base URL.

Setup options are forwarded to lifeDrive-setup.sh. Common examples:
  --registry-url URL
  --publisher-key FILE
  --recover
  --skip-domain
EOF
}

while (( $# )); do
  case "$1" in
    --leither-root)
      shift
      [[ $# -gt 0 ]] || { echo "--leither-root requires a directory" >&2; exit 2; }
      LEITHER_WORKDIR="$1"
      ;;
    --release-base)
      shift
      [[ $# -gt 0 ]] || { echo "--release-base requires a URL" >&2; exit 2; }
      RELEASE_BASE="${1%/}"
      ;;
    -h|--help) usage; exit 0 ;;
    *) setup_command_args+=("$1"); setup_arg_count=$((setup_arg_count + 1)) ;;
  esac
  shift
done

if [[ -z "$LEITHER_WORKDIR" ]]; then
  if [[ -x "$PWD/Leither" ]]; then
    LEITHER_WORKDIR="$PWD"
  else
    leither_on_path=$(command -v Leither 2>/dev/null || true)
    if [[ -n "$leither_on_path" ]]; then
      LEITHER_WORKDIR=$(cd "$(dirname "$leither_on_path")" && pwd)
    fi
  fi
fi
if [[ -z "$LEITHER_WORKDIR" || ! -x "$LEITHER_WORKDIR/Leither" ]]; then
  echo "LifeDrive installer could not locate the Leither root." >&2
  echo "Run it from that directory or pass --leither-root DIR." >&2
  exit 1
fi
LEITHER_WORKDIR=$(cd "$LEITHER_WORKDIR" && pwd)

if ! command -v curl >/dev/null 2>&1; then
  echo "LifeDrive installation requires curl." >&2
  exit 1
fi
if ! command -v tar >/dev/null 2>&1; then
  echo "LifeDrive installation requires tar." >&2
  exit 1
fi

INSTALL_TEMP=$(mktemp -d "${TMPDIR:-/tmp}/lifedrive-install.XXXXXX")
cleanup() {
  case "$INSTALL_TEMP" in
    "${TMPDIR:-/tmp}"/lifedrive-install.*) rm -rf -- "$INSTALL_TEMP" ;;
  esac
}
trap cleanup EXIT HUP INT TERM

echo "Downloading the latest LifeDrive release from GitHub..."
curl -fL --retry 3 --connect-timeout 20 -o "$INSTALL_TEMP/$ARCHIVE_NAME" "$RELEASE_BASE/$ARCHIVE_NAME"
curl -fL --retry 3 --connect-timeout 20 -o "$INSTALL_TEMP/$CHECKSUM_NAME" "$RELEASE_BASE/$CHECKSUM_NAME"

expected_checksum=$(awk 'NR==1 {print $1}' "$INSTALL_TEMP/$CHECKSUM_NAME")
if command -v sha256sum >/dev/null 2>&1; then
  actual_checksum=$(sha256sum "$INSTALL_TEMP/$ARCHIVE_NAME" | awk '{print $1}')
elif command -v shasum >/dev/null 2>&1; then
  actual_checksum=$(shasum -a 256 "$INSTALL_TEMP/$ARCHIVE_NAME" | awk '{print $1}')
else
  echo "LifeDrive installation requires sha256sum or shasum." >&2
  exit 1
fi
if [[ ! "$expected_checksum" =~ ^[a-fA-F0-9]{64}$ || "$actual_checksum" != "$expected_checksum" ]]; then
  echo "LifeDrive release verification failed; the downloaded bundle was not installed." >&2
  exit 1
fi

mkdir -p "$INSTALL_TEMP/bundle"
tar -xzf "$INSTALL_TEMP/$ARCHIVE_NAME" -C "$INSTALL_TEMP/bundle"
if [[ ! -x "$INSTALL_TEMP/bundle/lifeDrive/lifeDrive-setup.sh" || ! -f "$INSTALL_TEMP/bundle/lifeDrive/main.go" ]]; then
  echo "LifeDrive release verification failed; required files are missing." >&2
  exit 1
fi

backup_dir="$LEITHER_WORKDIR/deploy-backups/lifedrive-$(date -u +%Y%m%dT%H%M%SZ)"
if [[ -d "$LEITHER_WORKDIR/lifeDrive" ]]; then
  mkdir -p "$backup_dir"
  if [[ -d "$LEITHER_WORKDIR/lifeDrive" ]]; then cp -R "$LEITHER_WORKDIR/lifeDrive" "$backup_dir/"; fi
  echo "Previous LifeDrive files backed up to $backup_dir"
fi

mkdir -p "$LEITHER_WORKDIR/lifeDrive"
# Remove the previous top-level JavaScript MApp entries before installing the
# Go dispatcher. Web assets below their hashed asset directory are retained.
old_entry_files=(
  access_check.js access_get_security_mode.js drive_get_state.js drive_list.js drive_open.js
  file_get_info.js file_read.js folder_create.js health.js object_copy.js object_move.js
  object_purge.js object_trash.js server_capabilities.js trash_list.js trash_restore.js
  upload_abort.js upload_begin.js upload_complete.js upload_write.js access_check.test.mjs
  lifeDrive-install-service.sh
)
for old_entry in "${old_entry_files[@]}"; do
  old_path="$LEITHER_WORKDIR/lifeDrive/$old_entry"
  if [[ -f "$old_path" ]]; then rm -f -- "$old_path"; fi
done
# Remove the obsolete nested web build. The Leither entry bootstrap resolves
# the current top-level browser objects below /mm/<app-mid>:<version>/.
old_web_dir="$LEITHER_WORKDIR/lifeDrive/web"
if [[ -d "$old_web_dir" ]]; then rm -rf -- "$old_web_dir"; fi
# Tahoe V0.24.05 derives the same application-entry short name, "index", from
# index.html and index_entry.js. Remove the rejected TweetWeb-era filename when
# upgrading to the distinct top-level browser object lifedrive.js.
old_browser_entry="$LEITHER_WORKDIR/lifeDrive/index_entry.js"
if [[ -f "$old_browser_entry" ]]; then rm -f -- "$old_browser_entry"; fi
# CSS is embedded in index.html. An index.css object collides with index.html
# under the same V0.24.05 short-name normalization.
old_browser_style="$LEITHER_WORKDIR/lifeDrive/index.css"
if [[ -f "$old_browser_style" ]]; then rm -f -- "$old_browser_style"; fi
cp -R "$INSTALL_TEMP/bundle/lifeDrive/." "$LEITHER_WORKDIR/lifeDrive/"
chmod 700 "$LEITHER_WORKDIR/lifeDrive"
chmod 700 "$LEITHER_WORKDIR/lifeDrive/"*.sh

export LIFEDRIVE_WORKDIR="$LEITHER_WORKDIR"
export LIFEDRIVE_LEITHER_PATH="$LEITHER_WORKDIR/Leither"
setup_command=("$LEITHER_WORKDIR/lifeDrive/lifeDrive-setup.sh")
if (( setup_arg_count )); then
  setup_command+=("${setup_command_args[@]}")
fi
"${setup_command[@]}"
