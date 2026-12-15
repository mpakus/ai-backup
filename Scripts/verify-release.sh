#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
version=$(rtk proxy /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' App/Info.plist)
expected="dist/AI-Backup-$version-macOS-$(rtk proxy uname -m).zip"
set -- dist/AI-Backup-*-macOS-*.zip
if [ "$#" -ne 1 ] || [ "$1" != "$expected" ] || [ ! -f "$expected" ]; then
    printf 'Expected exactly one release ZIP in dist/ matching %s\n' "$expected" >&2
    exit 1
fi

tmp=$(rtk proxy mktemp -d)
trap 'rtk proxy rm -rf "$tmp"' EXIT
rtk proxy ditto -x -k "$expected" "$tmp"
rtk proxy codesign --verify --strict "dist/AI Backup.app"
rtk proxy codesign --verify --strict "$tmp/AI Backup.app"
rtk proxy diff -rq "dist/AI Backup.app" "$tmp/AI Backup.app"
rtk proxy shasum -a 256 "$expected"
