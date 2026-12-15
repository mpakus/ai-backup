#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
configuration=${1:-debug}
case "$configuration" in
    debug|release) ;;
    *) printf '%s\n' "Usage: sh Scripts/build-app.sh [debug|release]" >&2; exit 2 ;;
esac
developer=$(rtk proxy xcode-select -p)
if [ "$developer" = /Library/Developer/CommandLineTools ] && [ -d "$developer/SDKs/MacOSX26.5.sdk" ]; then
    # shortcut: this CLT ships the 27.2 SDK without its SwiftUI macro plugin. Full Xcode uses its default SDK.
    export SDKROOT="$developer/SDKs/MacOSX26.5.sdk"
    set -- --build-system native
else
    set --
fi
rtk proxy swift build "$@" --configuration "$configuration" --product AIBackup
build_dir=$(rtk proxy swift build "$@" --configuration "$configuration" --show-bin-path)
bundle="dist/AI Backup.app"
rtk proxy mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
rtk proxy mkdir -p "$bundle/Contents/Library/LaunchAgents"
rtk proxy install -m 644 Services/org.aibackup.schedule.plist "$bundle/Contents/Library/LaunchAgents/"
rtk proxy install -m 755 "$build_dir/AIBackup" "$bundle/Contents/MacOS/AIBackup"
rtk proxy install -m 644 App/Info.plist "$bundle/Contents/Info.plist"
rtk proxy install -m 644 App/Resources/AppIcon.icns "$bundle/Contents/Resources/AppIcon.icns"
rtk proxy install -m 644 App/Resources/Zstandard-LICENSE.txt "$bundle/Contents/Resources/Zstandard-LICENSE.txt"
if [ "$configuration" = release ]; then
    rtk proxy strip -S -x "$bundle/Contents/MacOS/AIBackup"
fi
rtk proxy codesign --force --sign - --entitlements App/AIBackup.entitlements "$bundle"
rtk proxy codesign --verify --strict "$bundle"
printf '%s\n' "$bundle"

if [ "$configuration" = release ]; then
    version=$(rtk proxy /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$bundle/Contents/Info.plist")
    architecture=$(rtk proxy uname -m)
    archive="dist/AI-Backup-$version-macOS-$architecture.zip"
    staging=$(rtk proxy mktemp -d dist/.packaging.XXXXXX)
    trap 'rtk proxy rm -rf "$staging"' EXIT
    rtk proxy ditto -c -k --keepParent "$bundle" "$staging/AI-Backup.zip"
    rtk proxy unzip -tq "$staging/AI-Backup.zip" >/dev/null
    rtk proxy mv -f "$staging/AI-Backup.zip" "$archive"
    for previous in dist/AI-Backup-*-macOS-*.zip; do
        [ "$previous" = "$archive" ] || rtk proxy rm -f "$previous"
    done
    printf '%s\n' "$archive"
fi
