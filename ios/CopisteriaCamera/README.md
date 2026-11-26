# FaSoLaMifier

*I once was round, but now I’m shaped.*

An iOS 18+ SwiftUI app that captures one sheet-music page with the iPhone/iPad
camera and runs the native Copisteria Core ML analysis locally. After a scan,
tap **FaSoLaMify** to read, arrange and engrave a four-shape Sacred Harp draft.
The Sacred Harp view opens in landscape with one complete four-staff system
per screen. Scroll vertically to the next system. Part-name labels are hidden
at the start of the staves. MusicXML sharing, the analysis report and score
details are available in a compact header. The song title uses Optima, and
the reduced header and page padding leave more height for larger music and lyrics.
The navigation title comes from the heading recognized above the first staff
in the original scan; an unreadable heading falls back to **Untitled song**.
Systems reflow to use the width available after fitting all four staves to the
screen height, with a compact **1 of 5** style counter.

Open `CopisteriaCamera.xcodeproj` in Xcode, select the **CopisteriaCamera** scheme,
and select your iPhone as the run destination. In the app target's
**Signing & Capabilities**, select your development team (and change the bundle
identifier if needed), then build and run. The project deliberately has no
developer team or signing identity committed.

The scheme's normal **Run** action uses **Release**, including optimized native
image processing and engraving dependencies. This matters for camera-sized
pages: an unoptimized Debug build can spend tens of seconds in raster cleanup.
Choose **Debug** in **Edit Scheme → Run → Info** when stepping through code;
the Test action still uses Debug by default.

