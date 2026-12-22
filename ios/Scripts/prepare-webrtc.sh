#!/usr/bin/env bash
# Downloads and verifies WebRTC.xcframework (stasel/WebRTC M159) for the Skydive provider.
set -euo pipefail
cd "$(dirname "$0")/.."

SDK_DIR=".build/sdk"
ARCHIVE="$SDK_DIR/WebRTC-M159.xcframework.zip"
FRAMEWORK="$SDK_DIR/WebRTC.xcframework"
EXPECTED_SHA="34c3be7fbb40818e1f56215d58998811771692c8324d4583a1237ecc6fbaffa7"
URL="https://github.com/stasel/WebRTC/releases/download/159.0.0/WebRTC-M159.xcframework.zip"

if [[ -d "$FRAMEWORK" ]]; then
  exit 0
fi

mkdir -p "$SDK_DIR"
if [[ ! -f "$ARCHIVE" ]]; then
  echo "Downloading WebRTC.xcframework (M159)..."
  curl --retry 3 -fsSL "$URL" -o "$ARCHIVE"
fi

echo "$EXPECTED_SHA  $ARCHIVE" | shasum -a 256 -c -
ditto -x -k "$ARCHIVE" "$SDK_DIR"
echo "WebRTC.xcframework ready at ios/$FRAMEWORK"
