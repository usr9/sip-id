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

MODEL=""
for candidate in yolo26m yolo11m yolo11s yolo11n; do
    if [ -d "$ROOT_DIR/Resources/$candidate.mlpackage" ]; then
        MODEL="$candidate"
        break
    fi
done

if [ -n "$MODEL" ]; then
    if xcrun --find coremlcompiler >/dev/null 2>&1; then
        echo "Compiling $MODEL.mlpackage -> $MODEL.mlmodelc..."
        xcrun coremlcompiler compile "$ROOT_DIR/Resources/$MODEL.mlpackage" "$RES_DIR" >/dev/null
    else
        echo "Embedding $MODEL.mlpackage (compiled on first launch)..."
        cp -R "$ROOT_DIR/Resources/$MODEL.mlpackage" "$RES_DIR/$MODEL.mlpackage"
    fi
else
    echo "Warning: no YOLO CoreML model in Resources/. Run scripts/export-yolo-coreml.py first."
fi

echo "Ad-hoc signing SipID.app..."
codesign --force --deep --sign - "$APP_DIR"

echo "Built $APP_DIR"