Tap **Scan with camera**, allow camera access, capture a single page, and tap
**Save** in Apple's document-camera UI. A crop editor opens before recognition:
drag the corners to keep only the desired music, or drag inside the selection
to move it. Include the heading and lyrics if you want them recognized. Tap
**Scan** to recognize the selected area, or **Cancel** to keep the current result.
The app scans the selected area and
shows its symbol boxes, count, class frequencies, and elapsed time. The document
camera uses [VisionKit's document-scanning controller](https://developer.apple.com/documentation/visionkit/vndocumentcameraviewcontroller).
The app accepts exactly one page per scan. VisionKit's interface still allows
capturing extra pages; saving multiple pages asks you to retry with one page
and keeps the current result. Canceling also keeps the current result.
If permission was denied, the app offers a
link to its Settings page.

**Import photo** uses the system Photos picker followed by the same crop editor.
Use **Crop image** on an existing scan (including the sample) to adjust its crop
and scan again. **Reset** restores the full original image, even after a crop
has been scanned. Resolution rescans, recognition, lyrics and exported coordinates
all use the selected area. Camera and imported images are normalized upright
and bounded to a 4096-pixel long side before cropping.
**Try sample** runs the same
inference pipeline with a bundled image, including on the simulator, where
camera capture is unavailable. The sample is a copy of the existing
local `examples/0120=117.jpg`; its source is retained outside this app.

Symbol scans default to a 2048-pixel long side. Choose 1024, 1536, or 2048
pixels, then use **Rescan at this resolution** to compare results and time on
the same image. Detector inference is capped at 2048 pixels on iOS: the full
model's large intermediate tensors at 4096 can exhaust device memory.
**FaSoLaMify** independently chooses its detector resolution from staff spacing,
with the same 2048-pixel cap. Source images and staff-layout rasters retain their
separate 4096-pixel limit. Models load once and are reused.
The first timing includes model loading; all runs include image preparation and
CPU-only Core ML inference. Camera previews are normalized to upright pixels
and capped at a 4096-pixel long side before being retained by the app.

Reopening **FaSoLaMify** for the current scan reuses its completed score or an
in-progress reading. A new scan, crop scan, or rescan invalidates that cache;
failed readings can be retried. The shared reading may finish after navigating
back, so returning can reuse it. The Analysis export includes processing-stage
timings under `performance.stageSeconds`, excluding model loading and display
layout.

During recognition, the score screen shows the current stage (loading the
reader, preparing the page, finding symbols, reading music, reading lyrics,
arranging, or preparing the display). MusicXML parsing runs away from the UI
actor so navigation and the progress indicator stay responsive.

Use **Overlay confidence** to filter visible boxes, or turn them off. This does
not change the detector's 5% cutoff or the complete **Share detection JSON**
report. Reports include named classes, confidence, xyxy boxes, 71 attribute
logits, image dimensions, and time. Coordinates start at the top left of the
upright image shown in the app; boxes in the report remain unclipped.

The default export uses the full 28.7M-parameter copista-28m detector and the
2.03M-parameter evidence model (about 30.7M parameters total), in float32.
The three packages occupy about 117.4 MiB before Xcode compilation.

The project links the adjacent `../CopisteriaNative` Swift package and compiles
these existing model packages into its app bundle:

```text
../../out/coreml/DetectorBackbone.mlpackage
../../out/coreml/DetectorVerifier.mlpackage
../../out/coreml/Evidence.mlpackage
../../out/coreml/manifest.json
```

No Python, model download or server is used. The app links
[swift-sheet-music](https://github.com/jiyimeta/swift-sheet-music), pinned in
`Package.resolved`, to engrave MusicXML with its bundled Bravura font. Its native
fa/so/la/mi glyphs support filled and hollow notes and both fa orientations.
The generated Core ML files are ignored by Git and must exist before building;
see [the export instructions](../../docs/IOS_EXPERIMENT.md) if they need to be
regenerated. **FaSoLaMify** runs the evidence model, staff/rhythm decoder and
Sacred Harp arrangement locally, then displays and shares four-shape MusicXML.

Lyrics use Apple's Vision text recognition on the upright source image, cropped
to the text bands below detected staves. The writer associates rows with verses
and aligns syllables with surviving notes in horizontal order. Shared note
positions retain the lyrics when separated into singing parts. Explicit hyphens,
underscores and tied continuations become MusicXML syllabic/extension elements.

The lyric count and review count appear above the engraving. **Analysis** includes
a `lyrics` section with source-coordinate boxes, OCR confidence, matched note
symbols, and reasons for omitted or estimated matches. Low-confidence text and
ambiguous positions are omitted; positions estimated within a hyphenated OCR word
are engraved and flagged for review. OCR errors are shown without discarding the
music. Scan quality, archaic spelling, verse order and syllable alignment still
need review. There is no in-app lyric editor yet.

Unsigned device build from the repository root:

```sh
xcodebuild -project ios/CopisteriaCamera/CopisteriaCamera.xcodeproj \
  -scheme CopisteriaCamera -destination 'generic/platform=iOS' \
  -derivedDataPath /private/tmp/copisteria-camera-device \
  CODE_SIGNING_ALLOWED=NO build
```

This verifies compilation, not installation on an iPhone. To run the simulator
UI smoke tests, select an available iPhone simulator in Xcode and choose
**Product → Test**. `CameraSmokeTests` checks the real detector and the full
**Try sample → FaSoLaMify → engraving → back** flow, including MusicXML sharing.
Screenshots are retained in the test results. The camera, permission prompts, perspective
correction, device memory, and device latency need a physical iPhone test.

The larger-model upgrade passed numerical export checks, native/PyTorch
detector parity on the bundled sample (431 matching detections at a 1024-pixel
long side), and an unsigned arm64 iPhone Release build. The built app's
manifest matches the verified 28.7M export. Physical-device latency and memory
usage for this larger model still need measurement.

Previously validated with the smaller detector and Xcode 26.6: the unsigned arm64 iPhone build succeeded, and the
iPhone 17 Pro / iOS 26.5 simulator UI test passed. The bundled page returned 433
detections at a 1024-pixel long side; this is an execution check, not a
transcription-accuracy score. The screenshot was inspected for overlay alignment.

The upstream Apache license and notice remain at the repository root. Preserve
them with distributed builds and model artifacts.
