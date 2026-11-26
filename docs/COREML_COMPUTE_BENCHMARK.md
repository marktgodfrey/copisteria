# CoreML compute policies on Mac

Measured November 18, 2026 on an Apple M5 Max with 64 GiB memory,
macOS 26.4, Python 3.12, coremltools 9.0, torch 2.7.0 and torchvision 0.22.0.
The existing float32 copista-28m detector and evidence-2m CoreML exports were
used unchanged. This measures the Python CoreML reader, not PyTorch MPS or
the native Swift reader.

CPU+GPU roughly halved warmed reader latency on this small sample and reduced
time in CoreML predict calls by about eightfold. `ALL` performed similarly;
the small difference does not establish a benefit from the Neural Engine.
Every policy produced byte-identical MusicXML on all three pages, and each
policy's three timed repeats were stable. No defaults were changed.

| Page | CPU only | CPU+GPU | All units | CPU+GPU speedup |
|---|---:|---:|---:|---:|
| Aylesbury | 1.532 s | 0.662 s | 0.647 s | 2.32× |
| Bethel | 4.479 s | 2.295 s | 2.271 s | 1.95× |
| Edgefield | 1.589 s | 0.688 s | 0.681 s | 2.31× |
| Sum of page medians | 7.601 s | 3.644 s | 3.599 s | 2.09× |

These are reader medians from one warmup followed by three timed reads per
page/policy: 27 measured reads in total. The sum of page medians is an aggregate
comparison, not an independently timed batch.

| Sum of per-page stage medians | CPU only | CPU+GPU | All units |
|---|---:|---:|---:|
| Backbone predict | 4.450 s | 0.476 s | 0.470 s |
| Verifier predict | 0.042 s | 0.042 s | 0.041 s |
| Evidence predict | 0.046 s | 0.047 s | 0.047 s |

The speedup came primarily from the backbone. After acceleration, roughly
3.0 of the 3.6 seconds across these pages remain outside CoreML predict calls,
including CPU ROI sampling, layout, revised reading and MusicXML writing.
Changing the compute policy alone does not accelerate that work.

## Output checks

The existing `benchmarks/sacred-harp-1911/compare_musicxml.py` scorer was used.
Pitch-and-duration sequence disagreement against the paired 2025 references
was unchanged across all policies:

| Page | Disagreement for every policy |
|---|---:|
| Aylesbury | 27.62% |
| Bethel | 10.85% |
| Edgefield | 73.39% |

The aggregate edit-count/denominator ratio was 37.43% for every policy.
These references are candidate matches from a later edition, not proofread
1911 ground truth. This establishes no observed compute-policy regression on
the sample; it does not establish absolute recognition accuracy. The scorer
covers written pitches and durations, not lyrics or shape-note semantics.

## Method and limitations

- The pages cover a compact four-staff crop (Aylesbury), a full eight-staff,
  two-system page (Bethel), and an aged three-staff crop (Edgefield). They are
  a convenience sample, not a representative statistical sample of the book.
- Each policy ran sequentially in a fresh process, in the fixed order
  `CPU_ONLY`, `CPU_AND_GPU`, `ALL`. Models remained loaded across pages.
  PyTorch used four CPU threads. There were no thermal or power controls.
- Each page was warmed before measurement. Clean-layout preprocessing was
  enabled. Adaptive detector resolution and both detector passes were retained.
  Final detector long sides were 1408 (Aylesbury), 1440 (Bethel) and 1376
  (Edgefield); exact input shapes and call counts are in the raw timings.
- Timers excluded model loading, image decoding, output file writes and
  reference scoring. They included preprocessing, adaptive detection, CPU ROI
  sampling/layout, revised evidence reading and MusicXML generation.
  Neural subtotals include synchronous predict API overhead and output
  materialization; they are not device-kernel timings.
- Compute policies allow hardware choices. Actual operation placement was not
  traced, so `ALL` does not demonstrate that the Neural Engine was used.
- Initial repeated reads crashed in `libcoremlpython` while copying backbone
  output arrays. A benchmark-local workaround retaining each model's previous
  input and output buffers through its next prediction allowed the full run to
  complete. It was applied equally to every policy. The precise root cause
  remains unconfirmed; the production runtime was not modified.

## Reproduce and inspect

From the workspace root, with permission to access the Mac accelerators:

```sh
copisteria/.venv/bin/python copisteria/scripts/benchmark_coreml_compute.py \
  --ids 1911-28t-aylesbury 1911-Origin-JPK-0037 1911-s0092-edgefield \
  --clean-layout --warmup 1 --repeats 3 \
  --out copisteria/out/coreml-compute-benchmark
```

