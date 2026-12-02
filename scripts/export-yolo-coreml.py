#!/usr/bin/env python3
"""Export Ultralytics YOLO11n to CoreML (.mlpackage) with embedded NMS for Apple Vision."""
from pathlib import Path
import shutil
import sys

def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    out_dir = repo_root / "Resources"
    out_dir.mkdir(parents=True, exist_ok=True)
    target = out_dir / "yolo11m.mlpackage"

    if target.exists():
        print(f"CoreML model already exists at {target}")
        return 0

    from ultralytics import YOLO

    work_dir = repo_root / "build" / "yolo-export"
    work_dir.mkdir(parents=True, exist_ok=True)
    model_path = work_dir / "yolo11m.pt"

    print("Loading yolo11m.pt and exporting CoreML with NMS...")
    model = YOLO(str(model_path))
    exported = Path(model.export(format="coreml", nms=True, imgsz=640))

    if target.exists():
        shutil.rmtree(target)
    shutil.move(str(exported), str(target))
    print(f"Saved CoreML package to {target}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
