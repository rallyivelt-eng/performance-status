#!/bin/bash
# 为 Apple Silicon 生成本地临时签名的预览包，不上传或提交公证。
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$root/build/distribution}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/performance-status-dmg.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
export PS_BUILD_TARGET=arm64-apple-macosx14.0
"$root/build-local.sh" "$stage/volume"
app="$stage/volume/PerformanceStatus.app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
minos="$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")"
[[ "$minos" == 14.0 && "$(lipo -archs "$app/Contents/MacOS/PerformanceStatus")" == arm64 ]]
codesign --verify --strict --verbose=2 "$app"
name="PerformanceStatus-$version-Preview-arm64.dmg"
if [[ -e "$out/$name" || -e "$out/$name.sha256" ]]; then
    echo "目标产物已存在，请指定新目录以保留旧版。" >&2
    exit 1
fi
ln -s /Applications "$stage/volume/Applications"
hdiutil create -quiet -fs HFS+ -volname "Performance Status $version" \
    -srcfolder "$stage/volume" -format UDZO "$stage/$name"
hdiutil verify "$stage/$name"
mv "$stage/$name" "$out/"
cd "$out"
shasum -a 256 "$name" | tee "$name.sha256"
echo "$out/$name"
