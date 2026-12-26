#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
flags=(-target arm64-apple-macos26.0 -module-cache-path build/swift-cache
       -framework AppKit -F .cache/sparkle-2.10.1 -framework Sparkle
       -Xlinker -rpath -Xlinker "$PWD/.cache/sparkle-2.10.1"
       -F .cache/sentry-9.38.0/Sentry.xcframework/macos-arm64_arm64e_x86_64 -framework Sentry -lc++ -Xlinker -ObjC)
sources=(app/main.swift app/Launcher/ZkMacOS/{GameFiles,GraphicalLauncher,DeveloperShortcut,UpdateChannel,ZeroKCompatibility,CrashReporting,Telemetry}.swift)
swiftc "${flags[@]}" -D UPDATE_CHECK_TESTS -D ZKMACOS_PACKAGED -D ZKMACOS_RELEASE \
    "${sources[@]}" tests/check-updates.swift -o build/check-updates
build/check-updates
for mode in development release; do
    if [[ "$mode" == release ]]; then flags+=(-D ZKMACOS_RELEASE_REPORTING); fi
    swiftc "${flags[@]}" -D CRASH_REPORT_TESTS "${sources[@]}" tests/check-crash-reporting.swift -o "build/check-reporting-$mode"
    "build/check-reporting-$mode"
done
