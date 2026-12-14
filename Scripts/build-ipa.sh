#!/usr/bin/env bash
# Package the GoCo iPhone app and its embedded Apple Watch app.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

case "${1:-Release}" in
  release|Release|GoCoRelease) CONF=Release ;;
  debug|Debug|GoCoDebug) CONF=Debug ;;
  *) echo "usage: $0 [Release|Debug]" >&2; exit 2 ;;
esac

XCCONFIG="$ROOT/Sources/iOS&iPadOS/Config/Shared.xcconfig"
setting() {
  awk -v key="$1" '$1 == key && $2 == "=" { print $3; exit }' "$XCCONFIG"
}
MARKETING_VERSION="${MARKETING_VERSION:-$(setting MARKETING_VERSION)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD)}"
ARCHIVE_PATH="${ARCHIVE_PATH:-$ROOT/build/GoCo-unsigned.xcarchive}"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-$ROOT/build/DerivedData}"
OUTPUT_IPA="${OUTPUT_IPA:-$ROOT/dist/GoCo-unsigned.ipa}"

mkdir -p "$(dirname "$ARCHIVE_PATH")" "$(dirname "$OUTPUT_IPA")"
ABS_OUTPUT_IPA="$(cd "$(dirname "$OUTPUT_IPA")" && pwd)/$(basename "$OUTPUT_IPA")"

xcodebuild archive \
  -workspace "$ROOT/ios/GoCo.xcworkspace" \
  -scheme GoCo -configuration "$CONF" \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" -derivedDataPath "$DERIVED_DATA_PATH" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY= DEVELOPMENT_TEAM= \
  CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  GOCO_SIGNING_PROFILE="${GOCO_SIGNING_PROFILE:-Local}" \
  MARKETING_VERSION="$MARKETING_VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER"

APP_BUNDLE="$ARCHIVE_PATH/Products/Applications/GoCo.app"
"$SCRIPT_DIR/verify-product-identity.sh" "$APP_BUNDLE" "${GOCO_SIGNING_PROFILE:-Local}"

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/goco-ipa.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
mkdir -p "$STAGE_DIR/Payload"
ditto --norsrc "$APP_BUNDLE" "$STAGE_DIR/Payload/GoCo.app"
(cd "$STAGE_DIR" && zip -qry "$STAGE_DIR/GoCo.ipa" Payload)
unzip -tq "$STAGE_DIR/GoCo.ipa" >/dev/null
mv -f "$STAGE_DIR/GoCo.ipa" "$ABS_OUTPUT_IPA"
printf 'GoCo %s (%s): %s\n' "$MARKETING_VERSION" "$BUILD_NUMBER" "$ABS_OUTPUT_IPA"
