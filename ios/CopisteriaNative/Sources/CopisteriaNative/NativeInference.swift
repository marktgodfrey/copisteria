import Foundation

#if canImport(CoreML)
import CoreML

/// A thin, model-name-agnostic Core ML wrapper. Models may be `.mlpackage` or compiled `.mlmodelc`.
public final class NativeModel {
    public let model: MLModel

    public init(url: URL, computeUnits: MLComputeUnits = .cpuOnly) throws {
        let compiled: URL
        if url.pathExtension == "mlmodelc" {
            compiled = url
        } else {
            compiled = try MLModel.compileModel(at: url)
        }
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        model = try MLModel(contentsOf: compiled, configuration: config)
    }

    /// Pass float32 multiarrays keyed by exported input names and receive all named outputs.
    public func predict(_ inputs: [String: MLMultiArray]) throws -> [String: MLMultiArray] {
        let provider = try MLDictionaryFeatureProvider(dictionary: inputs.mapValues { MLFeatureValue(multiArray: $0) })
        let result = try model.prediction(from: provider)
        var outputs: [String: MLMultiArray] = [:]
        for name in result.featureNames {
            if let value = result.featureValue(for: name)?.multiArrayValue { outputs[name] = value }
        }
        return outputs
    }
}
#endif

public struct Detection: Sendable, Equatable {
    public var classIndex: Int
    public var confidence: Float
    public var box: [Float] // xyxy, input image coordinates
    public var attributeLogits: [Float]
}

public struct Proposal: Sendable, Equatable {
    public var y: Int
    public var x: Int
    public var score: Float
}

public enum DetectorPostprocessing {
    /// Local 3x3 maxima with equality retained (matching max-pool equality behavior), then global top-k.
    public static func proposals(objectnessLogits: [Float], height: Int, width: Int,
                                 threshold: Float, limit: Int = 4000) -> [Proposal] {
        guard height > 0, width > 0, objectnessLogits.count == height * width else { return [] }
        var found: [Proposal] = []
        for y in 0..<height { for x in 0..<width {
            let i = y * width + x
            let score = sigmoid(objectnessLogits[i])
            guard score > threshold else { continue }
            var isMax = true
            for yy in max(0, y - 1)...min(height - 1, y + 1) {
                for xx in max(0, x - 1)...min(width - 1, x + 1) where objectnessLogits[yy * width + xx] > objectnessLogits[i] {
                    isMax = false
                }
            }
            if isMax { found.append(Proposal(y: y, x: x, score: score)) }
        } }
        return found.sorted { $0.score == $1.score ? ($0.y, $0.x) < ($1.y, $1.x) : $0.score > $1.score }.prefix(max(0, limit)).map { $0 }
    }

    /// 3x3 ROIAlign, 2 samples per bin, aligned=true, spatial scale=1/4.
    /// ROI is a square centered on a proposal, with side 32 image pixels.
    public static func roiAlign(features: [Float], channels: Int = 64, height: Int, width: Int,
                               centerX: Float, centerY: Float, side: Float = 32,
                               roiWidth: Float? = nil, roiHeight: Float? = nil) -> [Float] {
        guard height > 0, width > 0, features.count == channels * height * width else { return [] }
        let cx = centerX / 4 - 0.5, cy = centerY / 4 - 0.5
        let rw = (roiWidth ?? side) / 4, rh = (roiHeight ?? side) / 4
        let startX = cx - rw / 2, startY = cy - rh / 2
        let binX = rw / 3, binY = rh / 3
        var out = [Float](repeating: 0, count: channels * 9)
        for c in 0..<channels { for by in 0..<3 { for bx in 0..<3 {
            var sum: Float = 0
            for sy in 0..<2 { for sx in 0..<2 {
                let px = startX + Float(bx) * binX + (Float(sx) + 0.5) * binX / 2
                let py = startY + Float(by) * binY + (Float(sy) + 0.5) * binY / 2
                sum += bilinear(features, c: c, x: px, y: py, channels: channels, height: height, width: width)
            } }
            out[c * 9 + by * 3 + bx] = sum / 4
        } } }
        return out
    }

    /// Candidate box in image coordinates before verifier refinement.
    public static func proposalBox(_ p: Proposal, regression: [Float]) -> [Float] {
        guard regression.count >= 4 else { return [0, 0, 0, 0] }
        let w = exp(min(6, regression[0])) * 4, h = exp(min(6, regression[1])) * 4
        let cx = (Float(p.x) + regression[2]) * 4, cy = (Float(p.y) + regression[3]) * 4
        return [cx - w/2, cy - h/2, cx + w/2, cy + h/2]
    }

