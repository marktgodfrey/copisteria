import Foundation

/// One lyric token and its upright source-pixel bounds.
/// `box` is `[x1, y1, x2, y2]` with a top-left origin.
struct LyricTextBox: Codable, Sendable {
    let text: String
    let box: [Double]
    let confidence: Float
    var estimatedBounds: Bool = false
}

#if canImport(Vision) && canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO
import Vision

enum NativeLyricRecognitionError: Error, LocalizedError {
    case unreadableImage
    case invalidDimensions

    var errorDescription: String? {
        switch self {
        case .unreadableImage: "Could not decode the supplied image for lyric recognition."
        case .invalidDimensions: "The supplied image has invalid pixel dimensions or orientation."
        }
    }
}

enum NativeLyricRecognition {
    static func recognize(data: Data, regions: [[Double]]? = nil) throws -> [LyricTextBox] {
        try Page(data: data).recognize(regions: regions)
    }

    /// Reuses one decoded, upright raster and its full-page OCR results across
    /// multiple recognition requests for the same image.
    final class Page {
        private let image: CGImage
        private let width: Int
        private let height: Int
        private let scaleX: Double
        private let scaleY: Double
        private let fullRect: CGRect
        private var cachedFullPage: [LyricTextBox]?

        init(data: Data) throws {
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let rawWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let rawHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
                throw NativeLyricRecognitionError.unreadableImage
            }
            guard rawWidth > 0, rawHeight > 0 else { throw NativeLyricRecognitionError.invalidDimensions }

            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            guard (1...8).contains(orientation) else { throw NativeLyricRecognitionError.invalidDimensions }
            let swapsAxes = orientation >= 5
            let width = swapsAxes ? rawHeight : rawWidth
            let height = swapsAxes ? rawWidth : rawHeight

            // Apply EXIF rotation/mirroring without reducing the raster dimensions.
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(rawWidth, rawHeight),
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw NativeLyricRecognitionError.unreadableImage
            }

