"""Regression tests for Core ML prediction buffer retention."""
import gc
import sys
import threading
import types
import weakref

import numpy as np
import pytest

from copisteria import coreml_runtime as runtime


class FakeModel:
    def __init__(self, predict):
        self._predict = predict

    def predict(self, inputs):
        return self._predict(inputs)


def refs_to_arrays(inputs, outputs):
    return ([weakref.ref(value) for value in inputs.values()],
            [weakref.ref(value) for value in outputs.values()])


def test_retained_model_keeps_previous_buffers_during_next_predict_and_releases_them():
    seen = []

    def predict(inputs):
        if seen:
            old_inputs, old_outputs = seen[-1]
            assert all(ref() is not None for ref in old_inputs)
            assert all(ref() is not None for ref in old_outputs)
        outputs = {"scores": np.array([len(seen), 2.0])}
        seen.append(refs_to_arrays(inputs, outputs))
        return outputs

    wrapped = runtime.RetainedModel(FakeModel(predict))
    first_input = np.array([1.0])
    first_result = wrapped.predict({"x": first_input})
    first_input_ref = weakref.ref(first_input)
    first_result_ref = weakref.ref(first_result["scores"])
    del first_input, first_result
    gc.collect()

    second_input = np.array([2.0])
    second_result = wrapped.predict({"x": second_input})
    gc.collect()
    assert first_input_ref() is None
    assert first_result_ref() is None
    np.testing.assert_array_equal(second_result["scores"], [1.0, 2.0])


def test_prediction_error_preserves_previous_successful_buffers():
    call = 0

    def predict(inputs):
        nonlocal call
        call += 1
        if call == 2:
            raise RuntimeError("prediction failed")
        return {"scores": np.array([42.0])}

    wrapped = runtime.RetainedModel(FakeModel(predict))
    first_input = np.array([1.0])
    first_result = wrapped.predict({"x": first_input})
    input_ref = weakref.ref(first_input)
    output_ref = weakref.ref(first_result["scores"])
    del first_input, first_result
    gc.collect()

    with pytest.raises(RuntimeError, match="prediction failed"):
        wrapped.predict({"x": np.array([2.0])})
    gc.collect()
    assert input_ref() is not None
    assert output_ref() is not None


def test_prediction_returns_underlying_output_unchanged():
    expected = {"scores": np.array([1.25, -3.0]), "label": "melody"}
    wrapped = runtime.RetainedModel(FakeModel(lambda inputs: expected))
    actual = wrapped.predict({"x": np.array([0.0])})
    assert actual is expected


def test_predictions_are_serialized():
    first_entered = threading.Event()
    release_first = threading.Event()
    second_entered = threading.Event()
    calls = []

    def predict(inputs):
        calls.append(inputs["x"][0])
        if len(calls) == 1:
            first_entered.set()
            assert release_first.wait(timeout=2)
        else:
            second_entered.set()
        return {"scores": np.array([inputs["x"][0]])}

    wrapped = runtime.RetainedModel(FakeModel(predict))
    first = threading.Thread(target=wrapped.predict, args=({"x": np.array([1])},))
    second = threading.Thread(target=wrapped.predict, args=({"x": np.array([2])},))
    first.start()
    try:
        assert first_entered.wait(timeout=2)
        second.start()
        assert not second_entered.wait(timeout=0.1)
        assert calls == [1]
    finally:
        release_first.set()
        first.join(timeout=2)
        if second.ident is not None:
            second.join(timeout=2)

    assert not first.is_alive()
    assert not second.is_alive()
    assert calls == [1, 2]
    assert second_entered.is_set()


@pytest.mark.parametrize(("platform", "expected_name"), [
    ("darwin", "CPU_AND_GPU"),
    ("linux", "CPU_ONLY"),
])
def test_default_compute_units_resolves_for_current_platform(monkeypatch, platform, expected_name):
    monkeypatch.setattr(sys, "platform", platform)
    assert runtime.default_compute_units() == expected_name


@pytest.mark.parametrize(("units", "platform", "expected_name"), [
    (None, "darwin", "CPU_AND_GPU"),
    (None, "linux", "CPU_ONLY"),
    ("CPU_ONLY", "darwin", "CPU_ONLY"),
    ("ALL", "linux", "ALL"),
])
def test_load_wraps_coreml_model_and_resolves_units(monkeypatch, units, platform, expected_name):
    class ComputeUnit:
        CPU_ONLY = types.SimpleNamespace(name="CPU_ONLY")
        CPU_AND_GPU = types.SimpleNamespace(name="CPU_AND_GPU")
        ALL = types.SimpleNamespace(name="ALL")

    class Models:
        @staticmethod
        def MLModel(path, *, compute_units):
            return (path, compute_units)

    fake_ct = types.SimpleNamespace(ComputeUnit=ComputeUnit, models=Models)
    monkeypatch.setitem(sys.modules, "coremltools", fake_ct)
    monkeypatch.setattr(sys, "platform", platform)

    path = "/tmp/fake.mlpackage"
    actual = runtime.load(path, units=units)
    assert isinstance(actual, runtime.RetainedModel)
    actual_path, actual_units = actual.model
    assert actual_path == path
    assert actual_units is getattr(ComputeUnit, expected_name)


@pytest.mark.parametrize("units", (None, "CPU_ONLY", "ALL"))
def test_cli_forwards_effective_policy(monkeypatch, units):
    monkeypatch.setattr(sys, "platform", "darwin")
    argv = ["coreml_runtime", "page.png"]
    if units is not None:
        argv += ["--compute-units", units]
    monkeypatch.setattr(sys, "argv", argv)
    calls = []
    monkeypatch.setattr(runtime, "run", lambda *args: calls.append(args))
    runtime.main()
    assert calls[0][3] == (units or "CPU_AND_GPU")
