#!/usr/bin/env bash
# Check compiled Info.plists and packaged companions.
set -euo pipefail

APP="${1:?usage: verify-product-identity.sh <GoCo.app> [Local|Cloud]}"
case "${2:-Local}" in
  Local) CLOUD_ENABLED=NO ;;
  Cloud) CLOUD_ENABLED=YES ;;
  *) echo 'Expected Local or Cloud' >&2; exit 2 ;;
esac
WATCH="$APP/Watch/GoCoWatch.app"
IOS_WIDGET="$APP/PlugIns/GoCoWidgets.appex"
WATCH_WIDGET="$WATCH/PlugIns/GoCoWatchWidgets.appex"

expect() {
  local plist="$1/Info.plist" key="$2" expected="$3" value
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null || true)"
  if [[ "$value" != "$expected" ]]; then
    printf 'Mismatch in %s for %s (expected %s, got %s)\n' "$plist" "$key" "$expected" "${value:-(missing)}" >&2
    exit 1
  fi
}

expect "$APP" CFBundleIdentifier com.iodevo.goco
expect "$WATCH" CFBundleIdentifier com.iodevo.goco.watchkitapp
expect "$IOS_WIDGET" CFBundleIdentifier com.iodevo.goco.widgets
expect "$WATCH_WIDGET" CFBundleIdentifier com.iodevo.goco.watchkitapp.widgets
for bundle in "$APP" "$WATCH" "$IOS_WIDGET" "$WATCH_WIDGET"; do
  expect "$bundle" CFBundleDisplayName GoCo
  expect "$bundle" GoCoAppGroup group.com.iodevo.goco
  expect "$bundle" GoCoWatchWidgetKindPrefix com.iodevo.goco.watch
  expect "$bundle" GoCoWatchURLScheme gocowatch
done
EXPECTED_FEEDBACK_ENDPOINT="${EXPECTED_FEEDBACK_ENDPOINT:-https://feedback.goco.iodevo.com/v1/feedback}"
for bundle in "$APP" "$WATCH"; do
  expect "$bundle" GoCoCloudContainerIdentifier iCloud.com.iodevo.goco
  expect "$bundle" GoCoCloudSyncEnabled "$CLOUD_ENABLED"
  expect "$bundle" GoCoWatchBackgroundSessionIdentifier com.iodevo.goco.watch.offline.downloads
  expect "$bundle" GoCoFeedbackEndpoint "$EXPECTED_FEEDBACK_ENDPOINT"
  raw_secret="$(/usr/libexec/PlistBuddy -c "Print :GoCoFeedbackSigningSecret" "$bundle/Info.plist" 2>/dev/null || true)"
  if [[ "$raw_secret" == *'$('* ]]; then
    printf 'Unexpanded GoCoFeedbackSigningSecret in %s/Info.plist\n' "$bundle" >&2
    exit 1
  fi
  if [[ "${REQUIRE_FEEDBACK_SIGNING_SECRET:-0}" == "1" ]]; then
    secret="$(printf '%s' "$raw_secret" | tr -d '\r\n' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    if [[ -z "$secret" ]]; then
      printf 'Missing GoCoFeedbackSigningSecret in %s/Info.plist\n' "$bundle" >&2
      exit 1
    fi
  fi
done
expect "$APP" UIDeviceFamily:0 1
if /usr/libexec/PlistBuddy -c "Print :UIDeviceFamily:1" "$APP/Info.plist" >/dev/null 2>&1; then
  printf 'Unexpected extra UIDeviceFamily entry in %s/Info.plist (expected iPhone-only)\n' "$APP" >&2
  exit 1
fi
expect "$WATCH" CFBundleURLTypes:0:CFBundleURLSchemes:0 gocowatch
expect "$WATCH" WKCompanionAppBundleIdentifier com.iodevo.goco
expect "$WATCH" WKRunsIndependentlyOfCompanionApp true
printf 'Verified GoCo, embedded Apple Watch app and both widget extensions (%s)\n' "${2:-Local}"
