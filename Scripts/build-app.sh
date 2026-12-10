#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
project_root="$(pwd -P)"
dist="$project_root/Dist"
info_plist="Resources/Info.plist"
app_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$info_plist")"
executable_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$info_plist")"
bundle="$dist/$app_name.app"

swift build -c release --product "$executable_name"
binary_dir="$(swift build -c release --show-bin-path)"
mkdir -p "$dist"
stage="$(mktemp -d "$dist/.bellek-stage.XXXXXX")"
staged_bundle="$stage/$app_name.app"
trap '/usr/bin/find "$stage" -depth -delete' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$staged_bundle/Contents/MacOS" "$staged_bundle/Contents/Resources"
install -m 755 "$binary_dir/$executable_name" "$staged_bundle/Contents/MacOS/$executable_name"
install -m 644 "$info_plist" "$staged_bundle/Contents/Info.plist"
install -m 644 Resources/AppIcon.icns "$staged_bundle/Contents/Resources/AppIcon.icns"
/usr/bin/plutil -lint "$staged_bundle/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$staged_bundle"
/usr/bin/codesign --verify --deep --strict "$staged_bundle"

# Publish an already verified bundle in one operation on the destination volume.
swift Scripts/PublishApp.swift "$staged_bundle" "$bundle"
printf '%s\n' "$bundle"
