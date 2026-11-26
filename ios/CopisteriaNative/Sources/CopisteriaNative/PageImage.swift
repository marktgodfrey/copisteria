import Foundation

/// Pixels and geometry for one upright page. Coordinates have their origin at the top left.
public struct PreparedPage: Sendable {
    public let pixels: [Float]
    public let width: Int
    public let height: Int
    public let sourceWidth: Int
    public let sourceHeight: Int

    /// Map an unclipped detector box into the orientation-corrected source image.
    /// Each axis uses its actual resize ratio, including integer rounding.
    public func sourceDetection(_ detection: Detection) -> Detection {
        var result = detection
        let sx = Float(sourceWidth) / Float(width), sy = Float(sourceHeight) / Float(height)
        result.box = detection.box.enumerated().map { $0.element * ($0.offset.isMultiple(of: 2) ? sx : sy) }
        return result
    }
}

#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO

public enum PageImageError: Error, LocalizedError {
    case invalidLongSide, unreadableImage, invalidDimensions, renderingFailed

    public var errorDescription: String? {
        switch self {
        case .invalidLongSide: "Image long side must be a multiple of 32 in 32...4096."
        case .unreadableImage: "Could not decode the first image in the supplied page."
        case .invalidDimensions: "The image does not have valid pixel dimensions or orientation."
        case .renderingFailed: "Could not render the page as grayscale pixels."
        }
    }
}

/// Import the first frame of an ImageIO-supported image (for example JPEG, PNG or HEIC).
/// EXIF rotation and mirroring are applied before resizing. No perspective correction is applied.
public enum PageImage {
    public static func prepare(url: URL, longSide: Int = 2048) throws -> PreparedPage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw PageImageError.unreadableImage }
        return try prepare(source: source, longSide: longSide)
    }

    public static func prepare(data: Data, longSide: Int = 2048) throws -> PreparedPage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw PageImageError.unreadableImage }
        return try prepare(source: source, longSide: longSide)
    }

    /// Preserve the scan's raster for layout, independently of model grid sizing.
    /// Very large imports are bounded to the same 4096-pixel limit as camera capture.
    public static func prepareLayout(data: Data) throws -> PreparedPage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            throw PageImageError.unreadableImage
        }
        return try prepare(source: source, longSide: min(4096, max(width, height)), gridRequired: false)
    }

    private static func prepare(source: CGImageSource, longSide: Int, gridRequired: Bool = true) throws -> PreparedPage {
        guard (1...4096).contains(longSide), !gridRequired || (longSide >= 32 && longSide.isMultiple(of: 32)) else { throw PageImageError.invalidLongSide }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let rawHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              rawWidth > 0, rawHeight > 0 else { throw PageImageError.invalidDimensions }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        guard (1...8).contains(orientation) else { throw PageImageError.invalidDimensions }
        let swapsAxes = orientation >= 5
        let sourceWidth = swapsAxes ? rawHeight : rawWidth
        let sourceHeight = swapsAxes ? rawWidth : rawHeight
        let scale = Double(longSide) / Double(max(sourceWidth, sourceHeight))
        let width = max(gridRequired ? 32 : 1, Int((Double(sourceWidth) * scale).rounded(.toNearestOrEven)))
        let height = max(gridRequired ? 32 : 1, Int((Double(sourceHeight) * scale).rounded(.toNearestOrEven)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        // ImageIO downsamples during decode, avoiding a full-resolution float camera buffer.
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PageImageError.unreadableImage
        }
        var bytes = [UInt8](repeating: 255, count: width * height)
        try bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw PageImageError.renderingFailed
            }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return PreparedPage(pixels: bytes.map { Float($0) / 255 }, width: width, height: height,
                            sourceWidth: sourceWidth, sourceHeight: sourceHeight)
    }
}
#endif
