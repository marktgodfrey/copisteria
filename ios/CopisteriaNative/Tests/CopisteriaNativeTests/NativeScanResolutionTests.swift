import XCTest
@testable import CopisteriaNative

#if canImport(CoreML)
final class NativeScanResolutionTests: XCTestCase {
    func testDetectorRejectsOversizedInputsBeforeInference() throws {
        let limit = NativeDetector.maximumLongSide
        #if os(iOS)
        XCTAssertEqual(limit, 2048)
        #else
        XCTAssertEqual(limit, 4096)
        #endif
        XCTAssertNoThrow(try NativeDetector.validateImageSize(width: limit, height: 32))
        XCTAssertNoThrow(try NativeDetector.validateImageSize(width: 32, height: limit))
        XCTAssertThrowsError(try NativeDetector.validateImageSize(width: limit + 1, height: 32))
        XCTAssertThrowsError(try NativeDetector.validateImageSize(width: 32, height: limit + 1))
    }

    func testAutomaticScanHonorsMobileLimitForSmallStaffSpacing() {
        for spacing in [0.001, 1, 5, 10, Double.leastNonzeroMagnitude] {
            XCTAssertEqual(NativeScoreScanner.detectorSize(staffSpace: spacing, longSide: 4096,
                                                           maximumLongSide: 2048), 2048)
        }
        XCTAssertEqual(NativeScoreScanner.detectorSize(staffSpace: 10.6, longSide: 1024,
                                                       maximumLongSide: 2048), 1024)
        XCTAssertEqual(NativeScoreScanner.detectorSize(staffSpace: 100, longSide: 1024,
                                                       maximumLongSide: 2048), 640)
        XCTAssertLessThanOrEqual(NativeScoreScanner.detectorSize(staffSpace: 1, longSide: 4096),
                                 NativeDetector.maximumLongSide)
    }
}
#endif
