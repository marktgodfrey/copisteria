import Foundation

#if canImport(CoreML)
import CoreML

/// Runs the exported detector backbone and verifier on a normalized grayscale image.
public final class NativeDetector {
    /// The model accepts 4096, but full-page inference at that size can exhaust
    /// iOS memory. Keep this separate from the source raster's layout limit.
    public static let maximumLongSide: Int = {
        #if os(iOS)
        return 2048
        #else
        return 4096
        #endif
    }()

    private let backbone: NativeModel
    private let verifier: NativeModel

    public convenience init(modelDirectory: URL, computeUnits: MLComputeUnits = .cpuOnly) throws {
        func modelURL(_ stem: String) throws -> URL {
            let compiled = modelDirectory.appendingPathComponent(stem + ".mlmodelc", isDirectory: true)
            if FileManager.default.fileExists(atPath: compiled.path) { return compiled }
            let package = modelDirectory.appendingPathComponent(stem + ".mlpackage", isDirectory: true)
            guard FileManager.default.fileExists(atPath: package.path) else {
                throw DetectorError("missing model \(stem).mlmodelc or \(stem).mlpackage in \(modelDirectory.path)")
            }
            return package
        }
        try self.init(backboneURL: modelURL("DetectorBackbone"), verifierURL: modelURL("DetectorVerifier"), computeUnits: computeUnits)
    }

    public init(backboneURL: URL, verifierURL: URL, computeUnits: MLComputeUnits = .cpuOnly) throws {
        backbone = try NativeModel(url: backboneURL, computeUnits: computeUnits)
        verifier = try NativeModel(url: verifierURL, computeUnits: computeUnits)
    }

