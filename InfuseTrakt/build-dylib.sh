#!/usr/bin/env bash
set -euo pipefail

project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
output_dir=${1:-"$project_dir/artifacts"}

if ! command -v xcrun >/dev/null 2>&1; then
    echo "xcrun is required; run this script on macOS with Xcode installed" >&2
    exit 1
fi

mkdir -p "$output_dir"
xcrun --sdk iphoneos clang \
    -arch arm64 \
    -dynamiclib \
    -fobjc-arc \
    -fmodules \
    -miphoneos-version-min=13.0 \
    -framework Foundation \
    -Wl,-install_name,@rpath/InfuseTrakt.dylib \
    -Wl,-dead_strip \
    "$project_dir/Tweak.m" \
    -o "$output_dir/InfuseTrakt.dylib"

codesign --force --sign - "$output_dir/InfuseTrakt.dylib"
echo "built $output_dir/InfuseTrakt.dylib"
