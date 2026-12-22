#!/usr/bin/env bash
# Build and install PhoneDive iOS onto a connected physical iPhone (iOS 27+).
set -euo pipefail
cd "$(dirname "$0")/../ios"
export RUSTUP_TOOLCHAIN=1.95.0

if [[ ! -f Config/Local.xcconfig ]]; then
  echo "Create ios/Config/Local.xcconfig first (see ios/Config/Local.xcconfig.example)." >&2
  exit 1
fi

if [[ ! -d .build/devicehub/Rust/Artifacts/DeviceHubFFI.xcframework ]]; then
  python3 Scripts/bootstrap.py
  bash Scripts/build-native.sh
fi

if [[ ! -d .build/sdk/WebRTC.xcframework ]]; then
  bash Scripts/prepare-webrtc.sh
fi

xcodegen generate --spec project.yml

UDID="${1:-$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /available|connected/ { for (i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) { print $i; exit } }')}"
if [[ -z "$UDID" ]]; then
  echo "No connected physical iPhone found — running unsigned generic iOS build."
  xcodebuild -project PhoneDive.xcodeproj -scheme PhoneDive \
    -destination 'generic/platform=iOS' -configuration Debug \
    -skipMacroValidation -skipPackagePluginValidation -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO build
  exit 0
fi

echo "Building PhoneDive for iPhone $UDID..."
xcodebuild -project PhoneDive.xcodeproj -scheme PhoneDive \
  -destination "id=$UDID" -configuration Debug \
  -skipMacroValidation -skipPackagePluginValidation -allowProvisioningUpdates \
  -derivedDataPath DerivedData build

echo "Installing PhoneDive.app on $UDID..."
xcrun devicectl device install app --device "$UDID" DerivedData/Build/Products/Debug-iphoneos/PhoneDive.app
echo "Done! Open PhoneDive on your iPhone."
