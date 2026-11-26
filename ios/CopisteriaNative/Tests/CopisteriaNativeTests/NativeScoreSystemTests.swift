import Foundation
import XCTest
@testable import CopisteriaNative

final class NativeScoreSystemTests: XCTestCase {
    func testTinyFalseMeasureDoesNotCreateAnExtraStaff() {
        let vocabulary = DetectorVocabulary(classes: ["measure", "clef_G2", "clef_F4"], attributes: [:])
        var detections: [Detection] = []
        for y: Float in [20, 160, 280, 420] {
            for x: Float in [40, 160, 280] {
                detections.append(Detection(classIndex: 0, confidence: 0.99,
                                            box: [x, y, x + 120, y + 40], attributeLogits: []))
            }
        }
        // Like the camera report: a confident box only one fifth of a staff high,
        // embedded below the bass staff's center, used to become a fifth staff.
        detections.append(Detection(classIndex: 0, confidence: 0.67,
                                    box: [50, 450, 59, 459], attributeLogits: []))
        let page = PreparedPage(pixels: [Float](repeating: 1, count: 420 * 500),
                                width: 420, height: 500, sourceWidth: 420, sourceHeight: 500)
        let layout = NativeScoreFront.build(detections: detections, vocabulary: vocabulary, page: page)
        XCTAssertFalse(layout.ink, "Exercise the measure-box fallback used for skewed scans.")
        XCTAssertEqual(layout.staves.count, 4)
        XCTAssertEqual(layout.staves.map(\.y0), [20, 160, 280, 420])
    }

    func testSkewedOpeningLineJoinsTheStaves() {
        let a = ScoreStaff(bars: [], sp: 10, y0: 10, y1: 50, x0: 40, x1: 150)
        let b = ScoreStaff(bars: [], sp: 10, y0: 90, y1: 130, x0: 40, x1: 150)
        var pixels = [Float](repeating: 1, count: 160 * 150)
        for y in 51..<89 { pixels[y * 160 + 38 + (y % 4)] = 0 }
        let page = PreparedPage(pixels: pixels, width: 160, height: 150, sourceWidth: 160, sourceHeight: 150)
        XCTAssertEqual(NativeScoreFront.linked(a, b, syms: [], page: page, pageLeft: 40), true)
    }

    func testOpeningSearchStartsAtThePagesLeftmostStaff() {
        let a = ScoreStaff(bars: [], sp: 10, y0: 10, y1: 50, x0: 60, x1: 150)
        let b = ScoreStaff(bars: [], sp: 10, y0: 90, y1: 130, x0: 60, x1: 150)
        var pixels = [Float](repeating: 1, count: 160 * 150)
        for y in 51..<89 { pixels[y * 160 + 15] = 0 }
        let page = PreparedPage(pixels: pixels, width: 160, height: 150, sourceWidth: 160, sourceHeight: 150)
        XCTAssertEqual(NativeScoreFront.linked(a, b, syms: [], page: page, pageLeft: 15), true)
    }

    func testWhiteGapOverridesAnIncorrectBraceDetection() {
        let a = ScoreStaff(bars: [], sp: 10, y0: 10, y1: 50, x0: 40, x1: 150)
        let b = ScoreStaff(bars: [], sp: 10, y0: 90, y1: 130, x0: 40, x1: 150)
        let brace = ScoreSymbol(i: 0, cls: "grpSym_brace", post: [:], p: 1, n: 1, box: [30, 5, 40, 140])
        let page = PreparedPage(pixels: [Float](repeating: 1, count: 160 * 150), width: 160, height: 150, sourceWidth: 160, sourceHeight: 150)
        XCTAssertEqual(NativeScoreFront.linked(a, b, syms: [brace], page: page, pageLeft: 40), false)
    }
}
