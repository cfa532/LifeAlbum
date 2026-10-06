#!/bin/bash
set -euo pipefail

if (( $# != 3 )); then
  echo "Usage: build.sh VERSION PACKAGE_DIRECTORY OUTPUT_DIRECTORY" >&2
  exit 2
fi

version="$1"
bundle_version="${version%%[-+]*}"
package_directory=$(cd "$2" && pwd)
output_directory="$3"
node_version="${NODE_RUNTIME_VERSION:-22.23.3}"
script_directory=$(cd "$(dirname "$0")" && pwd)

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.-]+)?$ ]] || { echo "Invalid LePan version: $version" >&2; exit 2; }
for required in package.json bin/lifedrive.js dist/lifedrive-install.sh dist/lifedrive-bundle.tar.gz dist/lifedrive-bundle.tar.gz.sha256; do
  [[ -f "$package_directory/$required" ]] || { echo "Package input is missing $required." >&2; exit 1; }
done

mkdir -p "$output_directory"
output_directory=$(cd "$output_directory" && pwd)
work_directory=$(mktemp -d "${TMPDIR:-/tmp}/lepan-macos-installer.XXXXXX")
trap 'rm -rf "$work_directory"' EXIT

checksums="$work_directory/SHASUMS256.txt"
curl --fail --location --silent --show-error \
  "https://nodejs.org/download/release/v$node_version/SHASUMS256.txt" \
  --output "$checksums"

for architecture in arm64 x64; do
  archive="node-v$node_version-darwin-$architecture.tar.gz"
  archive_path="$work_directory/$archive"
  curl --fail --location --silent --show-error \
    "https://nodejs.org/download/release/v$node_version/$archive" \
    --output "$archive_path"
  expected_hash=$(awk -v name="$archive" '$2 == name { print $1 }' "$checksums")
  [[ -n "$expected_hash" ]] || { echo "Node.js checksum was not found for $archive." >&2; exit 1; }
  actual_hash=$(shasum -a 256 "$archive_path" | awk '{ print $1 }')
  [[ "$actual_hash" == "$expected_hash" ]] || { echo "Node.js checksum verification failed for $archive." >&2; exit 1; }

  architecture_directory="$work_directory/$architecture"
  payload_directory="$architecture_directory/payload"
  scripts_directory="$architecture_directory/scripts"
  app_path="$payload_directory/Applications/LePan Setup.app"
  resources="$app_path/Contents/Resources"
  mkdir -p "$app_path/Contents/MacOS" "$resources/runtime" "$resources/package" "$scripts_directory"
  cp "$script_directory/Info.plist" "$app_path/Contents/Info.plist"
  plutil -replace CFBundleShortVersionString -string "$bundle_version" "$app_path/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "$bundle_version" "$app_path/Contents/Info.plist"
  cp "$script_directory/launcher.sh" "$app_path/Contents/MacOS/LePanSetupLauncher"
  tar -xzf "$archive_path" -C "$architecture_directory"
  cp -R "$architecture_directory/node-v$node_version-darwin-$architecture/." "$resources/runtime/"
  cp -R "$package_directory/." "$resources/package/"
  # Native setup runs the launcher directly, so include its runtime libraries.
  npm --prefix "$resources/package" install --omit=dev --ignore-scripts --no-package-lock
  cp "$script_directory/run-setup.command" "$resources/run-setup.command"
  chmod 755 "$app_path/Contents/MacOS/LePanSetupLauncher" "$resources/run-setup.command" "$resources/runtime/bin/node"
  codesign --force --deep --sign - "$app_path"
  cp "$script_directory/postinstall" "$scripts_directory/postinstall"
  chmod 755 "$scripts_directory/postinstall"

  pkgbuild \
    --root "$payload_directory" \
    --scripts "$scripts_directory" \
    --identifier uk.inoku.lepan.setup \
    --version "$bundle_version" \
    "$output_directory/LePan-Setup-macos-$architecture.pkg"
done
