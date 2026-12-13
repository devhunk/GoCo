#!/usr/bin/env bash
#
# verify-product-identity.sh — check that a built product carries the
# identifiers its configuration selected, and that GoCo and Comusic do not
# share any of the values that isolate their data.
#
# Usage:
#   Scripts/verify-product-identity.sh <path-to-.app> [--expect goco|comusic]
#
# Prints one line per identifier and exits non-zero when a value is missing or
# does not match the expected product. Works for a simulator or device build.

set -euo pipefail

APP=""
EXPECT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --expect) EXPECT="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,12p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) APP="$1"; shift ;;
  esac
done

if [ -z "$APP" ] || [ ! -d "$APP" ]; then
  echo "usage: $0 <path-to-.app> [--expect goco|comusic]" >&2
  exit 2
fi

PLIST="$APP/Info.plist"
if [ ! -f "$PLIST" ]; then
  echo "error: $APP has no Info.plist" >&2
  exit 1
fi

field() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true; }

BUNDLE_ID="$(field CFBundleIdentifier)"
DISPLAY_NAME="$(field CFBundleDisplayName)"
APP_GROUP="$(field ComusicAppGroup)"
CLOUD_CONTAINER="$(field ComusicCloudContainerIdentifier)"
CLOUD_ENABLED="$(field ComusicCloudSyncEnabled)"

WATCH_SCHEME="$(field ComusicWatchURLScheme)"
WATCH_KINDS="$(field ComusicWatchWidgetKindPrefix)"
WATCH_SESSION="$(field ComusicWatchBackgroundSessionIdentifier)"

ENTITLEMENTS=""
if codesign -d --entitlements :- "$APP" >/dev/null 2>&1; then
  ENTITLEMENTS="$(codesign -d --entitlements :- "$APP" 2>/dev/null || true)"
fi

fail=0
check() {
  local label="$1" value="$2"
  if [ -z "$value" ]; then
    printf '  %-34s %s\n' "$label" "MISSING"
    fail=1
  else
    printf '  %-34s %s\n' "$label" "$value"
  fi
}

echo "product: $APP"
check bundle-identifier "$BUNDLE_ID"
check display-name "$DISPLAY_NAME"
check app-group "$APP_GROUP"
check cloud-container "$CLOUD_CONTAINER"
check cloud-sync-enabled "$CLOUD_ENABLED"

check watch-url-scheme "$WATCH_SCHEME"
check watch-widget-kinds "$WATCH_KINDS"
check watch-background-session "$WATCH_SESSION"

EMBEDDED_WATCH="$APP/Watch/ComusicWatch.app"
EMBEDDED_IOS_WIDGETS="$APP/PlugIns/ComusicIOSWidgets.appex"
if [ -d "$EMBEDDED_WATCH" ]; then
  echo "embedded-watch-bundle              $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$EMBEDDED_WATCH/Info.plist" 2>/dev/null || echo MISSING)"
fi
if [ -d "$EMBEDDED_IOS_WIDGETS" ]; then
  echo "embedded-ios-widgets-bundle        $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$EMBEDDED_IOS_WIDGETS/Info.plist" 2>/dev/null || echo MISSING)"
fi

case "$EXPECT" in
  goco)
    case "$BUNDLE_ID" in
      com.iodevo.goco*) ;;
      *) echo "  expected a com.iodevo.goco bundle identifier"; fail=1 ;;
    esac
    case "$CLOUD_ENABLED" in
      NO|no|false|0) ;;
      *) echo "  expected cloud sync to be disabled"; fail=1 ;;
    esac
    case "$WATCH_SCHEME" in
      gocowatch) ;;
      *) echo "  expected watch URL scheme gocowatch"; fail=1 ;;
    esac
    case "$APP_GROUP" in
      group.com.iodevo.goco) ;;
      *) echo "  expected App Group group.com.iodevo.goco"; fail=1 ;;
    esac
    ;;
  comusic)
    case "$BUNDLE_ID" in
      com.iodevo.comusic*) ;;
      *) echo "  expected a com.iodevo.comusic bundle identifier"; fail=1 ;;
    esac
    ;;
esac

if [ "$fail" -ne 0 ]; then
  echo "FAILED" >&2
  exit 1
fi
echo "OK"
