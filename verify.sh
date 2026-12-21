#!/bin/bash
# Host tests + unsigned arm64 linking. This deliberately never talks to an iPad or an account.
set -euo pipefail
cd "$(dirname "$0")"

plutil -lint Config/*.plist Config/*.entitlements IntelligentControl.xcodeproj/project.pbxproj \
    SimulatorTests/Flows.xcodeproj/project.pbxproj
xmllint --noout IntelligentControl.xcodeproj/xcshareddata/xcschemes/IntelligentControl.xcscheme \
    SimulatorTests/Flows.xcodeproj/xcshareddata/xcschemes/FlowHost.xcscheme
swift test --cache-path .build/cache --config-path .build/config --security-path .build/security

link() {
    local name=$1
    shift
    xcrun --sdk iphoneos swiftc -target arm64-apple-ios17.4 -module-cache-path .build/Modules \
        -parse-as-library -emit-executable -module-name "$name" "$@" -o ".build/$name"
    xcrun vtool -show-build ".build/$name"
}

link IntelligentControl App/*.swift ScreenTime/*.swift Core/*.swift
for target in Monitor Shield Action; do
    sources=("$target"/*.swift)
    if [[ $target == Monitor ]]; then sources+=(Core/*.swift ScreenTime/*.swift); fi
    link "$target" -application-extension -Xlinker -e -Xlinker _NSExtensionMain "${sources[@]}"
done
link Report -application-extension Report/*.swift
dependencies=$(xcrun otool -L .build/Report)
if [[ "$dependencies" == *libsqlite3* ]]; then
    echo "Report must not link SQLite" >&2
    exit 1
fi
