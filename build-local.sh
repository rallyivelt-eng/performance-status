#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
output="${1:-$root/build/Release}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
stage="$(mktemp -d "$output/.stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
scratch="$(mktemp -d "${TMPDIR:-/tmp}/ps-build.XXXXXX")"
trap 'rm -rf "$stage" "$scratch"' EXIT
app="$stage/PerformanceStatus.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$scratch/AppIcon.iconset"
"$root/Core/build-local.sh" "$scratch"
xcrun swiftc ${PS_BUILD_TARGET:+-target "$PS_BUILD_TARGET"} -O -swift-version 6 -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -I "$scratch" -L "$scratch" -lPerformanceStatusCore \
    "$root"/App/*.swift "$root"/Views/*.swift -o "$app/Contents/MacOS/PerformanceStatus"
plist="$app/Contents/Info.plist"
cp "$root/Resources/Info.plist" "$plist"
minos="$(xcrun vtool -show-build "$app/Contents/MacOS/PerformanceStatus" | awk '$1 == "minos" { print $2 }')"
[[ -n "$minos" ]]
plutil -replace LSMinimumSystemVersion -string "$minos" "$plist"
source_id="$(
    cd "$root"
    for file in App/*.swift Views/*.swift Core/*.swift Collectors/*.swift Collectors/Native/* \
        Resources/* Core/build-local.sh build-local.sh; do
        printf '%s\0' "$file"
        cat "$file"
        printf '\0'
    done | shasum -a 256 | awk '{ print $1 }'
)"
plutil -insert PSBuildSourceID -string "$source_id" "$plist"
xcrun swift "$root/Resources/MakeIcon.swift" "$scratch/AppIcon.iconset"
iconutil -c icns "$scratch/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ -d "$output/PerformanceStatus.app" ]]; then
    mv "$output/PerformanceStatus.app" "$stage/previous.app"
fi
if ! mv "$app" "$output/PerformanceStatus.app"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$output/PerformanceStatus.app"; fi
    exit 1
fi
printf '%s\n' "$output/PerformanceStatus.app"
