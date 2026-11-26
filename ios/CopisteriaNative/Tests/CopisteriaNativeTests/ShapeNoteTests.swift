import XCTest
@testable import CopisteriaNative

final class ShapeNoteTests: XCTestCase {
    func testMajorAndMinorPatterns() {
        XCTAssertEqual((0..<7).map { ShapeNote.forDiatonicStep($0, tonicStep: 0).rawValue },
                       ["fa", "so", "la", "fa", "so", "la", "mi"])
        XCTAssertEqual((0..<7).map { ShapeNote.forDiatonicStep(5 + $0, tonicStep: 5, minor: true).rawValue },
                       ["la", "mi", "fa", "so", "la", "fa", "so"])
    }

    func testFaOrientationAndFillUseSpecifiedSMuFLCodepoints() {
        XCTAssertEqual(ShapeNote.fa.scalar(hollow: true, stemUp: false).value, 0xE1B4)
        XCTAssertEqual(ShapeNote.fa.scalar(hollow: false, stemUp: false).value, 0xE1B5)
        XCTAssertEqual(ShapeNote.fa.scalar(hollow: true, stemUp: true).value, 0xE1B6)
        XCTAssertEqual(ShapeNote.fa.scalar(hollow: false, stemUp: true).value, 0xE1B7)
        XCTAssertEqual(ShapeNote.mi.scalar(hollow: false, stemUp: true).value, 0xE1B9)
    }
}
