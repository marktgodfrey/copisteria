import Foundation

#if canImport(CoreML) && canImport(ImageIO) && canImport(CoreGraphics)
import CoreML

public enum ScoreScanStage: Sendable {
    case preparingImage, detectingSymbols, readingMusic, recognizingLyrics, arrangingScore
}

public struct SacredHarpScan: Sendable {
    public let title: String?
    public let musicXML: String
    public let transcription: String
    public let arrangementReport: String
    public let detections: Int
    public let staves: Int
    public let systems: Int
    public let detectorLongSide: Int
    public let elapsedSeconds: Double
    /// Wall-clock seconds per processing stage, excluding model initialization.
    public let stageTimings: [String: Double]
    public let lyricSyllables: Int
    public let lyricsNeedingReview: Int
    public let lyricRecognitionIssue: String?
}

/// Owns the detector and evidence models for the entire on-device reading pipeline.
/// Model inference and the Swift geometry / musical decoder run on this actor,
/// never the UI actor. No network or Python runtime is used.
public actor NativeScoreScanner {
    private let detector: NativeDetector
    private let evidence: NativeEvidenceReader
    private let vocabulary: DetectorVocabulary

    public init(modelDirectory: URL, computeUnits: MLComputeUnits = .cpuOnly) throws {
        struct Manifest: Decodable { let detector: DetectorVocabulary }
        vocabulary = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: modelDirectory.appendingPathComponent("manifest.json"))).detector
        detector = try NativeDetector(modelDirectory: modelDirectory, computeUnits: computeUnits)
        evidence = try NativeEvidenceReader(directory: modelDirectory, computeUnits: computeUnits)
    }

    public func scan(data: Data, progress: (@Sendable (ScoreScanStage) -> Void)? = nil) throws -> SacredHarpScan {
        let started = ContinuousClock.now
        var checkpoint = started
        var timings: [String: Double] = [:]
        func finishStage(_ name: String) {
            let now = ContinuousClock.now
            let duration = checkpoint.duration(to: now)
            timings[name] = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
            checkpoint = now
        }
        try Task.checkCancellation()
        progress?(.preparingImage)
        let first = try PageImage.prepare(data: data, longSide: 2048)
        // Staff geometry uses a separate high-resolution raster; detector resizing
        // follows detect.imgsz_for instead of the Scan view's comparison slider.
        let layoutPage = try PageImage.prepareLayout(data: data)
        let detectedStaffs = StaffGeometry.find(in: layoutPage)
        let spaces = detectedStaffs.map(\.spacing).sorted()
        let inkSpace = spaces.isEmpty ? 0 : spaces[spaces.count / 2]
        finishStage("imagePreparation")
        progress?(.detectingSymbols)
        var detections = try detect(first)
        finishStage("initialDetection")
        let heights = detections.filter { vocabulary.classes.indices.contains($0.classIndex) && vocabulary.classes[$0.classIndex] == "measure" && $0.confidence >= 0.5 }
            .map { Double($0.box[3] - $0.box[1]) }.sorted()
        let boxSpace = heights.isEmpty ? 0 : heights[heights.count / 2] / 4
        let space = inkSpace <= 0 || (boxSpace > 0 && abs(inkSpace / boxSpace - 1) > 0.25) ? boxSpace : inkSpace
        let size = Self.detectorSize(staffSpace: space, longSide: max(first.sourceWidth, first.sourceHeight))
        if size != 2048 {
            try Task.checkCancellation()
            detections = try detect(PageImage.prepare(data: data, longSide: size))
        }
        finishStage("adaptiveDetection")
        progress?(.readingMusic)
        let reading = try read(detections: detections, page: layoutPage)
        finishStage("musicReading")
        guard !reading.tok.isEmpty else { throw NativeScoreError("No music could be read on this page. Try a clearer, straight-on scan of one tune.") }
        try Task.checkCancellation()
        var text: [LyricTextBox] = []
        progress?(.recognizingLyrics)
        var lyricRecognitionIssue: String?
        var ocrPage: NativeLyricRecognition.Page?
        do {
            let page = try NativeLyricRecognition.Page(data: data)
            ocrPage = page
            text = try page.recognize(regions: NativeLyricAlignment.lyricRegions(in: reading.layout, clefs: NativeLyricAlignment.staffClefs(in: reading)))
        }
        catch is CancellationError { throw CancellationError() }
        catch { lyricRecognitionIssue = error.localizedDescription }
        finishStage("lyricsOCR")
        try Task.checkCancellation()
        var title: String?
        do {
            let page = try ocrPage ?? NativeLyricRecognition.Page(data: data)
            let titleBoxes = try page.recognizeFullPage()
            title = NativeSongTitle.select(from: titleBoxes, firstStaffY: reading.layout.staves.map(\.y0).min() ?? 0)
        } catch is CancellationError { throw CancellationError() }
        catch { title = nil }
        finishStage("titleSelection")
        try Task.checkCancellation()
        let written = try NativeScoreWriter.writeWithLyrics(reading, text: text)
        let transcription = NativeSongTitle.addingWorkTitle(title, to: written.musicXML)
        finishStage("musicXMLWriting")
        progress?(.arrangingScore)
        let arranged = try NativeSingingArrangement.arrange(transcription)
        finishStage("arrangement")
        var report = try JSONSerialization.jsonObject(with: Data(arranged.report.utf8)) as? [String: Any] ?? [:]
        var lyricReport = try JSONSerialization.jsonObject(with: JSONEncoder().encode(written.lyrics)) as? [String: Any] ?? [:]
        lyricReport["recognitionStatus"] = lyricRecognitionIssue == nil ? "completed" : "failed"
        lyricReport["recognitionIssue"] = lyricRecognitionIssue
        report["lyrics"] = lyricReport
        report["title"] = title
        report["performance"] = ["stageSeconds": timings, "excludesModelLoading": true] as [String: Any]
        let reportData = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        let duration = started.duration(to: .now)
        return SacredHarpScan(title: title, musicXML: arranged.musicXML, transcription: transcription,
                              arrangementReport: String(decoding: reportData, as: UTF8.self), detections: detections.count,
                              staves: reading.layout.staves.count, systems: reading.layout.systems.count,
                              detectorLongSide: size,
                              elapsedSeconds: Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18,
                              stageTimings: timings,
                              lyricSyllables: written.lyrics.placements.count,
                              lyricsNeedingReview: written.lyrics.review.count,
                              lyricRecognitionIssue: lyricRecognitionIssue)
    }

    private func detect(_ page: PreparedPage) throws -> [Detection] {
        try detector.detect(pixels: page.pixels, width: page.width, height: page.height).map(page.sourceDetection)
    }

    /// Kept separate to support parity checks with Python's saved detections.
    func read(detections: [Detection], page: PreparedPage) throws -> ScoreReading {
        let layout = NativeScoreFront.build(detections: detections, vocabulary: vocabulary, page: page)
        guard !layout.staves.isEmpty, !layout.systems.isEmpty else {
            throw NativeScoreError("The scan did not yield a usable staff layout. Try a straight, well-lit image of the score.")
        }
        var reading = try evidence.read(layout: layout, detectorVocabulary: vocabulary)
        let cuts = NativeScoreRevision.missedBarLines(reading, page: page)
        if !cuts.isEmpty {
            try Task.checkCancellation()
            let revised = NativeScoreFront.build(detections: detections, vocabulary: vocabulary, page: page, cuts: cuts)
            reading = try evidence.read(layout: revised, detectorVocabulary: vocabulary)
        }
        return reading
    }

    static func detectorSize(staffSpace: Double, longSide: Int, maximumLongSide: Int = NativeDetector.maximumLongSide) -> Int {
        guard staffSpace > 0, staffSpace.isFinite else { return 2048 }
        let target = (Double(longSide) * 10.6 / staffSpace / 32).rounded(.toNearestOrEven) * 32
        // Clamp before converting to Int, including extremely small staff spacing.
        return Int(min(Double(maximumLongSide), max(640, target)))
    }
}
#endif
