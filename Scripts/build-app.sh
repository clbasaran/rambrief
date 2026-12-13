#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
project_root="$(pwd -P)"
dist="$project_root/Dist"
info_plist="Resources/Info.plist"
RAMBRIEF_SIGN_IDENTITY="${RAMBRIEF_SIGN_IDENTITY:-}"
RAMBRIEF_NOTARY_PROFILE="${RAMBRIEF_NOTARY_PROFILE:-}"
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
if [[ -n "$RAMBRIEF_SIGN_IDENTITY" ]]; then
    /usr/bin/codesign --force --options runtime --timestamp --sign "$RAMBRIEF_SIGN_IDENTITY" "$staged_bundle"
elif [[ -n "$RAMBRIEF_NOTARY_PROFILE" ]]; then
    echo "Set RAMBRIEF_SIGN_IDENTITY to a Developer ID Application identity first" >&2
    exit 1
else
    /usr/bin/codesign --force --sign - "$staged_bundle"
fi
/usr/bin/codesign --verify --deep --strict "$staged_bundle"

if [[ -n "$RAMBRIEF_SIGN_IDENTITY" ]]; then
    version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info_plist")"
    archive="$executable_name-$version-$(uname -m).zip"
    if [[ -e "$dist/$archive" || -e "$dist/$archive.sha256" ]]; then
        echo "Archive already exists. Preserve it before rebuilding." >&2
        exit 1
    fi
    if [[ -n "$RAMBRIEF_NOTARY_PROFILE" ]]; then
        ditto -c -k --keepParent "$staged_bundle" "$stage/submit.zip"
        xcrun notarytool submit "$stage/submit.zip" --keychain-profile "$RAMBRIEF_NOTARY_PROFILE" --wait
        xcrun stapler staple "$staged_bundle"
        xcrun stapler validate "$staged_bundle"
        spctl --assess --type execute "$staged_bundle"
    fi
    ditto -c -k --keepParent "$staged_bundle" "$stage/$archive"
    ditto -x -k "$stage/$archive" "$stage/check"
    codesign --verify --deep --strict "$stage/check/$app_name.app"
    (cd "$stage" && shasum -a 256 "$archive" > "$archive.sha256")
    mv "$stage/$archive" "$stage/$archive.sha256" "$dist/"
fi

# Publish an already verified bundle in one operation on the destination volume.
swift Scripts/PublishApp.swift "$staged_bundle" "$bundle"
printf '%s\n' "$bundle"
