#!/usr/bin/env bash
# Archive GoCo (iPhone app with the embedded Apple Watch app and both widget
# extensions), export a TestFlight-ready IPA and optionally upload it to
# App Store Connect.
#
# Required:
#   GOCO_DEVELOPMENT_TEAM   Apple Developer team ID used for signing.
#
# Signing (pick one):
#   SIGNING_STYLE=automatic (default)
#       Xcode resolves certificates and provisioning profiles. Needs either an
#       App Store Connect account in Xcode's Accounts settings, or
#       ASC_KEY_PATH + ASC_KEY_ID + ASC_KEY_ISSUER_ID.
#   SIGNING_STYLE=manual
#       The archive is unsigned and re-signed at export time with the four
#       profiles below. All of them must carry the entitlements this build
#       asks for (App Group, Keychain, and — for GOCO_SIGNING_PROFILE=Cloud —
#       iCloud, KVS and Push).
#
# Optional:
#   GOCO_SIGNING_PROFILE=Cloud|Local   Default Cloud (iCloud, Push, App Group,
#                                       Keychain). Local drops iCloud and Push.
#   MARKETING_VERSION / BUILD_NUMBER   Default: Shared.xcconfig and
#                                       `git rev-list --count HEAD`. The build
#                                       number must be higher than every build
#                                       already uploaded for this version.
#   UPLOAD=1                           Upload the exported IPA with altool.
#   ASC_KEY_PATH / ASC_KEY_ID / ASC_KEY_ISSUER_ID
#                                       App Store Connect API key used for
#                                       uploading (and for automatic signing
#                                       when Xcode has no account).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

XCCONFIG="$ROOT/Sources/iOS/Config/Shared.xcconfig"
setting() {
  awk -v key="$1" '$1 == key && $2 == "=" { print $3; exit }' "$XCCONFIG"
}

PROFILE="${GOCO_SIGNING_PROFILE:-Cloud}"
case "$PROFILE" in
  Local|Cloud) ;;
  *) echo "GOCO_SIGNING_PROFILE must be Local or Cloud (got $PROFILE)" >&2; exit 2 ;;
esac

SIGNING_STYLE="${SIGNING_STYLE:-automatic}"
case "$SIGNING_STYLE" in
  automatic|manual) ;;
  *) echo "SIGNING_STYLE must be automatic or manual (got $SIGNING_STYLE)" >&2; exit 2 ;;
esac

TEAM="${GOCO_DEVELOPMENT_TEAM:-}"
if [[ -z "$TEAM" ]]; then
  echo "ERROR: set GOCO_DEVELOPMENT_TEAM to the Apple Developer team ID." >&2
  exit 2
fi

MARKETING_VERSION="${MARKETING_VERSION:-$(setting MARKETING_VERSION)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD)}"
ARCHIVE_PATH="${ARCHIVE_PATH:-$ROOT/build/GoCo-testflight.xcarchive}"
EXPORT_DIR="${EXPORT_DIR:-$ROOT/dist/testflight}"
UPLOAD="${UPLOAD:-0}"

AUTH_ARGS=()
if [[ -n "${ASC_KEY_PATH:-}" ]]; then
  : "${ASC_KEY_ID:?ASC_KEY_ID is required with ASC_KEY_PATH}"
  : "${ASC_KEY_ISSUER_ID:?ASC_KEY_ISSUER_ID is required with ASC_KEY_PATH}"
  AUTH_ARGS=(
    -authenticationKeyPath "$ASC_KEY_PATH"
    -authenticationKeyID "$ASC_KEY_ID"
    -authenticationKeyIssuerID "$ASC_KEY_ISSUER_ID"
  )
fi

