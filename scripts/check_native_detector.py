#!/usr/bin/env python3
"""Compare exported Core ML detector predictions with the upstream PyTorch detector."""
from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from copisteria.detect import Detector  # noqa: E402
from copisteria.paths import detector as default_detector  # noqa: E402


BOX_TOLERANCE = 0.05
SCORE_TOLERANCE = 0.001
ATTRIBUTE_TOLERANCE = 0.003


def args_parser() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("page", type=Path, help="page image to compare")
    parser.add_argument("--models", type=Path, default=ROOT / "out" / "coreml",
                        help="directory containing DetectorBackbone.mlpackage and DetectorVerifier.mlpackage")
    parser.add_argument("--checkpoint", type=Path, default=None,
                        help="PyTorch detector checkpoint (default: COPISTERIA_DETECTOR/default detector)")
    parser.add_argument("--native", type=Path, default=Path("/private/tmp/sh-omr-swift-build/debug/copisteria-smoke"),
                        help="built copisteria-smoke executable")
    parser.add_argument("--out", type=Path, default=None, help="write comparison report JSON here (default: stdout)")
    parser.add_argument("--size", type=int, default=1024, help="long-side resize passed to Detector.prepare")
    return parser.parse_args()


def padded_input(detector: Detector, arr: np.ndarray):
    torch = detector.torch
    h, w = arr.shape
    height, width = math.ceil(h / 32) * 32, math.ceil(w / 32) * 32
    tensor = torch.ones(1, 1, height, width, dtype=torch.float32, device="cpu")
    tensor[0, 0, :h, :w] = torch.from_numpy(np.ascontiguousarray(arr))
    return tensor, height, width


def max_abs(a, b) -> float:
    if not len(a):
        return 0.0
    return float(np.max(np.abs(np.asarray(a, dtype=np.float64) - np.asarray(b, dtype=np.float64))))


def checkpoint_for_models(models: Path, explicit: Path | None) -> Path:
    if explicit is not None:
        return explicit
    manifest_path = models / "manifest.json"
    if manifest_path.is_file():
        expected = json.loads(manifest_path.read_text()).get("checkpoints", {}).get("detector_sha256")
        if expected:
            candidates = sorted((ROOT / "models" / "small").glob("*.pt"))
            for path in candidates:
                digest = hashlib.sha256(path.read_bytes()).hexdigest()
                if digest == expected:
                    return path
            raise FileNotFoundError(
                f"no local detector checkpoint matches {manifest_path} SHA-256 {expected}; pass --checkpoint explicitly"
            )
    return default_detector()[0]


def match_detections(reference: list[dict], actual: list[dict]) -> tuple[list[dict], list[str]]:
    """Greedy one-to-one same-class assignment, prioritizing smallest max box error."""
    errors: list[str] = []
    if len(reference) != len(actual):
        errors.append(f"detection counts differ: python={len(reference)} native={len(actual)}")
    edges = []
    for ri, ref in enumerate(reference):
        for ai, got in enumerate(actual):
            if ref["classIndex"] != got["classIndex"]:
                continue
            box_error = max_abs(ref["box"], got["box"])
            score_error = abs(float(ref["score"]) - float(got["score"]))
            attr_error = max_abs(ref["attributes"], got["attributes"])
            edges.append((box_error, score_error, attr_error, ri, ai))
    used_ref: set[int] = set()
    used_actual: set[int] = set()
    matches: list[dict] = []
    for box_error, score_error, attr_error, ri, ai in sorted(edges):
        if ri in used_ref or ai in used_actual:
            continue
        used_ref.add(ri)
        used_actual.add(ai)
        matches.append({
            "referenceIndex": ri,
            "nativeIndex": ai,
            "classIndex": reference[ri]["classIndex"],
            "maxAbsBoxError": box_error,
            "absScoreError": score_error,
            "maxAbsAttributeLogitError": attr_error,
        })
    if len(matches) != len(reference) or len(matches) != len(actual):
        errors.append(f"same-class one-to-one matches={len(matches)} for counts python={len(reference)} native={len(actual)}")
    for i, match in enumerate(matches):
        if match["maxAbsBoxError"] >= BOX_TOLERANCE:
            errors.append(f"match {i} box error {match['maxAbsBoxError']:.6g} >= {BOX_TOLERANCE}")
        if match["absScoreError"] >= SCORE_TOLERANCE:
            errors.append(f"match {i} score error {match['absScoreError']:.6g} >= {SCORE_TOLERANCE}")
        if match["maxAbsAttributeLogitError"] >= ATTRIBUTE_TOLERANCE:
            errors.append(f"match {i} attribute-logit error {match['maxAbsAttributeLogitError']:.6g} >= {ATTRIBUTE_TOLERANCE}")
    return matches, errors


