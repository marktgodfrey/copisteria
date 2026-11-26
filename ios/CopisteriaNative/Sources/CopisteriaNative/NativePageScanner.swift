import Foundation

#if canImport(CoreML) && canImport(ImageIO) && canImport(CoreGraphics)
import CoreML

public struct PageScan: Sendable {
    public let sourceWidth: Int
    public let sourceHeight: Int
    public let detectorWidth: Int
    public let detectorHeight: Int
    /// Unclipped xyxy boxes in upright source-image pixels; class indices follow manifest.json.
    public let detections: [Detection]
}

/// Owns and reuses both detector models. Actor isolation serializes scans away from the UI actor.
/// This scans notation symbols; staff layout and musical interpretation are separate stages.
public actor NativePageScanner {
    private let detector: NativeDetector

    /// Load once from a directory containing the exported detector models.
    /// Initialization and model compilation can be expensive; initialize off the main actor.
    public init(modelDirectory: URL, computeUnits: MLComputeUnits = .cpuOnly) throws {
        detector = try NativeDetector(modelDirectory: modelDirectory, computeUnits: computeUnits)
    }

    public func scan(url: URL, longSide: Int = 2048, confidenceThreshold: Float = 0.05) throws -> PageScan {
        try NativeDetector.validateImageSize(width: longSide, height: longSide)
        return try scan(PageImage.prepare(url: url, longSide: longSide), confidenceThreshold: confidenceThreshold)
    }

    public func scan(data: Data, longSide: Int = 2048, confidenceThreshold: Float = 0.05) throws -> PageScan {
        try NativeDetector.validateImageSize(width: longSide, height: longSide)
        return try scan(PageImage.prepare(data: data, longSide: longSide), confidenceThreshold: confidenceThreshold)
    }

    private func scan(_ page: PreparedPage, confidenceThreshold: Float) throws -> PageScan {
        let detections = try detector.detect(pixels: page.pixels, width: page.width, height: page.height,
                                             confidenceThreshold: confidenceThreshold)
        return PageScan(sourceWidth: page.sourceWidth, sourceHeight: page.sourceHeight,
                        detectorWidth: page.width, detectorHeight: page.height,
                        detections: detections.map(page.sourceDetection))
    }
}
#endif
