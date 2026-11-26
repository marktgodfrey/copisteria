# Native Core ML / Sacred Harp experiment

This experiment converts the released **copista-28m detector and evidence-2m**
weights to three Core ML ML Programs targeting iOS 18+. All neural inference
has been exercised through Apple's runtime on this Apple Silicon Mac.
The detector has 28,721,631 parameters; with the 2.03M evidence model, the
reader has about 30.7M parameters. Export defaults to the larger detector.

The models are in `out/coreml/` (ignored generated artifacts):

| Model | Boundary | Float32 package size |
| --- | --- | --- |
| DetectorBackbone | grayscale page → features, objectness, regression | 101.3 MiB |
| DetectorVerifier | sampled candidate regions + position → class, box refinement, attributes | 8.3 MiB |
| Evidence | structured symbol tokens → musical reading logits | 7.9 MiB |

`manifest.json` records checkpoint SHA-256 hashes, detector parameter count, exact vocabularies, tensor
names, tool versions and measured errors for two input shapes per model.
The backbone uses flexible H/W in 32…4096, **both must be multiples of 32**;
the verifier accepts 1…4000 candidates, and evidence accepts 1…1024 tokens.
Inputs sharing a sequence dimension must have equal lengths. Empty pages skip
musical reading. At least one token in each attention window must be valid.

## Reproduce

From the checkout root, using its existing `.venv`:

```sh
uv pip install --python .venv/bin/python -e '.[test,experiment]'
.venv/bin/python -m copisteria.coreml --out out/coreml
.venv/bin/python -m copisteria.coreml_runtime '../examples/0120=117.jpg' \
  --clean-layout --four-staff --out out/examples/final
```

For the smaller detector, export to a separate directory with
`--detector models/small/v7_obj-recall_best.pt --out out/coreml-2m`.
The iOS app bundles `out/coreml`; rebuilding it picks up the larger models.

The 28.7M export passed two-shape Core ML/PyTorch checks for every neural
stage (maximum absolute error below 0.000037). Native detector parity on
`examples/0120=117.jpg` at a 1024-pixel long side returned 431 matching
detections, with maximum box error below 0.000062 pixels. The unsigned arm64
iPhone Release build includes the verified export. These checks establish
conversion and integration parity, not transcription accuracy or device speed.

The checked conversion uses PyTorch 2.7.0, torchvision 0.22.0, Core ML Tools
9.0 and NumPy 2.3.5. Newer PyTorch/NumPy combinations failed conversion;
the `coreml` extra constrains them. Export defaults to float32 as a numerical
baseline. `--precision float16` is an optional experiment, with its own checks.
Neither precision implies Neural Engine placement. `--skip-verify` permits
conversion without native predictions; a verified run requires macOS and access
to Apple's compiler/cache directories.

The runtime command intentionally retains Python/Torch for geometry, ROI
sampling, tokenization, rhythm decoding and MusicXML writing. It loads **no
PyTorch checkpoint**: both detector stages and the evidence network execute
in Core ML. It outputs transcription, four-shape MusicXML and a scan overlay.
This provides the desktop reference for the Swift port.

## Swift detector

`ios/CopisteriaNative` is an iOS 18/macOS 15 Swift package with no external
package dependencies. It implements native Core ML loading, rectangular
ROIAlign, objectness peaks, positional embeddings, box refinement, class
softmax and NMS. `NativeDetector` exposes this pipeline as a reusable API;
the smoke executable delegates to it and retains the raw grayscale input for
parity checks. `NativePageScanner` adds ImageIO image import, EXIF rotation and
mirroring, white alpha compositing, grayscale resizing, and boxes mapped to
upright source-image coordinates. Its actor reuses both models and serializes
scans. `NativeScoreScanner` extends this through page cleanup, layout, evidence
tokens/windows, missed-bar revision, rhythm/notation decoding, MusicXML writing,
voice separation, shared-key/register selection and four-shape noteheads.
It uses the three bundled Core ML models and native Swift throughout.

```sh
cd ios/CopisteriaNative
swift test --scratch-path /private/tmp/sh-omr-swift-build
cd ../..
.venv/bin/python scripts/check_native_detector.py '../examples/0224=217.jpg' \
  --out out/examples/native-parity-0224.json
# Native image preparation and inference, without Python:
cd ios/CopisteriaNative
swift run --scratch-path /private/tmp/sh-omr-swift-build copisteria-scan \
  ../../out/coreml '../../../examples/0224=217.jpg' \
  ../../out/examples/native-scan-0224.json 1024
```

The parity script checks the **same resized pixels** in both backends. ImageIO
and Core Graphics preparation is independently covered by tests for all eight
EXIF orientations, transparent input, resizing and coordinate mapping; it is not
pixel-identical to Pillow. Camera orientation, perspective correction and
resampling still need device validation. Swift uses CPU-only by default; the
scanner and detector expose configurable compute units for later profiling.
See [the package README](../ios/CopisteriaNative/README.md) for iOS usage.

