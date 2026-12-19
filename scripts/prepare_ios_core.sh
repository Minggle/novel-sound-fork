#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then echo 'macOS with Xcode is required.' >&2; exit 1; fi
version="$(sed -n 's/^version:[[:space:]]*//p' "$ROOT/pubspec.yaml" | tr -d '\r')"
if [[ "$version" != '1.0.207+219' ]]; then
  echo "No verified iOS archives for App version $version" >&2; exit 1
fi
core="$ROOT/prebuilt/core"
# SHA256 pinned for core-v1.0.207+219 at 6e6e9f61c5ba070ea1cd87760b0be3be03a1940d; verified from novel-core Release metadata.
(
  cd "$core"
  shasum -a 256 -c <<'SUMS'
4cae6b8c1b3efd19dbfeb63b4ab89b407f8f0e6ca18a3deac8201ddf809d4a0c  fqapi_core-1.0.207+219-ios-arm64.a
4275712cac9f07c5501a74bd1a470a9ec77f42203e0c3593674e074f1d7cab10  fqapi_core-1.0.207+219-ios-sim-arm64.a
3ec2d2f37aae3e76ccb86c39b8b6039dfe31873d8295d3856dc89f6b43d3584d  fqapi_core-1.0.207+219-ios-sim-x86_64.a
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
