#!/usr/bin/env bash
# Builds ComusicIOS with xcodebuild and packages an unsigned .ipa (Payload/ComusicIOS.app).
# Usage: Scripts/build-ipa.sh [Release|Debug]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

CONF="${1:-Release}"
SCHEME="${COMUSIC_SCHEME:-ComusicIOS}"
case "$CONF" in
  release|Release) CONF="Release" ;;
  debug|Debug) CONF="Debug" ;;
  goco|GoCo|goco-release|GoCoRelease) CONF="GoCoRelease"; SCHEME="GoCo" ;;
  goco-debug|GoCoDebug) CONF="GoCoDebug"; SCHEME="GoCo" ;;
esac

XCCONFIG="$ROOT/Sources/iOS&iPadOS/Config/Shared.xcconfig"
xcconfig_setting() {
  awk -v key="$1" '$1 == key && $2 == "=" { sub(/^[^=]*=[[:space:]]*/, ""); sub(/[[:space:]]*$/, ""); print; exit }' "$XCCONFIG"
}

ENV_MARKETING_VERSION="${MARKETING_VERSION:-}"
ENV_BUILD_NUMBER="${BUILD_NUMBER:-}"
MARKETING_VERSION="$(xcconfig_setting MARKETING_VERSION)"
BUILD_NUMBER="$(xcconfig_setting CURRENT_PROJECT_VERSION)"
MARKETING_VERSION="${MARKETING_VERSION:-0.1.5}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
[ -f "$ROOT/version.env" ] && source "$ROOT/version.env"
[ -n "$ENV_MARKETING_VERSION" ] && MARKETING_VERSION="$ENV_MARKETING_VERSION"
[ -n "$ENV_BUILD_NUMBER" ] && BUILD_NUMBER="$ENV_BUILD_NUMBER"

ARCHIVE_PATH="${ARCHIVE_PATH:-$ROOT/build/Comusic-unsigned.xcarchive}"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-$ROOT/build/DerivedData}"
OUTPUT_IPA="${OUTPUT_IPA:-$ROOT/dist/Comusic-unsigned.ipa}"

mkdir -p "$(dirname "$OUTPUT_IPA")"
ABS_OUTPUT_IPA="$(cd "$(dirname "$OUTPUT_IPA")" && pwd)/$(basename "$OUTPUT_IPA")"

rm -rf "$ARCHIVE_PATH"
mkdir -p "$(dirname "$ARCHIVE_PATH")" "$DERIVED_DATA_PATH"

XCODEBUILD_CMD=(
  xcodebuild
  -workspace "$ROOT/ios/ComusicIOS.xcworkspace"
  -scheme "$SCHEME"
  -configuration "$CONF"
  -destination 'generic/platform=iOS'
  -archivePath "$ARCHIVE_PATH"
  -derivedDataPath "$DERIVED_DATA_PATH"
  CODE_SIGN_STYLE=Manual
  CODE_SIGN_IDENTITY=
  DEVELOPMENT_TEAM=
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGNING_ALLOWED=NO
  MARKETING_VERSION="$MARKETING_VERSION"
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
)

if [ -n "${COMUSIC_BUILD_BUNDLE_ID:-}" ]; then
  XCODEBUILD_CMD+=(COMUSIC_BUNDLE_IDENTIFIER="$COMUSIC_BUILD_BUNDLE_ID")
fi
if [ -n "${COMUSIC_BUILD_DISPLAY_NAME:-}" ]; then
  XCODEBUILD_CMD+=(INFOPLIST_KEY_CFBundleDisplayName="$COMUSIC_BUILD_DISPLAY_NAME")
fi

"${XCODEBUILD_CMD[@]}" archive

APP_BUNDLE="$ARCHIVE_PATH/Products/Applications/ComusicIOS.app"
if [ ! -d "$APP_BUNDLE" ]; then
  echo "ERROR: archive did not produce $APP_BUNDLE" >&2
  exit 1
fi

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/comusic-ipa-stage.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

mkdir -p "$STAGE_DIR/Payload"
cp -a "$APP_BUNDLE" "$STAGE_DIR/Payload/ComusicIOS.app"
rm -rf "$STAGE_DIR/Payload/ComusicIOS.app/_CodeSignature" "$STAGE_DIR/Payload/ComusicIOS.app/embedded.mobileprovision"
find "$STAGE_DIR/Payload" -name '.DS_Store' -delete

rm -f "$ABS_OUTPUT_IPA"
(cd "$STAGE_DIR" && zip -qry "$ABS_OUTPUT_IPA" Payload)

unzip -tq "$ABS_OUTPUT_IPA" >/dev/null
if ! unzip -l "$ABS_OUTPUT_IPA" | grep -q "Payload/ComusicIOS.app/Info.plist"; then
  echo "ERROR: Payload/ComusicIOS.app/Info.plist missing from $ABS_OUTPUT_IPA" >&2
  exit 1
fi

BUILT_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$STAGE_DIR/Payload/ComusicIOS.app/Info.plist")"
BUILT_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$STAGE_DIR/Payload/ComusicIOS.app/Info.plist")"
BUILT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$STAGE_DIR/Payload/ComusicIOS.app/Info.plist")"
echo "Built $ABS_OUTPUT_IPA ($CONF, $BUILT_ID, $BUILT_VER ($BUILT_BUILD))"
