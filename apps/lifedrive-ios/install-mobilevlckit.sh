#!/bin/bash
set -euo pipefail

archive=${1:-}
if [[ -n "$archive" && "$archive" != /* ]]; then
    archive="$PWD/$archive"
fi

cd "$(dirname "$0")"
release=MobileVLCKit-3.7.3-319ed2c0-79128878
vendor="Vendor/$release"
if [[ -f "$vendor/MobileVLCKit.xcframework/Info.plist" && -f "$vendor/COPYING.txt" ]]; then
    exit 0
fi

mkdir -p Vendor
work=$(mktemp -d "Vendor/.mobilevlckit.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

if [[ -z "$archive" ]]; then
    archive="$PWD/$work/$release.tar.xz"
    curl --fail --location --retry 3 --output "$archive" \
        "https://download.videolan.org/pub/cocoapods/prod/$release.tar.xz"
fi
(
    cd "$work"
    printf '%s  %s\n' \
        '0d04059906962ddc9a7bd1ebaa12e1f9ae85eb2466116a97a2f46886dd27a0a9' \
        "$archive" | shasum -a 256 -c -
    tar -xf "$archive" MobileVLCKit-binary/MobileVLCKit.xcframework MobileVLCKit-binary/COPYING.txt
    mv MobileVLCKit-binary "$release"
    mv -n "$release" ..
)

[[ -f "$vendor/MobileVLCKit.xcframework/Info.plist" && -f "$vendor/COPYING.txt" ]]