def main() -> int:
    args = args_parser()
    if args.size < 32 or args.size % 32:
        raise SystemExit("--size must be a positive multiple of 32 (at least 32)")
    if not args.page.is_file():
        raise SystemExit(f"page not found: {args.page}")
    if not args.native.is_file():
        raise SystemExit(f"native executable not found: {args.native}")
    if not args.models.is_dir():
        raise SystemExit(f"Core ML model directory not found: {args.models}")

    weights = checkpoint_for_models(args.models, args.checkpoint)
    detector = Detector(weights, device="cpu")
    with Image.open(args.page) as page:
        arr, scale = Detector.prepare(page, args.size)
    tensor, height, width = padded_input(detector, arr)

    with detector.torch.no_grad():
        output = detector.model(tensor)
        decoded = detector.M.decode(detector.model, output, thresh=0.05)[0]
    reference = [{
        "classIndex": int(cls),
        "score": float(score),
        "box": [float(v) for v in box],
        "attributes": [float(v) for v in attrs],
    } for cls, score, box, attrs in zip(
        decoded["cls"].cpu().tolist(), decoded["scores"].cpu().tolist(),
        decoded["boxes"].cpu().tolist(), decoded["attrs"].float().cpu().tolist(),
    )]

    with tempfile.TemporaryDirectory(prefix="copisteria-native-parity-") as tmp:
        raw_image = Path(tmp) / "page.f32"
        native_json = Path(tmp) / "native.json"
        np.asarray(arr, dtype="<f4", order="C").tofile(raw_image)
        command = [str(args.native), str(args.models), str(arr.shape[1]), str(arr.shape[0]), str(raw_image), str(native_json)]
        completed = subprocess.run(command, check=False, capture_output=True, text=True)
        if completed.returncode:
            raise RuntimeError(f"native command failed ({completed.returncode}):\n{completed.stderr}\n{completed.stdout}")
        actual = json.loads(native_json.read_text())

    matches, errors = match_detections(reference, actual)
    report = {
        "passed": not errors,
        "page": str(args.page),
        "checkpoint": str(weights),
        "models": str(args.models),
        "size": args.size,
        "resizedShapeHW": list(arr.shape),
        "paddedShapeHW": [height, width],
        "resizeScale": scale,
        "thresholds": {"boxPixels": BOX_TOLERANCE, "score": SCORE_TOLERANCE, "attributeLogits": ATTRIBUTE_TOLERANCE},
        "pythonDetectionCount": len(reference),
        "nativeDetectionCount": len(actual),
        "matchCount": len(matches),
        "maxErrors": {
            "boxPixels": max((m["maxAbsBoxError"] for m in matches), default=0.0),
            "score": max((m["absScoreError"] for m in matches), default=0.0),
            "attributeLogits": max((m["maxAbsAttributeLogitError"] for m in matches), default=0.0),
        },
        "errors": errors,
        "matches": matches,
        "nativeStderr": completed.stderr.strip(),
    }
    rendered = json.dumps(report, indent=2, sort_keys=True)
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(rendered + "\n")
    else:
        print(rendered)
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"native detector parity check failed: {exc}", file=sys.stderr)
        raise SystemExit(2)
