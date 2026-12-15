#!/bin/sh
# Run after a release build. No real profiles, schedules or launch services.
set -eu
cd "$(dirname "$0")/.."
tmp=$(rtk proxy mktemp -d)
trap 'rtk proxy rm -rf "$tmp"' EXIT
app="$tmp/ScheduleSmoke.app"
bin="$app/Contents/MacOS/AIBackup"
rtk proxy mkdir -p "$app/Contents/MacOS"
rtk proxy cp App/Info.plist "$app/Contents/Info.plist"
rtk proxy plutil -replace CFBundleIdentifier -string "org.aibackup.qa.smoke$(rtk proxy uuidgen)" "$app/Contents/Info.plist"
sdk=$(rtk proxy xcrun --show-sdk-path)
if [ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ]; then
    sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
fi
rtk proxy grep -v '/AIBackup.build/' .build/release/AIBackup.product/Objects.LinkFileList > "$tmp/objects"
rtk proxy swiftc -sdk "$sdk" -target "$(rtk proxy uname -m)-apple-macos14.0" -swift-version 6 \
    -I .build/release/Modules -I .build/checkouts/zstd/lib \
    App/BackupModel.swift App/SourceAccess.swift App/Schedules.swift Scripts/ScheduleSmoke.swift \
    -Xlinker -filelist -Xlinker "$tmp/objects" -o "$bin"
rtk proxy codesign --force --sign - --entitlements App/AIBackup.entitlements "$app"
rtk proxy "$bin" --prepare
rtk proxy "$bin" --run-schedules &
worker=$!
rtk proxy "$bin" --run-schedules
wait "$worker"
rtk proxy "$bin" --verify
