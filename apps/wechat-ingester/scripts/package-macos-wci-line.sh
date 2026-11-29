#!/bin/bash
# Package the LINE media backup helper as a signed macOS .app, independent of
# the WeChat bundle. A signed app bundle is what lets the background launchd
# agent hold Full Disk Access (TCC records scoped access against the signed
# bundle), so it can read LINE's group-container media cache unattended.
# Build in a fresh staging path; install only after the bundle verifies.
set -euo pipefail
if [[ $# != 3 || "$(uname -s)" != Darwin ]]; then
    echo "Usage (macOS): $0 <built-wci-binary> <output.app> <Developer-ID-Application-identity|--unsigned>" >&2
    exit 1
fi
binary="$1"
bundle="$2"
identity="$3"
script_dir="$(cd "$(dirname "$0")" && pwd)"
icon_source="$script_dir/../assets/line-backup.png"
if [[ ! -f "$binary" || "$bundle" != *.app || -e "$bundle" ]]; then
    echo "Use an existing binary and a new .app output path." >&2
    exit 1
fi
if [[ ! -f "$icon_source" ]]; then
    echo "The LINE Backup icon asset is missing." >&2
    exit 1
fi
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 700 "$binary" "$bundle/Contents/MacOS/wci"
icon_work="$(mktemp -d "${TMPDIR:-/tmp}/wci-line-icon.XXXXXX")"
trap 'rm -rf "$icon_work"' EXIT
iconset="$icon_work/LINEBackup.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$icon_source" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -z "$retina" "$retina" "$icon_source" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$bundle/Contents/Resources/LINEBackup.icns"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>uk.inoku.line-ingester</string>
    <key>CFBundleName</key><string>LINE Backup</string>
    <key>CFBundleDisplayName</key><string>LINE Backup</string>
    <key>CFBundleExecutable</key><string>wci</string>
    <key>CFBundleIconFile</key><string>LINEBackup.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMultipleInstancesProhibited</key><true/>
    <key>LSBackgroundOnly</key><true/>
</dict></plist>
PLIST
plutil -lint "$bundle/Contents/Info.plist"
if [[ "$identity" == --unsigned ]]; then
    echo "App assembled for owner signing. Sign with the existing Developer ID before installation."
    exit 0
fi
codesign --force --sign "$identity" --options runtime --timestamp "$bundle"
codesign --verify --strict --verbose=2 "$bundle"
codesign -d -r- "$bundle"