The [Copisteria Camera test app](../ios/CopisteriaCamera/README.md) now provides
an Xcode project for iOS 18+ with single-page document-camera capture, photo import, a bundled
sample, symbol overlays, resolution controls and JSON sharing. It links the
native package locally and compiles all three models into the app bundle.
After scanning, **FaSoLaMify** opens a separate Sacred Harp engraving view with
one system per landscape screen, vertical paging, MusicXML export and an
analysis report. Part-name labels are omitted from the displayed staves. Rendering uses
[swift-sheet-music](https://github.com/jiyimeta/swift-sheet-music), pinned to
`30343c042b8f4a886697f406c65250b5b726ce2d`, and its Bravura shape-note glyphs.
The renderer accepts MusicXML `fa/so/la/mi` noteheads, including hollow/filled
forms and the two fa orientations; no font substitution is needed.
The navigation title is recognized from the heading above the first staff in
the source scan and retained as MusicXML `work-title` metadata. The page counter
uses a compact **1 of 3** format. Wrapping accounts for the final height-fitting
scale so additional measures fill the landscape width.

The complete native pipeline can also be exercised on macOS:

```sh
swift run --package-path ios/CopisteriaNative \
  --scratch-path /private/tmp/sh-omr-native-build copisteria-engrave \
  out/coreml /path/to/page.jpg /path/to/output-directory
```

For repeatable stage comparisons, `scripts/export_native_score_fixture.py`
saves Python layout/features/readings and MusicXML from a page and optional
saved native detections. Set `COPISTERIA_SCORE_ORACLE_DIR` and
`COPISTERIA_FRONT_ORACLE_DIR` to that output directory when running Swift tests.
Set `COPISTERIA_GALLERY_ORACLE_DIR` to a saved gallery root to compare its
transcriptions and four-shape arrangements. These optional checks use local
fixtures and models; they are skipped when those paths are absent.

## Shape-note semantics and arrangement

`--four-staff` adds the requested two-staff-to-four-staff arrangement:

| Output staff | Source voice | Clef |
| --- | --- | --- |
| Treble | original tenor | treble |
| Alto | original alto | treble |
| Tenor | original soprano | treble |
| Bass | original bass | bass |

The rule-based arranger chooses a shared key algorithmically, preserving the
source mode when known. It prioritizes fitting the Tenor melody in E4–F5 (with
no notes below E4), keeps Alto in C4–B4, then minimizes ledger lines for
Treble and Bass. It applies whole-octave adjustments after transposing the
key. This optimizes **written register**; it is an arrangement and can change
sounding pitches and octaves. The selected key, ranges and exact shifts are
saved in `<page>.arrangement.json`. There are no hard-coded per-song key or
octave overrides. If the source mode is uncertain, the signature is treated
as major and flagged for review; key and register choices still need musical
proofreading.

The arranger preserves explicit voice identity when available. The upstream
reader often fuses simultaneous choir voices into a two-note chord; those
require a pitch-order split and are counted for review. Voice separation preserves
durations and timing; the subsequent shared transposition preserves melodic
intervals rather than claiming those inferred voice identities are
certain. On the round-note example, 218 notes use this fallback. Ties and
note-attached lyrics survive when present in the input MusicXML; beam groups
are removed for re-engraving after voices are split. Unsupported layouts and
chords larger than two notes are rejected.

On staffs with fused two-part chords, isolated notes without stems can represent
shared unisons. The arranger copies these to both lines when local voice, rest,
and overlap evidence permits, and flags the inference for review. Explicit
separate voices and visible rests take precedence.

Before rhythm decoding, the MusicXML writer also recovers a missed chord flag
when different pitches in the same voice have matching confident onsets, equal
written values, and head centers within 0.35 staff spaces horizontally. This
prevents strict rhythm decoding from serializing simultaneous heads and clipping
the later melody at the bar boundary.

Existing MusicXML can be arranged without running inference again:

```sh
.venv/bin/python -m copisteria.satb INPUT.musicxml --out OUTPUT.4staff.shapes.musicxml
.venv/bin/python scripts/render_score.py OUTPUT.4staff.shapes.musicxml \
  --out out/preview --measures 4 --title 'Four-staff OMR preview'
```

The earlier full-page output from the round-note scan is
`out/examples/final/0120=117.4staff.shapes.musicxml`; the first-four-measure
preview is `out/examples/final/round-to-four-staff.png`. These predate the current
register rules; use the individual-song gallery below for current arrangements.
The scan's detected layout is
8 staves / 4 systems. The notes and keys still require musical proofreading;
successful model parity does not establish transcription accuracy.

The example pages are now split into individual songs under `examples/samples/`
(beside this checkout). `manifest.json` records lossless crop rectangles and
source provenance. Eleven active crops contain round-note notation, including
six tunes from the three newly added pages. Pages moved into `examples/_ignore/`
are omitted from the active manifest and gallery; their earlier artifacts are
retained. The separate “Know, My Soul,
Thy Full Salvation” entry contains lyrics only and references a tune on another
page. The originals are retained.

```sh
.venv/bin/python scripts/split_examples.py
.venv/bin/python scripts/render_sample_set.py
.venv/bin/python scripts/build_score_gallery.py \
  --root ../examples/shape-notes/samples --manifest ../examples/samples/manifest.json
```

Use `scripts/render_sample_set.py --reuse-transcription` to rerender saved OMR
MusicXML with the current arrangement rules, without running recognition
again. The rule-based key and register selection is reapplied on each run.

The offline gallery is `examples/shape-notes/samples/index.html`, with complete
SVG/PNG scores, MusicXML downloads, and original-crop comparisons. The sample
batch opts into `preserve_ambiguous_chords=True`: oversized OMR chord groups
are retained across the two inferred voice lines and counted for review. Normal
arrangement still rejects these groups unless explicitly opted in.

`python -m copisteria.shapenotes INPUT --out OUTPUT` changes only notehead
semantics. Major scale degrees use **fa, so, la, fa, so, la, mi**. Natural
minor uses the relative-major shapes (**la, mi, fa, so, la, fa, so**).
Accidentals preserve the diatonic shape; keys are tracked separately for each
part/staff and across measures. A missing initial key is reported as a C-major
assumption. An ambiguous or incorrect OMR key needs correction before trusting
the shapes. MusicXML without a mode uses its conventional major default;
the signature alone cannot establish whether a hymn is actually minor.

MusicXML `fa/so/la/mi` noteheads follow the
[MusicXML notehead vocabulary](https://www.w3.org/2021/06/musicxml40/musicxml-reference/data-types/notehead-value/)
and the user's [SMuFL four-shape table](https://www.w3.org/2019/03/smufl13/tables/shape-note-noteheads.html).
`scripts/make_satb_fixture.py` generates original calibration music and a
diagnostic SVG/PNG preview. It needs Verovio, CairoSVG and a system Cairo
library. Verovio 6.4.1 ignores these MusicXML notehead names and omits shape
glyphs from its font subset, so the preview bridges through MEI and substitutes
the exact Bravura font outlines after layout. The unmodified, OFL-licensed
reference font and license are bundled under `assets/fonts/`. Its U+E1B0–E1B9
glyphs cover the four shapes, both fills and both fa orientations. The Swift
`ShapeNote` type uses those same codepoints. The preview remains an experiment;
the MusicXML is the editable interchange artifact.

## Validation and limits

Float32 native output matched the PyTorch export adapters within 0.000022
maximum absolute error on the tested synthetic tensors. Adapter tests also
compare rewritten operations to the unmodified upstream models, including
padding, masked classes, unknown positions and boundary staff positions.
The earlier Python suite passed 62 tests. The full Swift test run now passes
48 tests with one optional fixture check skipped. With local fixtures enabled,
checks cover layout assignments, feature tensors, actual evidence inference,
transcription and arrangement on a reference scan, plus arrangement signatures
and chosen keys for all 15 saved gallery scores. These comparisons use saved
Python detections or identical feature tensors to isolate stages; they do not
establish transcription accuracy on arbitrary camera images.

The Swift detector matched all **385 detections** from the PyTorch detector on
`examples/0224=217.jpg` at a 1024-pixel long side. Maximum differences were
0.000153 input pixels for boxes, 0.00000566 for confidence, and 0.000112 for
attribute logits. This checks numerical compatibility, **not OMR accuracy**.

The unmodified layout path recognized `0224=217.jpg` as 8 staves / 4 systems.
It misgrouped `0120=117.jpg` as 9 staves / 8 systems (the page has two hymns,
each with two two-staff systems). `--clean-layout` normalizes shading for the
layout step while leaving detector pixels unchanged; this restores 8 staves /
4 systems on that page. Original outputs are retained for diagnosis. The other
example, `0224=217.jpg`, already contains shape notes, so it is useful as a
glyph/recognition stress test, not a round-note ground-truth benchmark. Lyrics are not
transcribed by upstream Copisteria. No accuracy percentage is claimed without
corrected ground truth.

The native geometry, evidence, decoder, arrangement and engraving experiment
is implemented, including camera/import and export. A score editor remains
future work. The full scan-to-engraving flow is exercised in the iOS simulator.
No iPhone latency, memory, battery or Neural Engine measurements have been
made. The Swift library cross-compiles for arm64 iOS; that is not an on-device
test. Preserve the upstream LICENSE and NOTICE when distributing code/weights.
