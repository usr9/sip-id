#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "Building SipID (release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/SipID"
APP_DIR="$ROOT_DIR/build/SipID.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/SipID"
chmod +x "$MACOS_DIR/SipID"
cp "$ROOT_DIR/Config/Info.plist" "$CONTENTS/Info.plist"

if [ -d "$ROOT_DIR/Resources/yolo11n.mlpackage" ]; then
    if xcrun --find coremlcompiler >/dev/null 2>&1; then
        echo "Compiling yolo11n.mlpackage -> yolo11n.mlmodelc..."
        xcrun coremlcompiler compile "$ROOT_DIR/Resources/yolo11n.mlpackage" "$RES_DIR"
    else
        echo "Embedding yolo11n.mlpackage (compiled & cached on-device at first launch)..."
        cp -R "$ROOT_DIR/Resources/yolo11n.mlpackage" "$RES_DIR/yolo11n.mlpackage"
    fi
else
    echo "Warning: Resources/yolo11n.mlpackage not found; SipID will use Apple Vision hand fallback until exported."
fi

echo "Ad-hoc signing SipID.app..."
codesign --force --deep --sign - "$APP_DIR"

echo "Built $APP_DIR"
