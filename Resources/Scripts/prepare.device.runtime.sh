#!/usr/bin/env bash
# Pinned, static iOS slices for the local paired-device update transport.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
url=https://github.com/jkcoxson/idevice/releases/download/v0.1.68/idevice-xcframework-v0.1.68.zip
sha256=c9eccdd1942de756d746a2569d93302774ab0eff1cff314ec8118f768b3d8dc7
curl --proto '=https' --proto-redir '=https' --fail --location --retry 3 --silent --show-error "$url" -o "$work/device.zip"
echo "$sha256  $work/device.zip" | shasum -a 256 -c -
unzip -q "$work/device.zip" 'swift/IDevice.xcframework/ios-arm64/*' 'swift/IDevice.xcframework/ios-arm64_x86_64-simulator/*' -d "$work"
for slice in ios-arm64 ios-arm64_x86_64-simulator; do
    from="$work/swift/IDevice.xcframework/$slice"
    test -s "$from/Headers/module.modulemap"
    test -s "$from/Headers/idevice.h"
    if [[ "$slice" = ios-arm64 ]]; then library=libidevice_ffi.a; else library=idevice-ios-sim.a; fi
    mkdir -p "$root/DeviceRuntime/$slice"
    cp -R "$from/Headers" "$root/DeviceRuntime/$slice/"
    cp "$from/$library" "$root/DeviceRuntime/$slice/libidevice.a"
done
