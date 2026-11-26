"""Guard numerical equivalence of export rewrites to the actual upstream models."""
from pathlib import Path

import pytest
import torch

from copisteria.coreml import Backbone, Evidence, HEADS, INPUT_KEYS, Verifier, example_tokens
from copisteria.detect import Detector
from copisteria.model import PRIOR_HEADS
from copisteria.read import load_model

ROOT = Path(__file__).resolve().parents[1]


@pytest.fixture(scope="module", params=(
    "models/small/v7_obj-recall_best.pt",
    "models/small/v7_obj-recall-30m_best.pt",
), ids=("small", "large"))
def detector(request):
    weights = ROOT / request.param
    if not weights.exists():
        pytest.skip("released detector weights are not installed")
    torch.set_num_threads(2)
    torch.backends.mha.set_fastpath_enabled(False)
    return Detector(weights).model


def test_backbone_rewrite_matches_upstream(detector):
    with torch.no_grad():
        x = torch.rand(1, 1, 128, 160)
        ref = detector(x)
        actual = Backbone(detector)(x)
        for key, got in zip(("f", "obj", "reg"), actual):
            torch.testing.assert_close(got, ref[key])


def test_verifier_rewrite_matches_upstream_with_padding(detector):
    torch.manual_seed(42)
    regions = torch.randn(1, 17, detector.proj.in_features)
    positions = torch.randn(1, 17, detector.d)
    padding = torch.zeros(1, 17, dtype=torch.int32)
    padding[:, -3:] = 1
    with torch.no_grad():
        h = detector.dec(detector.proj(regions) + positions, padding.bool())
        ref = (detector.cls(h), detector.refine(h), detector.attr(h))
        for got, want in zip(Verifier(detector)(regions, positions, padding), ref):
            torch.testing.assert_close(got, want, atol=1e-5, rtol=1e-5)


def test_evidence_rewrite_matches_upstream():
    path = ROOT / "models/evidence-2m.pt"
    if not path.exists():
        pytest.skip("released evidence weights are not installed")
    torch.set_num_threads(2)
    model = load_model(path)
    b = example_tokens(19)
    b["pad"][:, -2:] = 1
    b["cls_mask"][:, 2] = 1
    b["pos_v"][:, 3] = -99
    b["dots_p"][:, 4] = 0
    b["pos_v"][:, 6] = 24
    with torch.no_grad():
        ref = model(b)
        expected = tuple(ref[k] for k in HEADS) + tuple(ref["_evidence"][k] for k in PRIOR_HEADS)
        for actual, want in zip(Evidence(model)(*(b[k] for k in INPUT_KEYS)), expected):
            torch.testing.assert_close(actual, want, atol=1e-5, rtol=1e-5)