    /// Refine proposal boxes, rank classes (background index 270 excluded from winning class), and class-wise NMS.
    public static func decode(proposals: [Proposal], regression: [Float], classLogits: [Float],
                              refinement: [Float], attributeLogits: [Float],
                              confidenceThreshold: Float, nmsIoU: Float = 0.7) -> [Detection] {
        let k = proposals.count
        guard k > 0, regression.count >= k * 4, classLogits.count >= k * 271,
              refinement.count >= k * 4, attributeLogits.count >= k * 71 else { return [] }
        var candidates: [Detection] = []
        for i in 0..<k {
            let p = proposals[i], base = i * 4
            let logW = regression[base] + refinement[base + 2]
            let logH = regression[base + 1] + refinement[base + 3]
            let dx = regression[base + 2] + refinement[base]
            let dy = regression[base + 3] + refinement[base + 1]
            let w = exp(logW) * 4, h = exp(logH) * 4
            let finalCX = (Float(p.x) + dx) * 4, finalCY = (Float(p.y) + dy) * 4
            let logits = Array(classLogits[(i * 271)..<(i * 271 + 271)])
            let maxLogit = logits.max() ?? 0
            let denom = logits.reduce(Float(0)) { $0 + exp($1 - maxLogit) }
            var best = 0
            for c in 1..<270 where logits[c] > logits[best] { best = c }
            let score = p.score * exp(logits[best] - maxLogit) / denom
            guard score > confidenceThreshold else { continue }
            let box = [finalCX - w / 2, finalCY - h / 2, finalCX + w / 2, finalCY + h / 2]
            candidates.append(Detection(classIndex: best, confidence: score, box: box,
                                        attributeLogits: Array(attributeLogits[(i * 71)..<(i * 71 + 71)])))
        }
        candidates.sort { $0.confidence > $1.confidence }
        var kept: [Detection] = []
        for item in candidates where !kept.contains(where: { $0.classIndex == item.classIndex && iou($0.box, item.box) > nmsIoU }) { kept.append(item) }
        return kept
    }

    public static func softmax(_ logits: [Float]) -> [Float] {
        guard let m = logits.max() else { return [] }
        let exps = logits.map { exp($0 - m) }, sum = exps.reduce(0, +)
        return exps.map { $0 / sum }
    }

    private static func sigmoid(_ x: Float) -> Float { 1 / (1 + exp(-x)) }
    private static func iou(_ a: [Float], _ b: [Float]) -> Float {
        let iw = max(0, min(a[2], b[2]) - max(a[0], b[0])), ih = max(0, min(a[3], b[3]) - max(a[1], b[1]))
        let inter = iw * ih, areaA = max(0, a[2]-a[0]) * max(0, a[3]-a[1]), areaB = max(0, b[2]-b[0]) * max(0, b[3]-b[1])
        return inter / max(1e-12, areaA + areaB - inter)
    }
    private static func bilinear(_ a: [Float], c: Int, x: Float, y: Float, channels: Int, height: Int, width: Int) -> Float {
        // Torchvision ROIAlign treats samples beyond the feature map's edge as zero; coordinates in [-1,0] clamp to edge.
        if x < -1 || x > Float(width) || y < -1 || y > Float(height) { return 0 }
        let xx = min(max(x, 0), Float(width - 1)), yy = min(max(y, 0), Float(height - 1))
        let x0 = Int(xx), y0 = Int(yy), x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let dx = xx - Float(x0), dy = yy - Float(y0), offset = c * height * width
        let v00 = a[offset + y0 * width + x0], v01 = a[offset + y0 * width + x1]
        let v10 = a[offset + y1 * width + x0], v11 = a[offset + y1 * width + x1]
        return (1-dy) * ((1-dx)*v00 + dx*v01) + dy * ((1-dx)*v10 + dx*v11)
    }
}

public enum NativeTensorUtilities {
    /// Pad a grayscale planar image on its right and bottom to a multiple of 32, filling white.
    public static func whitePad(_ pixels: [Float], width: Int, height: Int) -> (pixels: [Float], width: Int, height: Int) {
        guard width > 0, height > 0, pixels.count == width * height else { return ([], 0, 0) }
        let w = (width + 31) / 32 * 32, h = (height + 31) / 32 * 32
        var result = [Float](repeating: 1, count: w * h)
        for y in 0..<height { result.replaceSubrange((y * w)..<(y * w + width), with: pixels[(y * width)..<(y * width + width)]) }
        return (result, w, h)
    }

    /// Matches the upstream `[sin(cy*f), cos(cy*f), sin(cx*f), cos(cx*f)]` encoding.
    public static func positionEncoding(cy: Float, cx: Float, dimension: Int = 96) -> [Float] {
        guard dimension > 0, dimension % 4 == 0 else { return [] }
        let frequencyCount = dimension / 4
        var out = [Float](repeating: 0, count: dimension)
        for i in 0..<frequencyCount {
            let frequency = exp(-log(2000) * Float(i) / Float(frequencyCount))
            out[i] = sin(cy * frequency)
            out[frequencyCount + i] = cos(cy * frequency)
            out[2 * frequencyCount + i] = sin(cx * frequency)
            out[3 * frequencyCount + i] = cos(cx * frequency)
        }
        return out
    }
}
