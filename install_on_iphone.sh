#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEVICE_UDID="${1:-00008110-000C18E82EEB801E}"
BUNDLE_ID="com.pashamac.iphonestudio.camera"
APP_BUNDLE="${SCRIPT_DIR}/BuildProducts/iOS-Device/iPhone Studio Camera.app"

if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "Error: Signed iOS app bundle not found at: ${APP_BUNDLE}" >&2
    exit 1
fi

echo "==> Verifying code signature of ${APP_BUNDLE}..."
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "==> Checking CoreDevice status for ${DEVICE_UDID}..."
xcrun devicectl list devices

echo "==> Installing 'iPhone Studio Camera.app' onto device ${DEVICE_UDID}..."
xcrun devicectl device install app \
    --device "${DEVICE_UDID}" \
    "${APP_BUNDLE}"

echo "==> Launching '${BUNDLE_ID}' on device ${DEVICE_UDID}..."
xcrun devicectl device process launch \
    --device "${DEVICE_UDID}" \
    --terminate-existing \
    "${BUNDLE_ID}"

echo "==> Done! 'iPhone Studio Camera' is installed and running on ${DEVICE_UDID}."
