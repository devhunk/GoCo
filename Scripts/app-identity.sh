#!/bin/bash
# Read the literal shared settings without evaluating configuration as shell code.
GOCO_IDENTITY_CONFIG="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/Config/AppIdentity.xcconfig"
goco_setting() {
  awk -v key="$1" '$1 == key && $2 == "=" { sub(/^[^=]*=[[:space:]]*/, ""); sub(/[[:space:]]*$/, ""); print; exit }' "$GOCO_IDENTITY_CONFIG"
}
APP_NAME="$(goco_setting GOCO_APP_NAME)"
BUNDLE_ID="$(goco_setting GOCO_BUNDLE_IDENTIFIER)"
DEV_BUNDLE_ID="$BUNDLE_ID.dev"
REPO="$(goco_setting GOCO_REPOSITORY)"
DEVELOPER_NAME="$(goco_setting GOCO_DEVELOPER_NAME)"
