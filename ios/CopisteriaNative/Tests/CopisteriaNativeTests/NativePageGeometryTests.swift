import XCTest
@testable import CopisteriaNative

final class NativePageGeometryTests: XCTestCase {
    private func naive(_ input: [Float], width: Int, height: Int, side: Int, axis: Int, mode: Int) -> [Float] {
        let lower = mode == 1 ? -(side - 1) / 2 : -side / 2
        let upper = mode == 1 ? side / 2 : (side - 1) / 2
        func reflect(_ index: Int, _ size: Int) -> Int {
            var x = index
            while x < 0 || x >= size {
                if x < 0 { x = -x - 1 }
                if x >= size { x = 2 * size - 1 - x }
            }
            return x
        }
        return (0..<height).flatMap { y in
            (0..<width).map { x in
                let values = (lower...upper).map { offset -> Float in
                    let xx = axis == 1 ? reflect(x + offset, width) : x
                    let yy = axis == 0 ? reflect(y + offset, height) : y
                    return input[yy * width + xx]
                }
                if mode == 1 { return values.max()! }
                if mode == -1 { return values.min()! }
                return Float(values.reduce(0.0) { $0 + Double($1) } / Double(side))
            }
        }
    }

    func testWindowPassMatchesNaiveForEvenOddAndReflectedShortDimensions() {
        var seed: UInt64 = 0x1234_5678_9abc_def0
        func nextFloat() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(seed >> 11) / Double(UInt64.max >> 11))
        }

        for (width, height) in [(1, 2), (3, 5), (8, 4), (11, 9)] {
            let input = (0..<(width * height)).map { _ in nextFloat() }
            for side in [2, 3, 4, 7, 10] where side >= 1 {
                for axis in 0...1 {
                    for mode in -1...1 {
                        let expected = naive(input, width: width, height: height, side: side, axis: axis, mode: mode)
                        let actual = NativePageGeometry.windowPass(input, width: width, height: height, side: side, axis: axis, mode: mode)
                        XCTAssertEqual(actual.count, expected.count)
                        for i in actual.indices {
                            XCTAssertEqual(actual[i], expected[i], accuracy: mode == 0 ? 2e-7 : 0, "w=\(width), h=\(height), side=\(side), axis=\(axis), mode=\(mode), i=\(i)")
                        }
                    }
                }
            }
        }
    }

    func testWindowPassMatchesNaiveForNormalizedShadedRasterValues() {
        let width = 19, height = 13
        let input = (0..<(width * height)).map { i -> Float in
            let paper = Float((i * 37) % 255) / 255
            let shading = Float(i % 9) / 500
            return min(1, max(0, paper + shading))
        }
        for side in [3, 6, 17, 28] {
            for axis in 0...1 {
                for mode in -1...1 {
                    let expected = naive(input, width: width, height: height, side: side, axis: axis, mode: mode)
                    let actual = NativePageGeometry.windowPass(input, width: width, height: height, side: side, axis: axis, mode: mode)
                    for i in actual.indices {
                        XCTAssertEqual(actual[i], expected[i], accuracy: mode == 0 ? 2e-7 : 0)
                    }
                }
            }
        }
    }
}