    public func detect(pixels: [Float], width: Int, height: Int, confidenceThreshold: Float = 0.05) throws -> [Detection] {
        let (regionDimension, positionDimension) = try Self.verifierInputDimensions(
            verifier.model.modelDescription.inputDescriptionsByName
        )
        let featureChannels = regionDimension / 10
        guard width > 0, height > 0, width <= Int.max / height, pixels.count == width * height else {
            throw DetectorError("invalid image dimensions or pixel count")
        }
        guard pixels.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else {
            throw DetectorError("pixels must be finite normalized values in [0, 1]")
        }
        guard confidenceThreshold.isFinite, confidenceThreshold > 0, confidenceThreshold < 1 else {
            throw DetectorError("confidence threshold must be finite and in (0, 1)")
        }
        try Self.validateImageSize(width: width, height: height)
        let diagnostics = NativeDetectorDiagnostics(width: width, height: height)
        diagnostics?.record("inputValidated", metadata: ["featureChannels": featureChannels])
        let padded = NativeTensorUtilities.whitePad(pixels, width: width, height: height)
        try Self.validateImageSize(width: padded.width, height: padded.height)

        let image = try CoreMLTensor.makeArray(padded.pixels, shape: [1, 1, padded.height, padded.width])
        diagnostics?.record("backboneWillPredict", metadata: ["paddedWidth": padded.width, "paddedHeight": padded.height])
        let dense = try backbone.predict(["image": image])
        diagnostics?.record("backboneDidPredict")
        guard let featureTensor = dense["features"], let objectnessTensor = dense["objectness"], let regressionTensor = dense["regression"] else {
            throw DetectorError("backbone must export features, objectness, regression")
        }
        let fh = padded.height / 4, fw = padded.width / 4
        try CoreMLTensor.requireShape(featureTensor, [1, featureChannels, fh, fw], name: "features")
        try CoreMLTensor.requireShape(objectnessTensor, [1, 1, fh, fw], name: "objectness")
        try CoreMLTensor.requireShape(regressionTensor, [1, 4, fh, fw], name: "regression")
        let rawObjects = CoreMLTensor.values(objectnessTensor)
        let rawRegression = CoreMLTensor.values(regressionTensor)
        let candidates = DetectorPostprocessing.proposals(objectnessLogits: rawObjects, height: fh, width: fw,
                                                           threshold: confidenceThreshold * 0.5, limit: 4000)
        var regions: [Float] = [], positions: [Float] = [], gatheredRegression: [Float] = []
        diagnostics?.record("featureCopyWillBegin", metadata: ["featureElements": featureTensor.count, "candidates": candidates.count])
        let featureValues = CoreMLTensor.values(featureTensor)
        diagnostics?.record("featureCopyDidFinish")
        regions.reserveCapacity(candidates.count * regionDimension); positions.reserveCapacity(candidates.count * positionDimension)
        gatheredRegression.reserveCapacity(candidates.count * 4)
        for p in candidates {
            let cell = p.y * fw + p.x
            let reg = (0..<4).map { rawRegression[$0 * fh * fw + cell] }
            gatheredRegression.append(contentsOf: reg)
            let box = DetectorPostprocessing.proposalBox(p, regression: reg)
            let roi = DetectorPostprocessing.roiAlign(features: featureValues, channels: featureChannels, height: fh, width: fw,
                                                       centerX: (box[0] + box[2]) / 2, centerY: (box[1] + box[3]) / 2,
                                                       roiWidth: box[2] - box[0], roiHeight: box[3] - box[1])
            for channel in 0..<featureChannels { regions.append(contentsOf: roi[(channel * 9)..<(channel * 9 + 9)]) }
            regions.append(contentsOf: (0..<featureChannels).map { featureValues[$0 * fh * fw + cell] })
            positions.append(contentsOf: NativeTensorUtilities.positionEncoding(cy: Float(p.y), cx: Float(p.x), dimension: positionDimension))
        }
        let verifierK = max(1, candidates.count)
        if candidates.isEmpty { regions = [Float](repeating: 0, count: regionDimension); positions = [Float](repeating: 0, count: positionDimension) }
        let regionInput = try CoreMLTensor.makeArray(regions, shape: [1, verifierK, regionDimension])
        let positionInput = try CoreMLTensor.makeArray(positions, shape: [1, verifierK, positionDimension])
        let paddingInput = try MLMultiArray(shape: [1, NSNumber(value: verifierK)], dataType: .int32)
        for i in 0..<verifierK { paddingInput[i] = 0 }
        diagnostics?.record("verifierWillPredict", metadata: ["candidates": verifierK])
        let checked = try verifier.predict(["regions": regionInput, "positions": positionInput, "padding": paddingInput])
        diagnostics?.record("verifierDidPredict")
        guard let classes = checked["classes"], let refinement = checked["refinement"], let attributes = checked["attributes"] else {
            throw DetectorError("verifier must export classes, refinement, attributes")
        }
        try CoreMLTensor.requireShape(classes, [1, verifierK, 271], name: "classes")
        try CoreMLTensor.requireShape(refinement, [1, verifierK, 4], name: "refinement")
        try CoreMLTensor.requireShape(attributes, [1, verifierK, 71], name: "attributes")
        let detections = DetectorPostprocessing.decode(proposals: candidates, regression: gatheredRegression,
                                             classLogits: CoreMLTensor.values(classes), refinement: CoreMLTensor.values(refinement),
                                             attributeLogits: CoreMLTensor.values(attributes), confidenceThreshold: confidenceThreshold)
        diagnostics?.record("completed", metadata: ["detections": detections.count])
        return detections
    }

    static func validateImageSize(width: Int, height: Int) throws {
        guard width > 0, height > 0, width <= maximumLongSide, height <= maximumLongSide else {
            throw DetectorError("Scan resolution must be at most \(maximumLongSide) pixels on this device. Choose a lower resolution and try again.")
        }
    }

    static func verifierInputDimensions(_ descriptions: [String: MLFeatureDescription]) throws -> (regions: Int, positions: Int) {
        func shape(_ name: String) throws -> [Int] {
            guard let description = descriptions[name],
                  let constraint = description.multiArrayConstraint else {
                throw DetectorError("verifier must declare multiarray input \(name)")
            }
            return constraint.shape.map(\.intValue)
        }
        return try verifierInputDimensions(regionsShape: shape("regions"), positionsShape: shape("positions"))
    }

    static func verifierInputDimensions(regionsShape: [Int], positionsShape: [Int]) throws -> (regions: Int, positions: Int) {
        func dimension(_ shape: [Int], name: String) throws -> Int {
            guard shape.count == 3, let dimension = shape.last, dimension > 0 else {
                throw DetectorError("verifier input \(name) must have rank 3 and a positive final dimension")
            }
            return dimension
        }
        let regions = try dimension(regionsShape, name: "regions")
        let positions = try dimension(positionsShape, name: "positions")
        guard regions % 10 == 0 else {
            throw DetectorError("verifier regions dimension must be divisible by 10 (3x3 ROI plus center)")
        }
        guard positions % 4 == 0 else {
            throw DetectorError("verifier positions dimension must be divisible by 4")
        }
        return (regions, positions)
    }
}

