#!/usr/bin/env bash
set -euo pipefail

# Reproducible unsigned ARM64 .ipa builder for IL Timesheet.
# Builds for generic iOS device (iphoneos / arm64) with CODE_SIGNING_ALLOWED=NO,
# packages Payload/ILTimesheet.app into dist/ILTimesheet-unsigned.ipa,
# and verifies Info.plist metadata, ARM64 architecture, and unsigned state.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build/ios-release"
DIST_DIR="$ROOT_DIR/dist"
IPA_PATH="$DIST_DIR/ILTimesheet-unsigned.ipa"

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "ERROR: xcodebuild not found. Install Xcode 26.3 (or 16.4) and run xcode-select." >&2
  exit 1
fi

echo "==> Toolchain:"
xcodebuild -version

echo "==> Regenerating Xcode project..."
python3 "$ROOT_DIR/scripts/generate_xcodeproj.py"

echo "==> Cleaning previous build output..."
rm -rf "$BUILD_DIR" "$IPA_PATH"
mkdir -p "$BUILD_DIR" "$DIST_DIR"

echo "==> Building Release ARM64 app (CODE_SIGNING_ALLOWED=NO)..."
xcodebuild \
  -project "$ROOT_DIR/ILTimesheet.xcodeproj" \
  -scheme ILTimesheet \
  -configuration Release \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  AD_HOC_CODE_SIGNING_ALLOWED=NO \
  clean build

APP_PATH="$BUILD_DIR/DerivedData/Build/Products/Release-iphoneos/ILTimesheet.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: Built app not found at $APP_PATH" >&2
  exit 1
fi

# Strip any accidental signature artifacts to guarantee clean unsigned IPA
rm -rf "$APP_PATH/_CodeSignature" "$APP_PATH/embedded.mobileprovision"

echo "==> Packaging unsigned IPA..."
PAYLOAD_DIR="$BUILD_DIR/Payload"
rm -rf "$PAYLOAD_DIR"
mkdir -p "$PAYLOAD_DIR"
cp -R "$APP_PATH" "$PAYLOAD_DIR/ILTimesheet.app"

(cd "$BUILD_DIR" && zip -qry "$IPA_PATH" Payload)

echo "==> Verifying IPA contents, Info.plist, architecture, and signing state..."
ls -lh "$IPA_PATH"
PLIST="$PAYLOAD_DIR/ILTimesheet.app/Info.plist"
BINARY="$PAYLOAD_DIR/ILTimesheet.app/ILTimesheet"

echo "CFBundleDisplayName: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$PLIST")"
echo "CFBundleIdentifier:  $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
echo "CFBundleShortVersionString: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
echo "CFBundleVersion:     $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
echo "Binary architecture:"
file "$BINARY"
lipo -info "$BINARY"
echo "Code signing check (expected: code object is not signed at all):"
codesign -dv --verbose=2 "$PAYLOAD_DIR/ILTimesheet.app" 2>&1 || true

echo "==> SUCCESS: Unsigned ARM64 IPA created at $IPA_PATH"
