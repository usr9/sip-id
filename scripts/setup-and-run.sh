#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

if [ ! -d "$ROOT_DIR/Resources/yolo11m.mlpackage" ]; then
    echo "Exporting CoreML YOLO11n model (one-time setup)..."
    if command -v uv >/dev/null 2>&1; then
        if [ ! -d "$ROOT_DIR/.venv" ]; then
            uv venv --python 3.12 "$ROOT_DIR/.venv"
        fi
        uv pip install --python "$ROOT_DIR/.venv/bin/python" "ultralytics" "coremltools" "numpy<=2.3.5"
        "$ROOT_DIR/.venv/bin/python" "$ROOT_DIR/scripts/export-yolo-coreml.py"
    else
        python3 -m venv "$ROOT_DIR/.venv"
        "$ROOT_DIR/.venv/bin/pip" install --upgrade pip ultralytics coremltools "numpy<=2.3.5"
        "$ROOT_DIR/.venv/bin/python" "$ROOT_DIR/scripts/export-yolo-coreml.py"
    fi
fi

"$ROOT_DIR/scripts/build-app.sh"
echo "Launching SipID..."
open "$ROOT_DIR/build/SipID.app"