# `set -u` treats an empty array as unset on macOS's bash 3.2.
auth_args() {
  if [[ ${#AUTH_ARGS[@]} -gt 0 ]]; then
    printf '%s\n' "${AUTH_ARGS[@]}"
  fi
}

ARCHIVE_ARGS=()
while IFS= read -r arg; do ARCHIVE_ARGS+=("$arg"); done < <(auth_args)

ARCHIVE_ARGS+=(
  -workspace "$ROOT/ios/GoCo.xcworkspace"
  -scheme GoCo -configuration Release
  -destination 'generic/platform=iOS'
  -archivePath "$ARCHIVE_PATH"
  -derivedDataPath "$ROOT/build/DerivedData-testflight"
  MARKETING_VERSION="$MARKETING_VERSION"
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
  GOCO_SIGNING_PROFILE="$PROFILE"
)

if [[ "$SIGNING_STYLE" == automatic ]]; then
  ARCHIVE_ARGS+=(
    CODE_SIGN_STYLE=Automatic
    DEVELOPMENT_TEAM="$TEAM"
    -allowProvisioningUpdates
  )
else
  ARCHIVE_ARGS+=(
    CODE_SIGN_STYLE=Manual
    CODE_SIGN_IDENTITY=
    DEVELOPMENT_TEAM="$TEAM"
    CODE_SIGNING_REQUIRED=NO
    CODE_SIGNING_ALLOWED=NO
  )
fi

mkdir -p "$(dirname "$ARCHIVE_PATH")" "$EXPORT_DIR"
xcodebuild archive "${ARCHIVE_ARGS[@]}"

APP_BUNDLE="$ARCHIVE_PATH/Products/Applications/GoCo.app"
REQUIRE_FEEDBACK_SIGNING_SECRET=1 "$SCRIPT_DIR/verify-product-identity.sh" "$APP_BUNDLE" "$PROFILE"

EXPORT_OPTIONS="${EXPORT_OPTIONS:-$ROOT/build/GoCo-export-options.plist}"
mkdir -p "$(dirname "$EXPORT_OPTIONS")"

if [[ "$SIGNING_STYLE" == manual ]]; then
  : "${PROFILE_IOS:?manual signing needs PROFILE_IOS (com.iodevo.goco)}"
  : "${PROFILE_WATCH:?manual signing needs PROFILE_WATCH (com.iodevo.goco.watchkitapp)}"
  : "${PROFILE_IOS_WIDGETS:?manual signing needs PROFILE_IOS_WIDGETS (com.iodevo.goco.widgets)}"
  : "${PROFILE_WATCH_WIDGETS:?manual signing needs PROFILE_WATCH_WIDGETS (com.iodevo.goco.watchkitapp.widgets)}"
fi

EXPORT_OPTIONS="$EXPORT_OPTIONS" \
TEAM="$TEAM" \
SIGNING_STYLE="$SIGNING_STYLE" \
PROFILE="$PROFILE" \
PROFILE_IOS="${PROFILE_IOS:-}" \
PROFILE_WATCH="${PROFILE_WATCH:-}" \
PROFILE_IOS_WIDGETS="${PROFILE_IOS_WIDGETS:-}" \
PROFILE_WATCH_WIDGETS="${PROFILE_WATCH_WIDGETS:-}" \
python3 - <<'PY'
import os
import pathlib
import plistlib

options = {
    "method": "app-store-connect",
    "destination": "export",
    "teamID": os.environ["TEAM"],
    "signingStyle": os.environ["SIGNING_STYLE"],
    # Keep the build number this script asked for; Xcode must not silently
    # renumber the upload.
    "manageAppVersionAndBuildNumber": False,
    "uploadSymbols": True,
}
if os.environ["PROFILE"] == "Cloud":
    options["iCloudContainerEnvironment"] = "Production"
if os.environ["SIGNING_STYLE"] == "manual":
    options["signingCertificate"] = "Apple Distribution"
    options["provisioningProfiles"] = {
        "com.iodevo.goco": os.environ["PROFILE_IOS"],
        "com.iodevo.goco.watchkitapp": os.environ["PROFILE_WATCH"],
        "com.iodevo.goco.widgets": os.environ["PROFILE_IOS_WIDGETS"],
        "com.iodevo.goco.watchkitapp.widgets": os.environ["PROFILE_WATCH_WIDGETS"],
    }

pathlib.Path(os.environ["EXPORT_OPTIONS"]).write_bytes(plistlib.dumps(options))
PY

EXPORT_ARGS=(
  -exportArchive
  -archivePath "$ARCHIVE_PATH"
  -exportPath "$EXPORT_DIR"
  -exportOptionsPlist "$EXPORT_OPTIONS"
)
if [[ "$SIGNING_STYLE" == automatic ]]; then
  EXPORT_ARGS+=(-allowProvisioningUpdates)
fi
while IFS= read -r arg; do EXPORT_ARGS+=("$arg"); done < <(auth_args)

xcodebuild "${EXPORT_ARGS[@]}"

IPA="$(find "$EXPORT_DIR" -maxdepth 1 -name '*.ipa' -print -quit)"
if [[ -z "$IPA" ]]; then
  echo "ERROR: export produced no IPA in $EXPORT_DIR" >&2
  exit 1
fi
printf 'GoCo %s (%s) %s profile: %s\n' "$MARKETING_VERSION" "$BUILD_NUMBER" "$PROFILE" "$IPA"

if [[ "$UPLOAD" == 1 ]]; then
  if [[ -z "${ASC_KEY_ID:-}" || -z "${ASC_KEY_ISSUER_ID:-}" ]]; then
    echo "ERROR: UPLOAD=1 needs ASC_KEY_ID and ASC_KEY_ISSUER_ID." >&2
    exit 2
  fi
  UPLOAD_ARGS=(--upload-app --type ios -f "$IPA" --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_KEY_ISSUER_ID")
  if [[ -n "${ASC_KEY_PATH:-}" ]]; then
    if [[ ! -f "$ASC_KEY_PATH" ]]; then
      echo "ERROR: ASC_KEY_PATH does not exist: $ASC_KEY_PATH" >&2
      exit 2
    fi
    # Stage AuthKey_<id>.p8 in a private temp dir so both current and legacy
    # altool locate it via API_PRIVATE_KEYS_DIR without clobbering EXIT traps.
    KEY_DIR="$(mktemp -d)"
    PREV_EXIT_TRAP="$(trap -p EXIT || true)"
    PREV_EXIT_CMD=""
    if [[ -n "$PREV_EXIT_TRAP" ]]; then
      PREV_EXIT_SPEC="${PREV_EXIT_TRAP#trap -- }"
      PREV_EXIT_SPEC="${PREV_EXIT_SPEC% EXIT}"
      eval "PREV_EXIT_CMD=$PREV_EXIT_SPEC"
    fi
    cleanup_asc_key_dir() {
      local rc=$?
      if [[ -n "${KEY_DIR:-}" ]]; then
        rm -rf "$KEY_DIR"
        KEY_DIR=""
      fi
      if [[ -n "$PREV_EXIT_CMD" ]]; then
        eval "$PREV_EXIT_CMD"
      fi
      return "$rc"
    }
    trap cleanup_asc_key_dir EXIT
    cp "$ASC_KEY_PATH" "$KEY_DIR/AuthKey_${ASC_KEY_ID}.p8"
    chmod 600 "$KEY_DIR/AuthKey_${ASC_KEY_ID}.p8"
    API_PRIVATE_KEYS_DIR="$KEY_DIR" xcrun altool "${UPLOAD_ARGS[@]}"
  else
    xcrun altool "${UPLOAD_ARGS[@]}"
  fi
  printf 'Uploaded %s to App Store Connect (processing continues server-side).\n' "$IPA"
fi
