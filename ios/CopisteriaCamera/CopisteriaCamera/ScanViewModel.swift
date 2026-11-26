import AVFoundation
import CopisteriaNative
import Foundation
import ImageIO
import Observation
import UIKit
import VisionKit

struct ScanAlert: Identifiable {
    let id = UUID()
    let message: String
    var offersSettings = false
}

struct SymbolCount: Identifiable {
    let name: String
    let count: Int
    var id: String { name }
}

struct ImageCropRequest: Identifiable {
    let id = UUID()
    let image: UIImage
    let label: String
    var selection = CGRect(x: 0, y: 0, width: 1, height: 1)
}

@MainActor @Observable
final class ScanViewModel {
    var image: UIImage?
    var result: PageScan?
    var isBusy = false
    var isCameraPresented = false
    var cropRequest: ImageCropRequest?
    var alert: ScanAlert?
    var status = "Ready to scan a page"
    var elapsedSeconds: Double?
    var exportURL: URL?
    var longSide = 2048
    var showBoxes = true
    var minimumConfidence = 0.25
    private(set) var scoreStage: ScoreScanStage?
    private(set) var counts: [SymbolCount] = []
    private(set) var classNames: [String] = []
    private var scannerTask: Task<NativePageScanner, Error>?
    private var scoreScannerTask: Task<NativeScoreScanner, Error>?
    // Keep successful and in-flight work while the same scanned page is open.
    private var scoreTask: Task<SacredHarpScan, Error>?
    private var inputRevision = UUID()
    private var inputData: Data?
    private var inputLabel = ""
    private var cropSource: ImageCropRequest?

    init() {
        struct Manifest: Decodable {
            struct Detector: Decodable { let classes: [String] }
            let detector: Detector
        }
        if let url = Bundle.main.url(forResource: "manifest", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let manifest = try? JSONDecoder().decode(Manifest.self, from: data) {
            classNames = manifest.detector.classes
        }
    }

    var visibleDetections: [Detection] {
        result?.detections.filter { Double($0.confidence) >= minimumConfidence } ?? []
    }

    var canUseCamera: Bool { VNDocumentCameraViewController.isSupported }
    var canRescan: Bool { inputData != nil && !isBusy }
    var canCrop: Bool { cropSource != nil && !isBusy }

    func className(_ index: Int) -> String {
        classNames.indices.contains(index) ? classNames[index] : "class_\(index)"
    }

    func requestCamera() async {
        guard !isBusy else { return }
        guard canUseCamera else {
            alert = ScanAlert(message: "Document scanning requires a supported iPhone or iPad. Use the sample or import a photo here.")
            return
        }
        let authorized: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: authorized = true
        case .notDetermined: authorized = await AVCaptureDevice.requestAccess(for: .video)
        default: authorized = false
        }
        if authorized { isCameraPresented = true }
        else {
            alert = ScanAlert(message: "Allow Camera access in Settings to photograph a score. You can also import a photo.", offersSettings: true)
        }
    }

