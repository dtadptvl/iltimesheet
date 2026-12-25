#!/usr/bin/env bash
set -euo pipefail

# Reproducible unsigned ARM64 .ipa builder for IL Timesheet.
# Local Xcode First (Xcode 26.3+): uses persistent DerivedData for fast incremental builds by default.
# Pass `--clean` to force a full clean build.
# Builds for generic iOS device (iphoneos / arm64) with CODE_SIGNING_ALLOWED=NO,
# packages Payload/ILTimesheet.app into dist/ILTimesheet-unsigned.ipa,
# and verifies Info.plist metadata, ARM64 architecture, unsigned state, and SHA-256.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-$ROOT_DIR/build/DerivedData}"
STAGE_DIR="$ROOT_DIR/build/ipa-stage"
DIST_DIR="$ROOT_DIR/dist"
IPA_PATH="$DIST_DIR/ILTimesheet-unsigned.ipa"

CLEAN_BUILD=0
RELEASE_BUMP_TYPE=""
VERIFY_RELEASE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --clean)
      CLEAN_BUILD=1
      shift
      ;;
    --release)
      shift
      if [[ $# -eq 0 ]]; then
        echo "ERROR: --release requires patch|minor|major|auto" >&2
        exit 2
      fi
      RELEASE_BUMP_TYPE="$1"
      VERIFY_RELEASE=1
      shift
      ;;
    --verify-release)
      VERIFY_RELEASE=1
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [[ -n "$RELEASE_BUMP_TYPE" ]]; then
  echo "==> Ensuring automatic release version bump ($RELEASE_BUMP_TYPE)..."
  python3 "$ROOT_DIR/scripts/release_version.py" bump --type "$RELEASE_BUMP_TYPE" --ensure
fi

if [[ "$VERIFY_RELEASE" -eq 1 ]]; then
  echo "==> Pre-build release version guard check..."
  python3 "$ROOT_DIR/scripts/release_version.py" verify --for-release
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "ERROR: xcodebuild not found. Install Xcode 26.3 (or 16.4) and run xcode-select." >&2
  exit 1
fi

echo "==> Toolchain:"
xcodebuild -version

echo "==> Ensuring Xcode project is up to date..."
PBX_PATH="$ROOT_DIR/ILTimesheet.xcodeproj/project.pbxproj"
PBX_TMP="$(mktemp)"
if [[ -f "$PBX_PATH" ]]; then
  cp "$PBX_PATH" "$PBX_TMP"
fi
python3 "$ROOT_DIR/scripts/generate_xcodeproj.py"
if [[ -f "$PBX_TMP" ]] && cmp -s "$PBX_PATH" "$PBX_TMP"; then
  # Restore previous mtime when project file is byte-identical to preserve incremental build cache
  cp -p "$PBX_TMP" "$PBX_PATH"
fi
rm -f "$PBX_TMP"

mkdir -p "$DERIVED_DATA_PATH" "$STAGE_DIR" "$DIST_DIR"
rm -rf "$STAGE_DIR/Payload" "$IPA_PATH"

XCODE_ACTIONS=(build)
if [[ "$CLEAN_BUILD" -eq 1 ]]; then
  echo "==> Clean build requested; clearing DerivedData at $DERIVED_DATA_PATH..."
  rm -rf "$DERIVED_DATA_PATH"
  mkdir -p "$DERIVED_DATA_PATH"
  XCODE_ACTIONS=(clean build)
else
  echo "==> Incremental build using persistent DerivedData: $DERIVED_DATA_PATH"
fi

echo "==> Building Release ARM64 app (CODE_SIGNING_ALLOWED=NO)..."
xcodebuild \
  -project "$ROOT_DIR/ILTimesheet.xcodeproj" \
  -scheme ILTimesheet \
  -configuration Release \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  AD_HOC_CODE_SIGNING_ALLOWED=NO \
  "${XCODE_ACTIONS[@]}"

APP_PATH="$DERIVED_DATA_PATH/Build/Products/Release-iphoneos/ILTimesheet.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: Built app not found at $APP_PATH" >&2
  exit 1
fi

echo "==> Packaging unsigned IPA..."
PAYLOAD_DIR="$STAGE_DIR/Payload"
mkdir -p "$PAYLOAD_DIR"
cp -R "$APP_PATH" "$PAYLOAD_DIR/ILTimesheet.app"

# Strip any accidental signature artifacts in staged copy to guarantee clean unsigned IPA
rm -rf "$PAYLOAD_DIR/ILTimesheet.app/_CodeSignature" "$PAYLOAD_DIR/ILTimesheet.app/embedded.mobileprovision"

(cd "$STAGE_DIR" && zip -qry "$IPA_PATH" Payload)

echo "==> Verifying IPA contents, Info.plist, architecture, unsigned state, and SHA-256..."
ls -lh "$IPA_PATH"
stat -f "%z bytes" "$IPA_PATH" 2>/dev/null || wc -c "$IPA_PATH"
IPA_SHA256="$(shasum -a 256 "$IPA_PATH" | awk '{print $1}')"
echo "$IPA_SHA256  $IPA_PATH"

PLIST="$PAYLOAD_DIR/ILTimesheet.app/Info.plist"
BINARY="$PAYLOAD_DIR/ILTimesheet.app/ILTimesheet"

echo "CFBundleDisplayName:        $(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$PLIST")"
echo "CFBundleIdentifier:         $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
echo "CFBundleShortVersionString: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
echo "CFBundleVersion:            $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
echo "ILServerBaseURL:            $(/usr/libexec/PlistBuddy -c 'Print :ILServerBaseURL' "$PLIST")"
echo "MinimumOSVersion:           $(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$PLIST")"

if [[ "$VERIFY_RELEASE" -eq 1 ]]; then
  echo "==> Verifying release version increment & Info.plist parity..."
  python3 "$ROOT_DIR/scripts/release_version.py" verify --plist "$PLIST" --for-release --ipa-sha256 "$IPA_SHA256"
else
  echo "==> Verifying xcconfig & Info.plist version parity (dev build)..."
  python3 "$ROOT_DIR/scripts/release_version.py" verify --plist "$PLIST"
fi
echo "Binary architecture:"
file "$BINARY"
lipo -info "$BINARY"
echo "Code signing check (expected: code object is not signed at all):"
codesign -dv --verbose=2 "$PAYLOAD_DIR/ILTimesheet.app" 2>&1 || true

echo "==> SUCCESS: Unsigned ARM64 IPA created at $IPA_PATH"
