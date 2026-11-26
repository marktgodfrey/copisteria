#!/usr/bin/env python3
"""Benchmark warmed CoreML reader latency and reference disagreement by compute policy.

Each policy runs in an isolated process. Models stay loaded across pages; image
decoding, model loading, output serialization and scoring are outside the timer.
The timed path mirrors coreml_runtime.run through MusicXML generation, including
adaptive detector sizing, CPU ROI sampling, layout and revised evidence reads.
"""
from __future__ import annotations

import argparse
import gc
import hashlib
import importlib.metadata
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess
import sys
import time
import traceback

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
POLICIES = ("CPU_ONLY", "CPU_AND_GPU", "ALL")


def sha(path):
    h = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def save(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2) + "\n")


def compare_detections(reference, prediction, scale=1.0):
    """Match same-class boxes; measure rounding drift in detector-input pixels."""
    import numpy as np
    from scipy.optimize import linear_sum_assignment

    box_error = score_error = attribute_error = 0.0
    attribute_changes = 0
    matches = 0
    for name in {d["cls"] for d in reference + prediction}:
        left = [d for d in reference if d["cls"] == name]
        right = [d for d in prediction if d["cls"] == name]
        if not left or not right:
            continue
        costs = np.max(np.abs(np.array([d["bbox"] for d in left])[:, None, :] -
                              np.array([d["bbox"] for d in right])[None, :, :]), axis=2)
        for i, j in zip(*linear_sum_assignment(costs)):
            a, b = left[i], right[j]
            matches += 1
            box_error = max(box_error, float(costs[i, j]))
            score_error = max(score_error, abs(a["conf"] - b["conf"]))
            attribute_changes += a.get("attrs", {}) != b.get("attrs", {})
            for key in a.get("attr_p", {}).keys() | b.get("attr_p", {}).keys():
                attribute_error = max(attribute_error, abs(a.get("attr_p", {}).get(key, 0) -
                                                           b.get("attr_p", {}).get(key, 0)))
    unmatched = len(reference) + len(prediction) - 2 * matches
    return {"reference_count": len(reference), "prediction_count": len(prediction),
            "matched": matches, "unmatched": unmatched, "max_bbox_xywh_error_pixels": box_error,
            "max_bbox_xywh_error_detector_pixels": box_error * scale,
            "max_confidence_error": score_error, "max_attribute_probability_error": attribute_error,
            "attribute_label_changes": attribute_changes,
            "tolerances": {"bbox_xywh_detector_pixels": 0.05, "confidence": 0.001, "attribute_probability": 0.003},
            "within_tolerance": unmatched == 0 and attribute_changes == 0 and box_error * scale <= 0.05 and
                                score_error <= 0.001 + 1e-12 and attribute_error <= 0.003 + 1e-12}


class TimedModel:
    def __init__(self, model):
        self.model = model
        self.calls = []

    def predict(self, inputs):
        started = time.perf_counter()
        result = self.model.predict(inputs)
        self.calls.append({"seconds": time.perf_counter() - started,
                           "input_shapes": {k: list(v.shape) for k, v in inputs.items()}})
        return result


def run_reader(image, detector, evidence, clean_layout):
    import numpy as np
    from PIL import Image
    from copisteria import write
    from copisteria.detect import imgsz_for, measure_space, staff_space
    from copisteria.front import clean_page
    from copisteria.revise import read_revised
    from copisteria.vision.page.staves import find_staves

    layout = Image.fromarray(clean_page(np.asarray(image))) if clean_layout else image
    ink = find_staves(image).spacing
    array, scale = detector.prepare(image, 2048)
    dets = detector.run_array(array, scale)
    size = imgsz_for(staff_space(ink, measure_space(dets)), max(image.size))
    if size != 2048:
        array, scale = detector.prepare(image, size)
        dets = detector.run_array(array, scale)
    reading = read_revised(dets, image.width, image.height, evidence, attention=False, image=layout)
    xml = write.write(reading, image=layout)
    return xml, dets, {"detector_size": size, "staves": len(reading.layout.staves),
                       "systems": len(reading.layout.systems), "symbols": len(reading.tok)}


