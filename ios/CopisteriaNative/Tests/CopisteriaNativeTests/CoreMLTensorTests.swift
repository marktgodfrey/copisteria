import XCTest
@testable import CopisteriaNative

#if canImport(CoreML)
import CoreML

final class CoreMLTensorTests: XCTestCase {
    func testContiguousFloat32RoundTrip() throws {
        let input: [Float] = [0.25, -1.5, 3.75, 8]
        let array = try CoreMLTensor.makeArray(input, shape: [1, 2, 2])
        XCTAssertEqual(CoreMLTensor.values(array), input)
    }

    func testContiguousDoubleAndInt32ReadsConvertToFloat() throws {
        let doubles = try MLMultiArray(shape: [2, 2], dataType: .double)
        let doubleValues: [Double] = [0.5, -2.25, 7, 9.5]
        let doublePointer = doubles.dataPointer.assumingMemoryBound(to: Double.self)
        for i in doubleValues.indices { doublePointer[i] = doubleValues[i] }
        XCTAssertEqual(CoreMLTensor.values(doubles), doubleValues.map(Float.init))

        let integers = try MLMultiArray(shape: [2, 2], dataType: .int32)
        let intPointer = integers.dataPointer.assumingMemoryBound(to: Int32.self)
        for i in 0..<4 { intPointer[i] = Int32(i * 7 - 4) }
        XCTAssertEqual(CoreMLTensor.values(integers), [-4, 3, 10, 17])
    }

    func testNoncontiguousReadUsesShapeStrides() throws {
        let array = try MLMultiArray(shape: [2, 2], dataType: .float32, strides: [3, 1])
        let pointer = array.dataPointer.assumingMemoryBound(to: Float.self)
        pointer[0] = 1; pointer[1] = 2; pointer[3] = 3; pointer[4] = 4
        XCTAssertEqual(CoreMLTensor.values(array), [1, 2, 3, 4])
    }

    func testSingletonAxisWithArbitraryStrideRemainsDense() throws {
        let array = try MLMultiArray(shape: [2, 1, 2], dataType: .float32, strides: [2, 37, 1])
        let input: [Float] = [5, 6, 7, 8]
        let populated = try CoreMLTensor.makeArray(input, shape: [2, 1, 2])
        XCTAssertEqual(CoreMLTensor.values(populated), input)

        let pointer = array.dataPointer.assumingMemoryBound(to: Float.self)
        pointer[0] = 5; pointer[1] = 6; pointer[2] = 7; pointer[3] = 8
        XCTAssertEqual(CoreMLTensor.values(array), input)
    }

    func testInt32WritesTruncateRepresentableValues() throws {
        let values: [Float] = [-3.9, -0.5, 2.9]
        let array = try CoreMLTensor.makeArray(values, shape: [3], dataType: .int32)
        let pointer = array.dataPointer.assumingMemoryBound(to: Int32.self)
        XCTAssertEqual([pointer[0], pointer[1], pointer[2]], [-3, 0, 2])
    }

    func testWritesMatchNSNumberConversionIncludingIntegerBoundaries() throws {
        let values: [Float] = [-3.9, 0, 2.9, Float(Int32.min), Float(Int32.max), .infinity, -.infinity, .nan]
        for type in [MLMultiArrayDataType.int32, .double] {
            let reference = try MLMultiArray(shape: [NSNumber(value: values.count)], dataType: type)
            for i in values.indices { reference[i] = NSNumber(value: values[i]) }
            let actual = try CoreMLTensor.makeArray(values, shape: [values.count], dataType: type)
            let wantedValues = CoreMLTensor.values(reference)
            let actualValues = CoreMLTensor.values(actual)
            for (wanted, value) in zip(wantedValues, actualValues) {
                if wanted.isNaN { XCTAssertTrue(value.isNaN) }
                else { XCTAssertEqual(value, wanted) }
            }
        }
    }
}
#endif
