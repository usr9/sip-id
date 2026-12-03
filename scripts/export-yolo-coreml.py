#!/usr/bin/env python3
"""Export Ultralytics YOLO26m to CoreML (.mlpackage) with embedded NMS for Apple Vision.

YOLO26m found a drinking vessel in more test photos than YOLO11m (30/45 vs 27/45) with
higher confidence on clear glasses, and runs about 2x faster.
"""
from pathlib import Path
import shutil
import sys

MODEL = "yolo26m"


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    out_dir = repo_root / "Resources"
    out_dir.mkdir(parents=True, exist_ok=True)
    target = out_dir / f"{MODEL}.mlpackage"

    if target.exists():
        print(f"CoreML model already exists at {target}")
        return 0

    from ultralytics import YOLO

    work_dir = repo_root / "build" / "yolo-export"
    work_dir.mkdir(parents=True, exist_ok=True)

    print(f"Exporting {MODEL} to CoreML with NMS...")
    model = YOLO(str(work_dir / f"{MODEL}.pt"))
    exported = Path(model.export(format="coreml", nms=True, imgsz=640))

    shutil.move(str(exported), str(target))
    print(f"Saved CoreML package to {target}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