def measure(args, samples):
    import torch
    from PIL import Image
    from copisteria.coreml_runtime import CoreMLDetector, CoreMLEvidence

    torch.set_num_threads(args.threads)
    started = time.perf_counter()
    detector = CoreMLDetector(args.models, args.policy)
    evidence = CoreMLEvidence(args.models, args.policy)
    load_seconds = time.perf_counter() - started
    wrappers = {"backbone": TimedModel(detector.model.backbone),
                "verifier": TimedModel(detector.model.verifier),
                "evidence": TimedModel(evidence.native)}
    detector.model.backbone = wrappers["backbone"]
    detector.model.verifier = wrappers["verifier"]
    evidence.native = wrappers["evidence"]
    result = {"policy": args.policy, "model_load_seconds": load_seconds, "pages": []}
    for sample in samples:
        with Image.open(args.dataset / sample["input"]) as source:
            image = source.convert("L")
        page = {"id": sample["id"], "title": sample["title"], "warmup_seconds": [], "runs": []}
        first_xml_hash = None
        print(f"{args.policy} {sample['title']}: starting", flush=True)
        for iteration in range(args.warmup + args.repeats):
            gc.collect()
            for wrapper in wrappers.values():
                wrapper.calls.clear()
            started = time.perf_counter()
            try:
                xml, dets, structure = run_reader(image, detector, evidence, args.clean_layout)
            except Exception:
                page["failure"] = traceback.format_exc()
                print(f"{args.policy} {sample['title']}: failed\n{page['failure']}", flush=True)
                break
            elapsed = time.perf_counter() - started
            if iteration < args.warmup:
                page["warmup_seconds"].append(elapsed)
                save(args.out / args.policy / (sample["id"] + ".warmup.json"),
                     {"structure": structure, "calls": {name: list(w.calls) for name, w in wrappers.items()}})
                print(f"{args.policy} {sample['title']}: warmup {elapsed:.3f}s", flush=True)
                continue
            xml_hash = hashlib.sha256(xml.encode()).hexdigest()
            if first_xml_hash is None:
                first_xml_hash = xml_hash
                folder = args.out / args.policy
                folder.mkdir(parents=True, exist_ok=True)
                (folder / (sample["id"] + ".musicxml")).write_text(xml)
                save(folder / (sample["id"] + ".detections.json"), dets)
            neural = {name: sum(c["seconds"] for c in wrapper.calls)
                      for name, wrapper in wrappers.items()}
            run = {"reader_seconds": elapsed, "neural_seconds": sum(neural.values()),
                   "host_seconds": elapsed - sum(neural.values()), "stage_seconds": neural,
                   "calls": {name: list(wrapper.calls) for name, wrapper in wrappers.items()},
                   "xml_sha256": xml_hash, "same_xml_as_first_run": xml_hash == first_xml_hash,
                   "detections": len(dets), **structure}
            page["runs"].append(run)
            print(f"{args.policy} {sample['title']}: run {len(page['runs'])} "
                  f"reader={elapsed:.3f}s neural={sum(neural.values()):.3f}s", flush=True)
        result["pages"].append(page)
        save(args.out / args.policy / "timings.json", result)
    return result