enum CoreMLTensor {
    static func values(_ array: MLMultiArray) -> [Float] {
        let dims = array.shape.map(\.intValue), strides = array.strides.map(\.intValue)
        var result = [Float](repeating: 0, count: array.count)
        guard array.count > 0 else { return result }
        if isContiguous(dims: dims, strides: strides) {
            switch array.dataType {
            case .float32:
                let source = array.dataPointer.assumingMemoryBound(to: Float.self)
                result.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: source, count: array.count) }
                return result
            case .double:
                let source = array.dataPointer.assumingMemoryBound(to: Double.self)
                for i in 0..<array.count { result[i] = Float(source[i]) }
                return result
            case .int32:
                let source = array.dataPointer.assumingMemoryBound(to: Int32.self)
                for i in 0..<array.count { result[i] = Float(source[i]) }
                return result
            default:
                for i in 0..<array.count { result[i] = array[i].floatValue }
                return result
            }
        }
        for linear in 0..<array.count {
            var remainder = linear, offset = 0
            for axis in dims.indices.reversed() {
                let coordinate = remainder % dims[axis]; remainder /= dims[axis]; offset += coordinate * strides[axis]
            }
            switch array.dataType {
            case .float32: result[linear] = array.dataPointer.load(fromByteOffset: offset * MemoryLayout<Float>.size, as: Float.self)
            case .double: result[linear] = Float(array.dataPointer.load(fromByteOffset: offset * MemoryLayout<Double>.size, as: Double.self))
            case .int32: result[linear] = Float(array.dataPointer.load(fromByteOffset: offset * MemoryLayout<Int32>.size, as: Int32.self))
            default: result[linear] = array[linear].floatValue
            }
        }
        return result
    }

    static func makeArray(_ values: [Float], shape: [Int], dataType: MLMultiArrayDataType = .float32) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map(NSNumber.init(value:)), dataType: dataType)
        guard array.count == values.count else { throw DetectorError("tensor data count does not match shape") }
        guard !values.isEmpty else { return array }
        let dims = array.shape.map(\.intValue), strides = array.strides.map(\.intValue)
        if isContiguous(dims: dims, strides: strides) {
            switch dataType {
            case .float32:
                let destination = array.dataPointer.assumingMemoryBound(to: Float.self)
                values.withUnsafeBufferPointer { destination.update(from: $0.baseAddress!, count: values.count) }
                return array
            case .double:
                let destination = array.dataPointer.assumingMemoryBound(to: Double.self)
                for i in values.indices { destination[i] = Double(values[i]) }
                return array
            case .int32:
                let destination = array.dataPointer.assumingMemoryBound(to: Int32.self)
                for i in values.indices {
                    let value = values[i]
                    // Float(Int32.max) rounds up to 2^31, so compare in Double space.
                    if value.isFinite && Double(value) >= Double(Int32.min) && Double(value) < 2_147_483_648 {
                        destination[i] = Int32(value)
                    } else {
                        array[i] = NSNumber(value: value)
                    }
                }
                return array
            default:
                break
            }
        }
        for i in values.indices { array[i] = NSNumber(value: values[i]) }
        return array
    }

    /// Singleton axes do not affect the address of any element, so their strides
    /// may be arbitrary while the remaining axes still form a dense layout.
    private static func isContiguous(dims: [Int], strides: [Int]) -> Bool {
        guard dims.count == strides.count else { return false }
        var expected = 1
        for axis in dims.indices.reversed() {
            if dims[axis] <= 1 { continue }
            if strides[axis] != expected { return false }
            expected *= dims[axis]
        }
        return true
    }

    static func requireShape(_ array: MLMultiArray, _ expected: [Int], name: String) throws {
        let actual = array.shape.map(\.intValue)
        guard actual == expected else { throw DetectorError("unexpected \(name) shape \(actual), expected \(expected)") }
    }
}

private struct DetectorError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
#endif
