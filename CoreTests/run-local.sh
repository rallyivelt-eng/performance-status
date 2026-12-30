#!/bin/bash
# 独立构建并执行宿主 Mac 上的核心 XCTest。产物只写入新建的临时目录。
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
build="$(mktemp -d "${TMPDIR:-/tmp}/PerformanceStatusCore.XXXXXX")"
if [[ "${1:-}" == "--budget" && $# -eq 1 ]]; then
    "$root/Core/build-local.sh" "$build"
    xcrun swiftc -O -parse-as-library -I "$build" -L "$build" -lPerformanceStatusCore \
        "$root/CoreTests/Probes/BudgetProbe.swift" -o "$build/BudgetProbe"
    exec "$build/BudgetProbe"
fi
if [[ $# -ne 0 ]]; then echo "用法: $0 [--budget]" >&2; exit 2; fi
developer="$(xcode-select -p)"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
test_frameworks="$developer/Platforms/MacOSX.platform/Developer/Library/Frameworks"
test_libs="$developer/Platforms/MacOSX.platform/Developer/usr/lib"
bundle="$build/PerformanceStatusCoreTests.xctest"
mkdir -p "$bundle/Contents/MacOS"
"$root/Core/build-local.sh" "$build" --testing
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PerformanceStatusCoreTests</string>
<key>CFBundleIdentifier</key><string>local.performancestatus.core-tests</string>
<key>CFBundlePackageType</key><string>BNDL</string>
</dict></plist>
PLIST
xcrun swiftc -swift-version 6 -sdk "$sdk" -parse-as-library -emit-library -Xlinker -bundle \
  -module-name PerformanceStatusCoreTests -I "$build" -L "$build" -lPerformanceStatusCore \
  -I "$test_libs" -F "$test_frameworks" -L "$test_libs" -Xlinker -rpath -Xlinker "$test_frameworks" \
  -Xlinker -rpath -Xlinker "$test_libs" "$root"/CoreTests/*.swift -o "$bundle/Contents/MacOS/PerformanceStatusCoreTests"
echo "临时产物 $build"
xcrun xctest "$bundle"