def summarize(args, samples, results):
    from PIL import Image
    sys.path.insert(0, str(args.dataset))
    from compare_musicxml import compare, parse_score

    rows = []
    for policy, result in results.items():
        for sample, page in zip(samples, result["pages"], strict=True):
            cpu_page = next(p for p in results["CPU_ONLY"]["pages"] if p["id"] == sample["id"])
            if page.get("failure") or cpu_page.get("failure"):
                rows.append({"policy": policy, "id": sample["id"], "title": sample["title"],
                             "failure": page.get("failure"), "cpu_failure": cpu_page.get("failure")})
                continue
            xml_path = args.out / policy / (sample["id"] + ".musicxml")
            reference = parse_score(args.dataset / sample["reference"])
            prediction = parse_score(xml_path, line_names=[p["line"] for p in reference.summaries])
            cpu_path = args.out / "CPU_ONLY" / (sample["id"] + ".musicxml")
            cpu = parse_score(cpu_path, line_names=[p["line"] for p in reference.summaries])
            with Image.open(args.dataset / sample["input"]) as source:
                scale = page["runs"][0]["detector_size"] / max(source.size)
            row = {"policy": policy, "id": sample["id"], "title": sample["title"],
                   "model_load_seconds": result["model_load_seconds"],
                   "reader_median_seconds": statistics.median(r["reader_seconds"] for r in page["runs"]),
                   "reader_min_seconds": min(r["reader_seconds"] for r in page["runs"]),
                   "reader_max_seconds": max(r["reader_seconds"] for r in page["runs"]),
                   "neural_median_seconds": statistics.median(r["neural_seconds"] for r in page["runs"]),
                   "host_median_seconds": statistics.median(r["host_seconds"] for r in page["runs"]),
                   "stage_median_seconds": {name: statistics.median(r["stage_seconds"][name] for r in page["runs"])
                                            for name in ("backbone", "verifier", "evidence")},
                   "repeat_xml_stable": all(r["same_xml_as_first_run"] for r in page["runs"]),
                   "xml_identical_to_cpu": sha(xml_path) == sha(cpu_path),
                   "detections_identical_to_cpu": sha(xml_path.with_suffix(".detections.json")) ==
                                                  sha(cpu_path.with_suffix(".detections.json")),
                   "detection_comparison": compare_detections(
                       json.loads(cpu_path.with_suffix(".detections.json").read_text()),
                       json.loads(xml_path.with_suffix(".detections.json").read_text()), scale),
                   "reference_comparison": compare(reference, prediction),
                   "cpu_comparison": compare(cpu, prediction),
                   "structure": {k: page["runs"][0][k] for k in
                                 ("detector_size", "staves", "systems", "symbols", "detections")}}
            rows.append(row)
    for row in rows:
        if "failure" in row:
            continue
        baseline = next(r for r in rows if r["policy"] == "CPU_ONLY" and r["id"] == row["id"])
        row["reader_speedup_vs_cpu"] = baseline["reader_median_seconds"] / row["reader_median_seconds"]
        row["neural_speedup_vs_cpu"] = baseline["neural_median_seconds"] / row["neural_median_seconds"]
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--models", type=Path, default=ROOT / "out/coreml")
    parser.add_argument("--dataset", type=Path, default=ROOT.parent / "benchmarks/sacred-harp-1911")
    selection = parser.add_mutually_exclusive_group(required=True)
    selection.add_argument("--ids", nargs="+")
    selection.add_argument("--all-pages", action="store_true", help="use every paired page in the dataset")
    parser.add_argument("--policies", nargs="+", choices=POLICIES, default=list(POLICIES))
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--warmup", type=int, default=1)
    parser.add_argument("--repeats", type=int, default=3)
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--clean-layout", action="store_true")
    parser.add_argument("--policy", choices=POLICIES, help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.warmup < 0 or min(args.repeats, args.threads) < 1:
        parser.error("warmup must be nonnegative; repeats and threads must be positive")
    if "CPU_ONLY" not in args.policies:
        parser.error("include CPU_ONLY as the parity baseline")
    for name in ("models", "dataset", "out"):
        setattr(args, name, getattr(args, name).resolve())
    catalog = json.loads((args.dataset / "manifest.json").read_text())["samples"]
    by_id = {s["id"]: s for s in catalog}
    if args.all_pages:
        args.ids = list(by_id)
    missing = set(args.ids) - set(by_id)
    if missing:
        parser.error(f"unknown sample IDs: {sorted(missing)}")
    samples = [by_id[key] for key in args.ids]
    for sample in samples:
        for key in ("input", "reference"):
            if not (args.dataset / sample[key]).is_file():
                parser.error(f"missing {key}: {sample[key]}")
    args.out.mkdir(parents=True, exist_ok=True)
    if args.policy:
        measure(args, samples)
        return
    model_files = {str(p.relative_to(args.models)): sha(p) for p in sorted(args.models.rglob("*")) if p.is_file()}
    metadata = {"platform": platform.platform(), "machine": platform.machine(),
                "chip": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
                "memory_bytes": int(subprocess.check_output(["sysctl", "-n", "hw.memsize"], text=True)),
                "packages": {k: importlib.metadata.version(k) for k in ("torch", "torchvision", "coremltools", "numpy")},
                "models": str(args.models), "model_files_sha256": model_files,
                "model_manifest": json.loads((args.models / "manifest.json").read_text()),
                "warmup_per_page": args.warmup, "repeats_per_page": args.repeats,
                "torch_threads": args.threads, "clean_layout": args.clean_layout,
                "mode_order": args.policies,
                "samples": [{**s, "input_sha256": sha(args.dataset / s["input"]),
                             "reference_sha256": sha(args.dataset / s["reference"])} for s in samples],
                "scope": "Python CoreML reader; models/image decoding/output I/O/scoring excluded; preprocessing, adaptive detector passes, CPU ROI/layout, evidence reads and MusicXML generation included.",
                "limitations": ["Compute policies permit devices; actual operation placement is not instrumented.",
                                "Runtime retains one previous predict input/output pair per model; timing wrapper adds no buffer retention.",
                                "2025 references are not proofread ground truth for the 1911 edition.",
                                "Small convenience sample; fixed policy order; no thermal or power controls.",
                                "Neural timings include synchronous predict API overhead and output materialization."]}
    save(args.out / "metadata.json", metadata)
    results = {}
    for policy in args.policies:
        command = [sys.executable, "-X", "faulthandler", str(Path(__file__).resolve()), *sys.argv[1:], "--policy", policy]
        subprocess.run(command, check=True, env={**os.environ, "OMP_NUM_THREADS": str(args.threads)})
        results[policy] = json.loads((args.out / policy / "timings.json").read_text())
    rows = summarize(args, samples, results)
    save(args.out / "results.json", {"metadata": metadata, "rows": rows})
    lines = ["# CoreML compute-policy benchmark", "", f"{metadata['chip']}; {metadata['platform']}. "
             f"Existing {metadata['model_manifest']['precision']} models; {args.warmup} warmup and {args.repeats} timed reads per page/policy.", "",
             "Reader timings exclude loading and I/O, and include preprocessing, adaptive detector passes, CPU ROI/layout, evidence and MusicXML generation. Neural time sums synchronous CoreML predict calls.", "",
             "| Page | Policy | Reader median (s) | Neural median (s) | Reader speedup | Pitch+duration disagreement | Same XML as CPU |",
             "|---|---|---:|---:|---:|---:|---|"]
    for row in rows:
        if "failure" in row:
            lines.append(f"| {row['title']} | {row['policy']} | FAILED | | | | |")
            continue
        error = row["reference_comparison"]["totals"]["pitch_duration_error_rate"]
        lines.append(f"| {row['title']} | {row['policy']} | {row['reader_median_seconds']:.3f} | "
                     f"{row['neural_median_seconds']:.3f} | {row['reader_speedup_vs_cpu']:.2f}× | {error:.2%} | "
                     f"{'yes' if row['xml_identical_to_cpu'] else 'no'} |")
    lines += ["", "Reference disagreement uses the existing compare_musicxml.py scorer (written pitch and duration, per vocal part). Lower is better. These 2025 files may differ from the 1911 scans; this is not absolute OMR accuracy.", "",
              *[f"- {limitation}" for limitation in metadata["limitations"]], "",
              "This benchmark uses explicit policies and does not change runtime defaults."]
    (args.out / "REPORT.md").write_text("\n".join(lines) + "\n")
    print("\n".join(lines), flush=True)


if __name__ == "__main__":
    main()
