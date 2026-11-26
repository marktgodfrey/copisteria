import XCTest
@testable import CopisteriaNative

final class StaffGeometryTests: XCTestCase {
    private func page(width: Int, height: Int, sourceWidth: Int? = nil, sourceHeight: Int? = nil,
                     lines: [Int], shade: (Int, Int) -> Float = { _, _ in 1 }) -> PreparedPage {
        var pixels = (0..<(width * height)).map { i in shade(i % width, i / width) }
        for y in lines where y >= 0 && y < height {
            for x in 8..<(width - 8) { pixels[y * width + x] = 0.08 }
        }
        return PreparedPage(pixels: pixels, width: width, height: height,
                            sourceWidth: sourceWidth ?? width, sourceHeight: sourceHeight ?? height)
    }

    func testFindsFiveLinesThroughShadedBackgroundAndNoise() {
        let page = page(width: 320, height: 180, lines: [50, 60, 70, 80, 90, 138],
                        shade: { _, y in y < 100 ? 0.88 : 0.97 })
        let staffs = StaffGeometry.find(in: page)
        XCTAssertEqual(staffs.count, 1)
        XCTAssertEqual(staffs[0].lines, [50, 60, 70, 80, 90])
        XCTAssertEqual(staffs[0].spacing, 10, accuracy: 0.001)
        XCTAssertEqual(staffs[0].middleY, 70, accuracy: 0.001)
        XCTAssertEqual(staffs[0].x0, 8, accuracy: 1)
        XCTAssertEqual(staffs[0].x1, 312, accuracy: 1)
    }

    func testNoStaffAndInvalidRasterReturnEmpty() {
        let blank = PreparedPage(pixels: [Float](repeating: 1, count: 200 * 100), width: 200, height: 100,
                                 sourceWidth: 200, sourceHeight: 100)
        XCTAssertTrue(StaffGeometry.find(in: blank).isEmpty)
        let invalid = PreparedPage(pixels: [Float](repeating: .nan, count: 200 * 100), width: 200, height: 100,
                                  sourceWidth: 200, sourceHeight: 100)
        XCTAssertTrue(StaffGeometry.find(in: invalid).isEmpty)
    }

    func testCoordinatesScaleToUprightSourcePixels() throws {
        let page = page(width: 200, height: 120, sourceWidth: 400, sourceHeight: 360,
                        lines: [20, 30, 40, 50, 60])
        let result = StaffGeometry.find(in: page)
        XCTAssertEqual(result.count, 1)
        let staff = try XCTUnwrap(result.first)
        XCTAssertEqual(staff.lines, [60, 90, 120, 150, 180])
        XCTAssertEqual(staff.x0, 16, accuracy: 1)
        XCTAssertEqual(staff.x1, 384, accuracy: 1)
        XCTAssertEqual(staff.spacing, 30, accuracy: 0.001)
    }

    func testDoesNotReuseLinesBetweenAdjacentStaves() {
        let page = page(width: 300, height: 220, lines: [20, 28, 36, 44, 52, 90, 98, 106, 114, 122])
        let staffs = StaffGeometry.find(in: page)
        XCTAssertEqual(staffs.count, 2)
        XCTAssertEqual(staffs[0].lines.first, 20)
        XCTAssertEqual(staffs[1].lines.first, 90)
    }
}
