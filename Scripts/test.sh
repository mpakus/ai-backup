#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
developer=$(rtk proxy xcode-select -p)
clt_testing="$developer/Library/Developer"
macros="$developer/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
if [ -f "$macros" ] && [ -d "$clt_testing/Frameworks/Testing.framework" ]; then
    exec rtk proxy swift test --build-system native --package-path Packages/BackupKit \
        -Xswiftc "-F$clt_testing/Frameworks" \
        -Xswiftc -Xfrontend -Xswiftc -load-plugin-library -Xswiftc -Xfrontend -Xswiftc "$macros" \
        -Xlinker "-F$clt_testing/Frameworks" -Xlinker "-L$clt_testing/usr/lib" \
        -Xlinker -rpath -Xlinker "$clt_testing/Frameworks" -Xlinker -rpath -Xlinker "$clt_testing/usr/lib" "$@"
fi
exec rtk proxy swift test --package-path Packages/BackupKit "$@"
