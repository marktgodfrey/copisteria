import XCTest
@testable import CopisteriaNative

final class DetectorTests: XCTestCase {
    func testLocalPeaksRetainTiesAndApplyThreshold() {
        let values: [Float] = [0, 3, 0, 3, 0, 0, 0, 0, 0]
        let got = DetectorPostprocessing.proposals(objectnessLogits: values, height: 3, width: 3, threshold: 0.5)
        XCTAssertEqual(got.map { "\($0.y),\($0.x)" }, ["0,1", "1,0"])
        XCTAssertEqual(got.count, 2) // Equal maxima remain local maxima.
    }

    func testROIAlignAtBorderIsFiniteAndReturnsExpectedSize() {
        let feature = (0..<16).map(Float.init)
        let result = DetectorPostprocessing.roiAlign(features: feature, channels: 1, height: 4, width: 4, centerX: 4, centerY: 4, side: 8)
        XCTAssertEqual(result.count, 9)
        XCTAssertTrue(result.allSatisfy { $0.isFinite })
        XCTAssertGreaterThan(result[4], 0)
    }

    func testBackgroundParticipatesInClassSoftmax() {
        let probs = DetectorPostprocessing.softmax([0, 0, 0])
        XCTAssertEqual(probs[0], 1 / 3, accuracy: 1e-6)
    }

    func testDecodeScoreDenominatorIncludesBackground() {
        var classes = [Float](repeating: -20, count: 271)
        classes[0] = 2
        classes[270] = 2
        let detections = DetectorPostprocessing.decode(
            proposals: [Proposal(y: 0, x: 0, score: 1)], regression: [0, 0, 0, 0],
            classLogits: classes, refinement: [0, 0, 0, 0], attributeLogits: [Float](repeating: 0, count: 71),
            confidenceThreshold: 0.1
        )
        XCTAssertEqual(detections.count, 1)
        XCTAssertEqual(detections[0].confidence, 0.5, accuracy: 1e-6)
    }

    func testProposalRegressionOrderAndNoHalfCellOffset() {
        let reg: [Float] = [log(2), log(3), 0.25, -0.5] // logw, logh, dx, dy
        let box = DetectorPostprocessing.proposalBox(Proposal(y: 3, x: 2, score: 1), regression: reg)
        XCTAssertEqual(box[0], 5, accuracy: 1e-5)
        XCTAssertEqual(box[1], 4, accuracy: 1e-5)
        XCTAssertEqual(box[2], 13, accuracy: 1e-5)
        XCTAssertEqual(box[3], 16, accuracy: 1e-5)
    }

    func testDecodeCombinesReorderedRefinementAndLeavesBoxesUnclipped() {
        var classes = [Float](repeating: -20, count: 271)
        classes[0] = 10
        let reg: [Float] = [log(2), log(3), -1, -0.5]
        let refine: [Float] = [0.25, -0.25, log(2), log(0.5)]
        let detections = DetectorPostprocessing.decode(
            proposals: [Proposal(y: 3, x: 2, score: 1)], regression: reg, classLogits: classes,
            refinement: refine, attributeLogits: [Float](repeating: 0, count: 71),
            confidenceThreshold: 0.5
        )
        XCTAssertEqual(detections.count, 1)
        XCTAssertEqual(detections[0].box[0], -3, accuracy: 1e-4)
        XCTAssertEqual(detections[0].box[1], 6, accuracy: 1e-4)
        XCTAssertEqual(detections[0].box[2], 13, accuracy: 1e-4)
        XCTAssertEqual(detections[0].box[3], 12, accuracy: 1e-4)

        let negative = DetectorPostprocessing.decode(
            proposals: [Proposal(y: 0, x: 0, score: 1)], regression: [0, 0, -2, -2], classLogits: classes,
            refinement: [0, 0, 0, 0], attributeLogits: [Float](repeating: 0, count: 71),
            confidenceThreshold: 0.5
        )
        XCTAssertLessThan(negative[0].box[0], 0)
    }

    func testROIFeaturesAreChannelFirst() {
        var features = [Float](repeating: 0, count: 2 * 4 * 4)
        for i in 0..<(4 * 4) { features[i] = 1; features[16 + i] = 2 }
        let result = DetectorPostprocessing.roiAlign(features: features, channels: 2, height: 4, width: 4,
                                                     centerX: 8, centerY: 8, side: 8)
        XCTAssertEqual(Array(result[0..<9]), [Float](repeating: 1, count: 9))
        XCTAssertEqual(Array(result[9..<18]), [Float](repeating: 2, count: 9))
    }

    func testPositionEncodingUsesRawCellCoordinatesAndGroupedAxes() {
        let code = NativeTensorUtilities.positionEncoding(cy: 2, cx: 3)
        let freq0 = Float(1)
        let freq1 = exp(-log(Float(2000)) / 24)
        XCTAssertEqual(code[0], sin(2 * freq0), accuracy: 1e-6)
        XCTAssertEqual(code[24], cos(2 * freq0), accuracy: 1e-6)
        XCTAssertEqual(code[48], sin(3 * freq0), accuracy: 1e-6)
        XCTAssertEqual(code[72], cos(3 * freq0), accuracy: 1e-6)
        XCTAssertEqual(code[1], sin(2 * freq1), accuracy: 1e-6)
    }

    func testLargePositionEncodingUsesRequestedDimension() {
        let code = NativeTensorUtilities.positionEncoding(cy: 2, cx: 3, dimension: 256)
        XCTAssertEqual(code.count, 256)
        XCTAssertEqual(code[0], sin(2), accuracy: 1e-6)
        XCTAssertEqual(code[64], cos(2), accuracy: 1e-6)
        XCTAssertEqual(code[128], sin(3), accuracy: 1e-6)
        XCTAssertEqual(code[192], cos(3), accuracy: 1e-6)
    }

    #if canImport(CoreML)
    func testVerifierDimensionsSupportBothExportsAndRejectInvalidShapes() throws {
        XCTAssertEqual(try NativeDetector.verifierInputDimensions(regionsShape: [1, -1, 640], positionsShape: [1, -1, 96]).regions, 640)
        XCTAssertEqual(try NativeDetector.verifierInputDimensions(regionsShape: [1, -1, 1920], positionsShape: [1, -1, 256]).positions, 256)
        XCTAssertThrowsError(try NativeDetector.verifierInputDimensions(regionsShape: [1, 640], positionsShape: [1, -1, 96]))
        XCTAssertThrowsError(try NativeDetector.verifierInputDimensions(regionsShape: [1, -1, 641], positionsShape: [1, -1, 96]))
        XCTAssertThrowsError(try NativeDetector.verifierInputDimensions(regionsShape: [1, -1, 640], positionsShape: [1, -1, 0]))
    }
    #endif
}
