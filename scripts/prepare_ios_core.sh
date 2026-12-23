#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then echo 'macOS with Xcode is required.' >&2; exit 1; fi
version="$(sed -n 's/^version:[[:space:]]*//p' "$ROOT/pubspec.yaml" | tr -d '\r')"
if [[ "$version" != '1.0.208+223' ]]; then
  echo "No verified iOS archives for App version $version" >&2; exit 1
fi
core="$ROOT/prebuilt/core"
# SHA256 pinned for core-v1.0.208+223 at 7cce4c0b7a50f54841bf0b9d47963b5f0dc1785f; verified from novel-core Release metadata.
(
  cd "$core"
  shasum -a 256 -c <<'SUMS'
135f263b77b6bac71fbbabf8c3d26697b92380f0336276711c1b64428c4692b0  fqapi_core-1.0.208+223-ios-arm64.a
576689c0e6451dc5645f5ecb605eb31b6454c543971c59da6420f83dae9692de  fqapi_core-1.0.208+223-ios-sim-arm64.a
093da8f2e012ddcf28d4a86e9c78ef24a64ec6bacf75975366e654b988018e86  fqapi_core-1.0.208+223-ios-sim-x86_64.a
SUMS
)
device="$core/fqapi_core-$version-ios-arm64.a"
sim_arm="$core/fqapi_core-$version-ios-sim-arm64.a"
sim_intel="$core/fqapi_core-$version-ios-sim-x86_64.a"
xcrun lipo "$device" -verify_arch arm64
xcrun lipo "$sim_arm" -verify_arch arm64
xcrun lipo "$sim_intel" -verify_arch x86_64
mkdir -p "$ROOT/ios/Frameworks/iphoneos" "$ROOT/ios/Frameworks/iphonesimulator"
cp "$device" "$ROOT/ios/Frameworks/iphoneos/libfqapi_core.a"
# Only simulator slices may share a fat archive; device arm64 has a different platform.
xcrun lipo -create "$sim_arm" "$sim_intel" -output "$ROOT/ios/Frameworks/iphonesimulator/libfqapi_core.a"
xcrun lipo "$ROOT/ios/Frameworks/iphonesimulator/libfqapi_core.a" -verify_arch arm64 x86_64