    func acceptCameraImage(_ captured: UIImage) {
        guard !isBusy else { return }
        // UIImage drawing applies orientation, producing matching upright display and scan pixels.
        // Bound the retained preview to 4096 pixels so repeated camera tests do not retain full camera buffers.
        let pixelSize = CGSize(width: captured.size.width * captured.scale, height: captured.size.height * captured.scale)
        let scale = min(1, 4096 / max(pixelSize.width, pixelSize.height))
        let size = CGSize(width: max(1, (pixelSize.width * scale).rounded()),
                          height: max(1, (pixelSize.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let upright = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            captured.draw(in: CGRect(origin: .zero, size: size))
        }
        cropRequest = ImageCropRequest(image: upright, label: "Camera")
    }

    func preparePhoto(data: Data) {
        guard !isBusy else { return }
        guard let image = Self.uprightPreview(data: data) else {
            showError("The selected image could not be decoded.")
            return
        }
        cropRequest = ImageCropRequest(image: image, label: "Photo library")
    }

    func editCrop() {
        guard canCrop, let source = cropSource else { return }
        cropRequest = ImageCropRequest(image: source.image, label: source.label, selection: source.selection)
    }

    func applyCrop(_ selection: CGRect, request: ImageCropRequest) async {
        guard !isBusy, cropRequest?.id == request.id, let original = request.image.cgImage else { return }
        let bounds = CGRect(x: 0, y: 0, width: original.width, height: original.height)
        guard [selection.minX, selection.minY, selection.width, selection.height].allSatisfy(\.isFinite),
              selection.width > 0, selection.height > 0 else { return }
        let pixels = CGRect(x: selection.minX * bounds.width, y: selection.minY * bounds.height,
                            width: selection.width * bounds.width, height: selection.height * bounds.height)
            .integral.intersection(bounds)
        guard pixels.width >= 1, pixels.height >= 1,
              let cropped = original.cropping(to: pixels),
              let data = UIImage(cgImage: cropped).pngData() else {
            showError("The selected area could not be prepared for scanning.")
            return
        }
        // Always edit against the retained original, so Reset can restore excluded music.
        cropSource = ImageCropRequest(image: request.image, label: request.label,
                                      selection: CGRect(x: pixels.minX / bounds.width, y: pixels.minY / bounds.height,
                                                        width: pixels.width / bounds.width, height: pixels.height / bounds.height))
        cropRequest = nil
        await scan(data: data, label: request.label)
    }

    private static func uprightPreview(data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    func loadSample() async {
        guard !isBusy else { return }
        guard let url = Bundle.main.url(forResource: "SamplePage", withExtension: "jpg") else {
            showError("The bundled sample image is missing. Check the app's resource build phase.")
            return
        }
        do {
            let data = try Data(contentsOf: url)
            if let image = Self.uprightPreview(data: data) {
                cropSource = ImageCropRequest(image: image, label: "Bundled sample")
            }
            await scan(data: data, label: "Bundled sample")
        }
        catch { showError(error.localizedDescription) }
    }

    func rescan() async {
        guard let inputData else { return }
        await scan(data: inputData, label: inputLabel)
    }

    func scan(data: Data, label: String) async {
        guard !isBusy else { return }
        guard let preview = UIImage(data: data), preview.size.width > 0, preview.size.height > 0 else {
            showError("The selected image could not be decoded.")
            return
        }
        isBusy = true
        defer { isBusy = false }
        image = preview
        scoreTask?.cancel()
        scoreTask = nil
        inputRevision = UUID()
        inputData = data
        inputLabel = label
        result = nil
        counts = []
        elapsedSeconds = nil
        if let exportURL { try? FileManager.default.removeItem(at: exportURL) }
        exportURL = nil
        status = scannerTask == nil ? "Loading Core ML models…" : "Scanning page…"
        let started = ContinuousClock.now
        do {
            let scanner = try await loadScanner()
            status = "Scanning page…"
            let scan = try await scanner.scan(data: data, longSide: longSide)
            let duration = started.duration(to: .now)
            let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
            result = scan
            elapsedSeconds = seconds
            let grouped = Dictionary(grouping: scan.detections) { className($0.classIndex) }
            counts = grouped.map { SymbolCount(name: $0.key, count: $0.value.count) }
                .sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
            status = "\(scan.detections.count) symbols detected"
            do { exportURL = try export(scan, seconds: seconds, label: label) }
            catch { alert = ScanAlert(message: "The scan succeeded, but its JSON report could not be saved: \(error.localizedDescription)") }
        } catch {
            status = "Scan failed"
            showError(error.localizedDescription)
        }
    }

    func showError(_ message: String) { alert = ScanAlert(message: message) }

    func sacredHarpScore() async throws -> SacredHarpScan {
        try Task.checkCancellation()
        guard let inputData, result != nil else {
            throw NSError(domain: "CopisteriaCamera", code: 2, userInfo: [NSLocalizedDescriptionKey: "Scan a page before creating its Sacred Harp version."])
        }
        let revision = inputRevision
        if let scoreTask {
            let score = try await scoreTask.value
            try Task.checkCancellation()
            return score
        }
        if scoreScannerTask == nil {
            guard let directory = Bundle.main.resourceURL else {
                throw NSError(domain: "CopisteriaCamera", code: 1, userInfo: [NSLocalizedDescriptionKey: "The app's model resources are missing."])
            }
            scoreScannerTask = Task.detached(priority: .userInitiated) { try NativeScoreScanner(modelDirectory: directory) }
        }
        let loading = scoreScannerTask!
        scoreStage = nil
        let task = Task {
            do {
                let scanner: NativeScoreScanner
                do { scanner = try await loading.value }
                catch {
                    if self.inputRevision == revision { self.scoreScannerTask = nil }
                    throw error
                }
                try Task.checkCancellation()
                let score = try await scanner.scan(data: inputData) { stage in
                    Task { @MainActor in
                        guard self.inputRevision == revision else { return }
                        self.scoreStage = stage
                    }
                }
                try Task.checkCancellation()
                return score
            } catch {
                if self.inputRevision == revision { self.scoreTask = nil }
                throw error
            }
        }
        scoreTask = task
        // Leaving the view cancels this caller, while shared work can finish and
        // be reused on return. Starting a new scan cancels and invalidates it.
        let score = try await task.value
        try Task.checkCancellation()
        return score
    }

    private func loadScanner() async throws -> NativePageScanner {
        if let scannerTask { return try await scannerTask.value }
        guard let directory = Bundle.main.resourceURL else {
            throw NSError(domain: "CopisteriaCamera", code: 1, userInfo: [NSLocalizedDescriptionKey: "The app's model resource directory is missing."])
        }
        // NativePageScanner initialization compiles/loads models synchronously; keep it off the UI actor.
        let task = Task.detached(priority: .userInitiated) {
            try NativePageScanner(modelDirectory: directory)
        }
        scannerTask = task
        do { return try await task.value }
        catch { scannerTask = nil; throw error }
    }

    private func export(_ scan: PageScan, seconds: Double, label: String) throws -> URL {
        let report: [String: Any] = [
            "coordinateSpace": "upright-source-pixels-top-left",
            "source": label, "computeUnits": "CPU_ONLY", "elapsedSecondsIncludingFirstModelLoad": seconds,
            "sourceWidth": scan.sourceWidth, "sourceHeight": scan.sourceHeight,
            "detectorWidth": scan.detectorWidth, "detectorHeight": scan.detectorHeight,
            "detections": scan.detections.map {
                ["classIndex": $0.classIndex, "className": className($0.classIndex), "score": $0.confidence,
                 "box": $0.box, "attributes": $0.attributeLogits] as [String: Any]
            },
        ]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("copisteria-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
        return url
    }
}