            let decodedWidth = image.width, decodedHeight = image.height
            let scaleX = Double(decodedWidth) / Double(width)
            let scaleY = Double(decodedHeight) / Double(height)
            self.image = image
            self.width = width
            self.height = height
            self.scaleX = scaleX
            self.scaleY = scaleY
            self.fullRect = CGRect(x: 0, y: 0, width: decodedWidth, height: decodedHeight)
        }

        func recognizeFullPage() throws -> [LyricTextBox] {
            try Task.checkCancellation()
            if let cachedFullPage { return cachedFullPage }
            let result = try NativeLyricRecognition.recognize(
                crop: image, decodedRect: fullRect, scaleX: scaleX, scaleY: scaleY
            )
            cachedFullPage = result
            return result
        }

        func recognize(regions: [[Double]]? = nil) throws -> [LyricTextBox] {
            try Task.checkCancellation()
            if regions == nil { return try recognizeFullPage() }

            // Full-page recognition can recover rows that a tight crop misses. Evaluate it
            // against every band, then choose the more useful set for that band.
            let fullPage = try recognizeFullPage()
            var bands: [(sourceRect: CGRect, regional: [LyricTextBox], fullPage: [LyricTextBox])] = []
            for region in regions ?? [] {
                try Task.checkCancellation()
                guard region.count == 4, region.allSatisfy(\.isFinite) else { continue }
                let sourceRect = CGRect(x: region[0], y: region[1],
                                        width: region[2] - region[0], height: region[3] - region[1])
                    .standardized.intersection(CGRect(x: 0, y: 0, width: width, height: height))
                guard !sourceRect.isNull, !sourceRect.isEmpty else { continue }
                let decodedRect = CGRect(x: sourceRect.minX * scaleX, y: sourceRect.minY * scaleY,
                                         width: sourceRect.width * scaleX, height: sourceRect.height * scaleY)
                    .integral.intersection(fullRect)
                guard !decodedRect.isNull, !decodedRect.isEmpty,
                      let crop = image.cropping(to: decodedRect) else { continue }
                let regional = try NativeLyricRecognition.recognize(crop: crop, decodedRect: decodedRect, scaleX: scaleX, scaleY: scaleY)
                let pageCandidates = fullPage.filter { box in
                    let centerX = (box.box[0] + box.box[2]) / 2
                    let centerY = (box.box[1] + box.box[3]) / 2
                    return sourceRect.contains(CGPoint(x: centerX, y: centerY))
                }
                bands.append((sourceRect, regional, pageCandidates))
            }

            var regionalHeights: [Double] = []
            for band in bands {
                for box in band.regional + band.fullPage where !box.estimatedBounds && NativeLyricRecognition.containsLetters(box.text) {
                    let height = box.box[3] - box.box[1]
                    if height.isFinite && height > 0 { regionalHeights.append(height) }
                }
            }
            regionalHeights.sort()
            let medianHeight: Double? = {
                guard !regionalHeights.isEmpty else { return nil }
                let middle = regionalHeights.count / 2
                return regionalHeights.count.isMultiple(of: 2)
                    ? (regionalHeights[middle - 1] + regionalHeights[middle]) / 2
                    : regionalHeights[middle]
            }()

            return bands.flatMap { band in
                guard let medianHeight else { return band.fullPage.isEmpty ? band.regional : band.fullPage }
                let maximumHeight = medianHeight * 1.7
                let regionalCount = NativeLyricRecognition.plausibleTokenCount(band.regional, maximumHeight: maximumHeight)
                let fullPageCount = NativeLyricRecognition.plausibleTokenCount(band.fullPage, maximumHeight: maximumHeight)
                return fullPageCount > regionalCount ? band.fullPage : band.regional
            }
        }
    }

    fileprivate static func recognize(crop: CGImage, decodedRect: CGRect,
                                  scaleX: Double, scaleY: Double) throws -> [LyricTextBox] {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.003
        try VNImageRequestHandler(cgImage: crop, orientation: .up).perform([request])
        try Task.checkCancellation()

        var output: [LyricTextBox] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let value = candidate.string as NSString
            let matches = try NSRegularExpression(pattern: #"\S+"#)
                .matches(in: candidate.string, range: NSRange(location: 0, length: value.length))
            var tokens: [(text: String, rect: CGRect?)] = []
            for match in matches {
                let token = value.substring(with: match.range)
                guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                var rect: CGRect?
                if let range = Range(match.range, in: candidate.string),
                   let wordBox = try? candidate.boundingBox(for: range) {
                    rect = wordBox.boundingBox
                }
                tokens.append((token, rect))
            }
            guard !tokens.isEmpty else { continue }

            // A failed word-range lookup falls back once for the whole line.
            if tokens.contains(where: { $0.rect == nil }) {
                let box = sourcePixelBox(observation.boundingBox, crop: decodedRect,
                                         scaleX: scaleX, scaleY: scaleY,
                                         cropWidth: crop.width, cropHeight: crop.height)
                output.append(LyricTextBox(text: candidate.string, box: box,
                                           confidence: candidate.confidence, estimatedBounds: true))
            } else {
                for token in tokens {
                    guard let rect = token.rect else { continue }
                    let box = sourcePixelBox(rect, crop: decodedRect,
                                             scaleX: scaleX, scaleY: scaleY,
                                             cropWidth: crop.width, cropHeight: crop.height)
                    output.append(LyricTextBox(text: token.text, box: box, confidence: candidate.confidence))
                }
            }
        }
        return output
    }

    fileprivate static func containsLetters(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }

    fileprivate static func plausibleTokenCount(_ boxes: [LyricTextBox], maximumHeight: Double) -> Int {
        boxes.reduce(0) { count, box in
            let height = box.box[3] - box.box[1]
            guard height.isFinite, height > 0, height <= maximumHeight else { return count }
            return count + box.text.split(whereSeparator: \.isWhitespace).filter {
                containsLetters(String($0))
            }.count
        }
    }

    private static func sourcePixelBox(_ rect: CGRect, crop: CGRect, scaleX: Double, scaleY: Double,
                                       cropWidth: Int, cropHeight: Int) -> [Double] {
        let left = Double(crop.minX) + Double(rect.minX) * Double(cropWidth)
        let right = Double(crop.minX) + Double(rect.maxX) * Double(cropWidth)
        let top = Double(crop.minY) + (1.0 - Double(rect.maxY)) * Double(cropHeight)
        let bottom = Double(crop.minY) + (1.0 - Double(rect.minY)) * Double(cropHeight)
        return [left / scaleX, top / scaleY, right / scaleX, bottom / scaleY]
    }
}
#endif
