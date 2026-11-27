#!/usr/bin/env bash
set -euo pipefail

# High-Speed, Zero-Redundancy QA & Parallel Release Gate for iPhone Studio
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

STAMP_FILE="$ROOT_DIR/.build/verified_tree.sha256"
mkdir -p "$ROOT_DIR/.build" "$ROOT_DIR/BuildProducts/macOS" "$ROOT_DIR/BuildProducts/iOS-Device"

compute_tree_hash() {
  find Sources Apps Tests Vendor/LanVidCore.xcframework Package.swift project.yml \
    -type f \( -name '*.swift' -o -name '*.yml' -o -name '*.plist' -o -name '*.h' -o -name '*.modulemap' -o -name '*.a' \) \
    | LC_ALL=C sort \
    | xargs shasum -a 256 \
    | shasum -a 256 \
    | awk '{print $1}'
}

MODE="${1:-all}"
CURRENT_HASH="$(compute_tree_hash)"

if [[ "$MODE" == "test" || "$MODE" == "all" ]]; then
  FILTER="${2:-}"
  if [[ -z "$FILTER" && -f "$STAMP_FILE" && "$(cat "$STAMP_FILE")" == "$CURRENT_HASH" ]]; then
    echo "[fast_gate] Tree SHA-256 ($CURRENT_HASH) already verified 100% green — skipping duplicate full swift test!"
  else
    if [[ -n "$FILTER" ]]; then
      echo "[fast_gate] Running targeted harsh tests (--filter $FILTER)..."
      perl -e 'alarm 120; exec @ARGV' swift test --filter "$FILTER"
    else
      echo "[fast_gate] Running full harsh test suite once for tree $CURRENT_HASH..."
      perl -e 'alarm 210; exec @ARGV' swift test --no-parallel
      echo "$CURRENT_HASH" > "$STAMP_FILE"
    fi
  fi
fi

if [[ "$MODE" == "release-parallel" || "$MODE" == "all" ]]; then
  echo "[fast_gate] Generating Xcode project..."
  /opt/homebrew/bin/xcodegen generate >/dev/null

  echo "[fast_gate] Building macOS Release & iOS arm64 Release IN PARALLEL..."
  xcodebuild -project iPhoneStudio.xcodeproj \
    -scheme iPhoneStudio \
    -configuration Release \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath BuildDerivedMac \
    -allowProvisioningUpdates \
    -quiet build &
  PID_MAC=$!

  xcodebuild -project iPhoneStudio.xcodeproj \
    -scheme iPhoneStudioCamera \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -derivedDataPath BuildDerivedIOS \
    -allowProvisioningUpdates \
    -quiet build &
  PID_IOS=$!

  wait "$PID_MAC"
  wait "$PID_IOS"

  rm -rf "BuildProducts/macOS/iPhone Studio.app" "BuildProducts/iOS-Device/iPhone Studio Camera.app"
  ditto "BuildDerivedMac/Build/Products/Release/iPhone Studio.app" "BuildProducts/macOS/iPhone Studio.app"
  ditto "BuildDerivedIOS/Build/Products/Release-iphoneos/iPhone Studio Camera.app" "BuildProducts/iOS-Device/iPhone Studio Camera.app"

  codesign --verify --deep --strict "BuildProducts/macOS/iPhone Studio.app"
  codesign --verify --deep --strict "BuildProducts/iOS-Device/iPhone Studio Camera.app"
  echo "[fast_gate] Parallel Release builds & code signatures verified!"
fi
