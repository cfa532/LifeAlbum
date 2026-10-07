#!/bin/bash
set -u

resources_dir=$(cd "$(dirname "$0")" && pwd)
node_bin="$resources_dir/runtime/bin/node"
launcher="$resources_dir/package/bin/lifedrive.js"

clear
printf '\nLePan Setup\n'
printf 'This window will guide you through setting up your private cloud drive.\n\n'

if [[ ! -x "$node_bin" ]]; then
  printf 'LePan setup stopped: the private Node.js runtime is missing.\n'
  status=1
elif [[ ! -f "$launcher" ]]; then
  printf 'LePan setup stopped: the setup files are incomplete.\n'
  status=1
else
  export PATH="$(dirname "$node_bin"):$PATH"
  # Use the bundled installer’s node discovery and directory layout, just as
  # npm setup does. Do not force a fresh root when a node already exists.
  printf 'New installations use ~/.local/share/leither, with LePan files in its lepan folder.\n\n'
  "$node_bin" "$launcher" --household
  status=$?
  printf '\n'
  if (( status == 0 )); then
    printf 'LePan setup finished successfully.\n'
  else
    printf 'LePan setup stopped with exit code %s.\n' "$status"
  fi
fi

printf '\nPress Return to close this window.'
IFS= read -r _
exit "$status"
