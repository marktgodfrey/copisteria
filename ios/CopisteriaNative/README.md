# CopisteriaNative

Native inference building blocks for iOS 18 and macOS 15, with no package dependencies. `NativeModel` compiles `.mlpackage` inputs (or opens `.mlmodelc`) and returns named Core ML float tensors. Detector utilities implement equality-retaining 3×3 objectness peaks, rectangular 3×3 ROIAlign at two samples per bin, upstream regression and refinement geometry, background-aware class scoring, and class-aware NMS at IoU 0.7.

The exported detector contract is grayscale `[1,1,H,W]` in `[0,1]` with white padding to multiples of 32; outputs are features `[1,C,H/4,W/4]`, objectness logits `[1,1,H/4,W/4]`, and regression `[1,4,H/4,W/4]` in `[logw,logh,dx,dy]` order. The verifier contract is regions `[1,K,10*C]` (channel-first 3×3 ROIAlign over each predicted box plus C center features), positions `[1,K,D]` (raw cell coordinates encoded as grouped `sin(cy),cos(cy),sin(cx),cos(cx)` frequencies), and int32 padding `[1,K]` (0 valid, 1 padded); outputs are 271 class logits, 4 refinements, and 71 attribute logits per ROI. `NativeDetector` reads dimensions from the verifier model: the default copista-28m export uses C=192 and D=256; copista-2m uses C=64 and D=96. The smoke executable runs both models using these exported names, with a white image by default. It supplies one valid dummy ROI to the verifier when there are no detected peaks because Core ML's dynamic K lower bound is 1. A raw C-order float32 image file can be supplied for parity checks; JSON detections contain class index, score, xyxy box, and the 71 attribute logits.

`NativeScoreScanner` runs the full experimental gallery pipeline locally: adaptive detector resolution, page cleanup, staff/system/bar geometry, evidence tokens and overlapping attention windows, missed-bar revision, musical/rhythm decoding, MusicXML writing, four-part voice separation, shared-key/register selection, and four-shape noteheads. It requires `DetectorBackbone`, `DetectorVerifier`, `Evidence` and `manifest.json` in its model directory. There is no Python runtime or network service. `ShapeNote` maps scale degrees to the exact SMuFL U+E1B0–U+E1B9 glyphs.

```swift
let scanner = try await Task.detached {
    try NativeScoreScanner(modelDirectory: Bundle.main.resourceURL!)
}.value
let score = try await scanner.scan(data: imageData)
// score.musicXML: arranged Treble / Alto / Tenor / Bass with fa/so/la/mi heads.
// score.transcription: source transcription before arrangement.
// score.arrangementReport: key/register, inferred voices and lyric review details.
```

The arranger accepts one two-staff part or two one-staff parts. Recognition and inferred voice separation require musical proofreading. The adjacent camera app uses `swift-sheet-music` with Bravura to engrave the MusicXML; this native package itself has no external package dependencies.

On skewed pages, the measure-box staff fallback rejects boxes outside the page's typical staff-height range. This prevents a small false measure inside a bass staff from becoming an extra staff and causing an unsupported-part-layout error.

Run `swift test --scratch-path /private/tmp/sh-omr-swift-build`; invoke `swift run --scratch-path /private/tmp/sh-omr-swift-build copisteria-smoke MODEL_DIR WIDTH HEIGHT [FLOAT32_BINARY_IMAGE] [JSON_OUT]` on macOS for detector-only tensor checks. Model packages or compiled `.mlmodelc` forms are accepted; compiled models take precedence.

Exercise the complete native pipeline on macOS:

```sh
swift run --scratch-path /private/tmp/sh-omr-swift-build copisteria-engrave \
  /path/to/models /path/to/page.jpg /path/to/output-directory
```

The output directory contains `transcription.musicxml`, `score.shapes.musicxml`, and `arrangement.json`. Loading the models once and reusing the actor avoids repeated compilation/loading.

