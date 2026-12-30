#!/bin/bash
# 为本机客户端或测试宿主构建同一核心模块。调用方拥有指定的产物目录。
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 || ( $# -eq 2 && "$2" != "--testing" ) ]]; then
    echo "用法: $0 <输出目录> [--testing]" >&2
    exit 2
fi
root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$1"
build="$(cd "$1" && pwd)"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
options=(-O -swift-version 6 -enable-experimental-feature CheckImplementationOnly)
if [[ "${2:-}" == "--testing" ]]; then options+=(-enable-testing); fi
xcrun clang ${PS_BUILD_TARGET:+-target "$PS_BUILD_TARGET"} -O2 -isysroot "$sdk" -c "$root/Collectors/Native/LocalCounters.c" -o "$build/LocalCounters.o"
xcrun swiftc ${PS_BUILD_TARGET:+-target "$PS_BUILD_TARGET"} "${options[@]}" -sdk "$sdk" -I "$root/Collectors/Native" \
    -emit-library -static -emit-module -module-name PerformanceStatusCore \
    -emit-module-path "$build/PerformanceStatusCore.swiftmodule" \
    "$root"/Core/*.swift "$root"/Collectors/*.swift "$build/LocalCounters.o" -o "$build/libPerformanceStatusCore.a"
