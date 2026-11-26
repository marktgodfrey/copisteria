"""Focused tests for compute-policy detection parity reporting."""
import importlib.util
from pathlib import Path

import pytest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "benchmark_coreml_compute.py"
SPEC = importlib.util.spec_from_file_location("benchmark_coreml_compute", SCRIPT)
benchmark = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(benchmark)


def detection(cls, bbox, conf=0.9, attrs=None, attr_p=None):
    return {"cls": cls, "bbox": bbox, "conf": conf,
            "attrs": attrs or {}, "attr_p": attr_p or {}}


def test_reordered_same_class_detections_match_by_box():
    reference = [
        detection("note", [10, 20, 4, 5], attrs={"pitch": "C"}),
        detection("note", [40, 50, 6, 7], attrs={"pitch": "G"}),
    ]
    prediction = [
        detection("note", [40, 50, 6, 7], attrs={"pitch": "G"}),
        detection("note", [10, 20, 4, 5], attrs={"pitch": "C"}),
    ]

    result = benchmark.compare_detections(reference, prediction)

    assert result["matched"] == 2
    assert result["unmatched"] == 0
    assert result["within_tolerance"]


@pytest.mark.parametrize("reference,prediction", [
    ([detection("note", [0, 0, 1, 1])], []),
    ([detection("note", [0, 0, 1, 1])], [detection("rest", [0, 0, 1, 1])]),
    ([], [detection("note", [0, 0, 1, 1])]),
])
def test_missing_extra_or_changed_class_detections_fail(reference, prediction):
    result = benchmark.compare_detections(reference, prediction)
    assert result["unmatched"] > 0
    assert not result["within_tolerance"]


def test_confidence_change_over_tolerance_fails():
    reference = [detection("note", [0, 0, 1, 1], conf=0.5)]
    prediction = [detection("note", [0, 0, 1, 1], conf=0.502)]

    result = benchmark.compare_detections(reference, prediction)

    assert result["max_confidence_error"] == pytest.approx(0.002)
    assert not result["within_tolerance"]


def test_categorical_attribute_change_fails():
    reference = [detection("note", [0, 0, 1, 1], attrs={"pitch": "C"})]
    prediction = [detection("note", [0, 0, 1, 1], attrs={"pitch": "D"})]

    result = benchmark.compare_detections(reference, prediction)

    assert result["attribute_label_changes"] == 1
    assert not result["within_tolerance"]


@pytest.mark.parametrize(("scale", "expected_error", "within"), [
    (0.25, 0.025, True),
    (1.0, 0.1, False),
])
def test_bbox_drift_is_reported_in_detector_input_pixels(scale, expected_error, within):
    reference = [detection("note", [0, 0, 2, 2])]
    prediction = [detection("note", [0.1, 0, 2, 2])]

    result = benchmark.compare_detections(reference, prediction, scale=scale)

    assert result["max_bbox_xywh_error_pixels"] == pytest.approx(0.1)
    assert result["max_bbox_xywh_error_detector_pixels"] == pytest.approx(expected_error)
    assert result["within_tolerance"] is within