The engraving command prints per-stage timings, also available in
`SacredHarpScan.stageTimings` and `arrangement.json` under
`performance.stageSeconds`. They exclude model initialization, UI parsing and
engraving layout. Full-page OCR and its decoded raster are shared between lyric
and title recognition; regional lyric crops still run independently. Tensor
copies use contiguous typed buffers when available, retaining stride-aware
handling for noncontiguous model outputs.

Page cleanup uses separable sliding-window extrema and rolling sums rather
than scanning each complete window at every pixel. It retains the original
reflected borders and even-window alignment. `scan(data:progress:)` optionally
reports the current processing stage through a synchronous Sendable callback;
callers should dispatch UI updates onto the main actor.

`NativeDetector` now owns the two-stage inference pipeline previously implemented in the smoke executable. Use `detect(pixels:width:height:confidenceThreshold:)` for already prepared grayscale float32 pixels. It validates normalized input, exported tensor shapes, and the padded input limit, returning unclipped boxes in detector-input pixels. `NativeDetector.maximumLongSide` is 2048 on iOS to bound inference memory, and 4096 on macOS. Both the page scanner and adaptive score scanner honor this limit; oversized page-scanner requests fail before image preparation.

Set `COPISTERIA_SCAN_DIAGNOSTICS=1` to save per-stage memory checkpoints in
`Caches/copisteria-scan-diagnostics/`. Logs are synchronized before inference
stages so memory-limit terminations can leave partial traces. The opt-in logger
does not change resolution limits. See [the 4096-pixel investigation](../../docs/4096_SCAN_DIAGNOSTICS.md)
for the confirmed iPhone memory kill and a controlled Mac comparison.

For imported images, `NativePageScanner` reuses both models and serializes scans in an actor. `PageImage` imports the first frame through ImageIO, applies EXIF rotation and mirroring, composites transparency on white, and renders grayscale pixels in `[0,1]`. The default long side is 2048; accepted scan sizes are multiples of 32 in 32…2048 on iOS or 32…4096 on macOS, with a minimum short side of 32. `PageImage.prepareLayout` independently supports source rasters up to 4096 on both platforms. ImageIO bounds the decoded thumbnail size before float conversion. Core Graphics resampling and grayscale conversion differ from Python/Pillow; the raw-pixel parity harness intentionally bypasses this step.

```swift
// Add the two detector models to the app bundle. Xcode compiles them to .mlmodelc.
let directory = Bundle.main.resourceURL!
// Loading/compiling models is synchronous; do it outside the main actor, once.
let scanner = try await Task.detached {
    try NativePageScanner(modelDirectory: directory)
}.value
// Supply the original image Data from PhotosPicker, or use scan(url:) for a file.
let scan = try await scanner.scan(data: imageData)
// scan.detections: classIndex, confidence, box (xyxy), and 71 attribute logits.
// Boxes use upright source-image pixels with a top-left origin.
// Use scan.sourceWidth/sourceHeight when scaling an upright image overlay.
```

`PageScan` also records the unpadded detector dimensions. Box mapping uses the actual scale of each axis after integer resizing; boxes remain unclipped, preserving upstream behavior. Class indices follow the exported `manifest.json`. The scanner uses CPU-only inference by default and accepts configurable Core ML compute units. It does not correct perspective, choose resolution from staff spacing, interpret music, or provide a camera UI. Pass a cropped, upright-looking document image from a document-camera flow when perspective correction is needed.

Exercise image import and both models on macOS:

```sh
swift run --scratch-path /private/tmp/sh-omr-swift-build copisteria-scan \
  /path/to/models /path/to/page.jpg /path/to/scan.json 1024
```

The JSON includes source/detector dimensions, an explicit coordinate-space label and detections in upright source coordinates. Unlike the raw-pixel smoke command, the input is an encoded image. All eight EXIF orientations, transparent input, source-coordinate mapping and invalid image/size handling are covered by tests. Actual camera behavior, performance and memory still need validation on an iPhone.