The harness is `scripts/benchmark_coreml_compute.py` in the Copisteria repo.
Generated artifacts are in `out/coreml-compute-benchmark/`:

- `metadata.json`: platform, package versions, model and input/reference hashes.
- `results.json`: medians, ranges, stage times, CPU comparisons and reference scores.
- `REPORT.md`: generated per-page/policy table.
- Each policy directory: individual timings, call shapes, warmup records,
  detections and MusicXML predictions.

Validation checked nine page/policy results, three timed repeats per result,
stable repeat XML, identical XML across policies, and zero pitch/duration
disagreement against CPU output. The harness also passed Python compilation;
the existing Git diff passed whitespace checking.

## Runtime fix and default adoption, November 19, 2026

The Python runtime now wraps each CoreML model with `RetainedModel`, retaining
one successful input/output pair until its next prediction completes. A lock
serializes the buffer handoff for shared models. Older pairs are released after
the next successful call; failed calls preserve the previous pair. The timing
wrapper no longer retains buffers, so the following runs exercised the runtime
guard directly. This is an application-level compatibility fix; the precise
upstream native cause is still unconfirmed.

Validation on the same M5 Max passed:

| Check | Measured reader runs | Result |
|---|---:|---|
| 100-song dataset, 28m, clean layout, CPU vs CPU+GPU | 200 | 100/100 byte-identical MusicXML pairs; reference scores unchanged |
| Repeated three-song reads, 28m, CPU/GPU/ALL | 27 | Stable repeats; byte-identical MusicXML across policies |
| Three songs, 2m export, uncleaned layout, CPU vs GPU | 12 | Stable repeats; byte-identical MusicXML pairs |
| Three songs, 28m, uncleaned layout, CPU vs GPU | 6 | Byte-identical MusicXML pairs |

The full 100-song sweep made 1,182 native predict calls with no crashes or
failed pages. It used one read per input/policy and no per-page warmup, so it
is a parity check rather than a warmed latency comparison. Models stayed
loaded throughout each policy's sweep, exercising repeated calls and changing
image/candidate/token dimensions. The repeated-read check separately used one
warmup and three measured reads per page/policy.

Detection parity uses one-to-one, same-class box matching. The 100-song sweep
had no unmatched detections or categorical attribute changes. Its maximum
bounding-box xywh drift was 0.03473 detector-input pixels (tolerance 0.05),
confidence drift 0.001 (tolerance 0.001), and attribute-probability drift 0.0001
(tolerance 0.003). Coordinates are not bit-identical; final MusicXML is.
The smaller-model and uncleaned-layout checks passed the same tolerances.
Reference limitations from the original benchmark still apply.

After these checks, omitted compute policies now resolve to `CPU_AND_GPU` on
macOS and `CPU_ONLY` elsewhere. This covers `load`, `CoreMLDetector`,
`CoreMLEvidence`, `run` and the Python CoreML CLI. Explicit policies are honored.
The native Swift and PyTorch readers are outside this default change.

```sh
# Full paired-output comparison, using explicit policies regardless of defaults.
copisteria/.venv/bin/python copisteria/scripts/benchmark_coreml_compute.py \
  --all-pages --policies CPU_ONLY CPU_AND_GPU --clean-layout \
  --warmup 0 --repeats 1 --out copisteria/out/coreml-parity-100

# Use the Mac default, or explicitly choose the CPU baseline.
copisteria/.venv/bin/python -m copisteria.coreml_runtime PAGE \
  --models copisteria/out/coreml --out OUTPUT
copisteria/.venv/bin/python -m copisteria.coreml_runtime PAGE \
  --models copisteria/out/coreml --out OUTPUT --compute-units CPU_ONLY
```

Follow-up artifacts are under `out/coreml-parity-100/` (including
`parity-gate.json`, numerical detection comparisons in `results.json`, and a
snapshot of the validated runtime before changing its default),
`out/coreml-runtime-buffer-regression/`, `out/coreml-runtime-2m-parity/`, and
`out/coreml-runtime-raw-layout-parity/`.

Focused tests cover buffer lifetime and release, failed predictions, serialized
calls, platform defaults, explicit overrides, CLI forwarding, detector matching
and numerical tolerance checks. The normal CLI was also checked without a
compute-policy flag to verify effective-policy reporting and output parity.

Recommended: use the Mac CPU+GPU default. `--compute-units CPU_ONLY` remains an
alternative for reproducible CPU baselines; `ALL` remains available explicitly.
