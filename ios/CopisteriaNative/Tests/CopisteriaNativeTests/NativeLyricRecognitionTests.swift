import XCTest
@testable import CopisteriaNative

#if canImport(Vision) && canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreText)
import CoreGraphics
import CoreText
import ImageIO

final class NativeLyricRecognitionTests: XCTestCase {
    private func textImage(format: CFString = "public.png" as CFString, orientation: Int? = nil) throws -> Data {
        let width = 1000, height = 300
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Times New Roman" as CFString, 112, nil)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, "Amazing grace" as CFString, attributes)!)
        context.textPosition = CGPoint(x: 100, y: 105)
        CTLineDraw(line, context)
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, format, 1, nil))
        let properties: CFDictionary? = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, properties)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testRecognizesWordsWithUprightSourcePixelBoxes() throws {
        let boxes = try NativeLyricRecognition.recognize(data: textImage())
        let text = boxes.map(\.text).joined(separator: " ").lowercased()
        XCTAssertTrue(text.contains("amazing"), "Recognized text: \(text)")
        XCTAssertTrue(text.contains("grace"), "Recognized text: \(text)")
        XCTAssertFalse(boxes.isEmpty)
        for box in boxes {
            XCTAssertEqual(box.box.count, 4)
            XCTAssertGreaterThan(box.box[2], box.box[0])
            XCTAssertGreaterThan(box.box[3], box.box[1])
            XCTAssertGreaterThanOrEqual(box.box[0], 0)
            XCTAssertLessThanOrEqual(box.box[2], 1000)
            XCTAssertGreaterThanOrEqual(box.box[1], 0)
            XCTAssertLessThanOrEqual(box.box[3], 300)
            XCTAssertLessThan(box.box[1], 220, "Expected text in the upper portion in top-left coordinates")
        }
        if boxes.count > 1 {
            XCTAssertLessThan(boxes[0].box[0], boxes[1].box[0], "Words should retain left-to-right order")
        }
    }

    func testCropBoxesMapBackToGlobalSourcePixels() throws {
        let boxes = try NativeLyricRecognition.recognize(
            data: textImage(), regions: [[60, 40, 960, 260]])
        let text = boxes.map(\.text).joined(separator: " ").lowercased()
        XCTAssertTrue(text.contains("amazing"), "Recognized text: \(text)")
        XCTAssertTrue(text.contains("grace"), "Recognized text: \(text)")
        for box in boxes {
            XCTAssertGreaterThanOrEqual(box.box[0], 60)
            XCTAssertLessThanOrEqual(box.box[2], 960)
            XCTAssertGreaterThanOrEqual(box.box[1], 40)
            XCTAssertLessThanOrEqual(box.box[3], 260)
        }
    }

    func testExifRotationKeepsBoxesWithinUprightSourceDimensions() throws {
        let data = try textImage(format: "public.tiff" as CFString, orientation: 6)
        let boxes = try NativeLyricRecognition.recognize(data: data)
        // EXIF 6 changes the upright source size from 1000×300 to 300×1000.
        // Text may be sideways in this fixture, so bounds are checked when Vision
        // returns a result without requiring recognition of rotated glyphs.
        for box in boxes {
            XCTAssertGreaterThanOrEqual(box.box[0], 0)
            XCTAssertLessThanOrEqual(box.box[2], 300)
            XCTAssertGreaterThanOrEqual(box.box[1], 0)
            XCTAssertLessThanOrEqual(box.box[3], 1000)
        }
    }

    func testMalformedImageThrows() {
        XCTAssertThrowsError(try NativeLyricRecognition.recognize(data: Data("not an image".utf8)))
    }

    func testSharedPageKeepsFullPageWordsAndCropCoordinates() throws {
        let page = try NativeLyricRecognition.Page(data: textImage())
        let full = try page.recognizeFullPage()
        let cropped = try page.recognize(regions: [[60, 40, 960, 260]])
        let reused = try page.recognizeFullPage()
        XCTAssertEqual(full.map(\.text), reused.map(\.text))
        XCTAssertEqual(full.map(\.box), reused.map(\.box))
        XCTAssertTrue(cropped.map(\.text).joined(separator: " ").lowercased().contains("amazing"))
        for box in cropped {
            XCTAssertGreaterThanOrEqual(box.box[0], 60)
            XCTAssertLessThanOrEqual(box.box[2], 960)
            XCTAssertGreaterThanOrEqual(box.box[1], 40)
            XCTAssertLessThanOrEqual(box.box[3], 260)
        }
    }
}
#endif
