import XCTest
@testable import CopisteriaNative

#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO

final class PageImageTests: XCTestCase {
    // Six distinct grayscale blocks, arranged top to bottom as [0,40; 80,120; 160,200].
    private func fixture(orientation: Int = 1) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 64 * 96)
        for y in 0..<96 { for x in 0..<64 { bytes[y * 64 + x] = UInt8((y / 32 * 2 + x / 32) * 40) } }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(width: 64, height: 96, bitsPerComponent: 8, bitsPerPixel: 8,
                                         bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testAllEXIFRotationsAndMirrorsHaveUprightTopLeftPixels() throws {
        let expected: [[Int]] = [
            [0, 40, 80, 120, 160, 200], [40, 0, 120, 80, 200, 160],
            [200, 160, 120, 80, 40, 0], [160, 200, 80, 120, 0, 40],
            [0, 80, 160, 40, 120, 200], [160, 80, 0, 200, 120, 40],
            [200, 120, 40, 160, 80, 0], [40, 120, 200, 0, 80, 160],
        ]
        for orientation in 1...8 {
            let page = try PageImage.prepare(data: fixture(orientation: orientation), longSide: 96)
            let rotated = orientation >= 5
            XCTAssertEqual(page.sourceWidth, rotated ? 96 : 64)
            XCTAssertEqual(page.sourceHeight, rotated ? 64 : 96)
            XCTAssertEqual(page.width, page.sourceWidth)
            XCTAssertEqual(page.height, page.sourceHeight)
            let columns = rotated ? 3 : 2, rows = rotated ? 2 : 3
            var values: [Int] = []
            for row in 0..<rows { for column in 0..<columns {
                values.append(Int((page.pixels[(row * 32 + 16) * page.width + column * 32 + 16] * 255).rounded()))
            } }
            for (actual, wanted) in zip(values, expected[orientation - 1]) {
                XCTAssertEqual(actual, wanted, accuracy: 2, "EXIF orientation \(orientation)")
            }
        }
    }

    func testResizeAndSourceBoxesUseActualAxisRatios() throws {
        let page = try PageImage.prepare(data: fixture(), longSide: 32)
        XCTAssertEqual(page.width, 32)
        XCTAssertEqual(page.height, 32) // Minimum short side matches the detector contract.
        XCTAssertEqual(page.pixels.count, 1024)
        XCTAssertTrue(page.pixels.allSatisfy { $0.isFinite && (0...1).contains($0) })
        let detection = Detection(classIndex: 4, confidence: 0.9, box: [-1, 2, 32, 33], attributeLogits: [1])
        let mapped = page.sourceDetection(detection)
        XCTAssertEqual(mapped.box, [-2, 6, 64, 99])
        XCTAssertEqual(mapped.attributeLogits, [1])
        XCTAssertEqual(mapped.classIndex, 4)
        XCTAssertEqual(mapped.confidence, 0.9)
    }

    func testTransparentPixelsAreCompositedOnWhite() throws {
        let bytes = Data([0, 0, 0, 0, 0, 0, 0, 255])
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let image = try XCTUnwrap(CGImage(width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let page = try PageImage.prepare(data: data as Data, longSide: 64)
        XCTAssertGreaterThan(page.pixels[page.width * 16 + 4], 0.95)
        XCTAssertLessThan(page.pixels[page.width * 16 + 60], 0.05)
    }

    func testInvalidImageAndResizeAreRejected() throws {
        XCTAssertThrowsError(try PageImage.prepare(data: Data("invalid".utf8)))
        let data = try fixture()
        for longSide in [0, 31, 33, 4097] {
            XCTAssertThrowsError(try PageImage.prepare(data: data, longSide: longSide))
        }
    }
}
#endif
