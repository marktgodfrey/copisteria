import Foundation

#if canImport(CoreML)
import CoreML

/// Native port of read.read: each system is read with its neighbors, with only
/// its own tokens retained. Learned priors and evidence execute in Evidence.mlmodelc.
final class NativeEvidenceReader {
    private let model: NativeModel
    private let vocabulary: [String: [String?]]

    init(directory: URL, computeUnits: MLComputeUnits = .cpuOnly) throws {
        let compiled = directory.appendingPathComponent("Evidence.mlmodelc")
        let package = directory.appendingPathComponent("Evidence.mlpackage")
        model = try NativeModel(url: FileManager.default.fileExists(atPath: compiled.path) ? compiled : package,
                                computeUnits: computeUnits)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("manifest.json"))) as? [String: Any]
        guard let raw = manifest?["vocab"] as? [String: [Any]] else {
            throw NativeScoreError("The model manifest is missing the reader vocabularies.")
        }
        vocabulary = raw.mapValues { values in values.map { value in
            if value is NSNull { return nil }
            if let value = value as? String { return value }
            return (value as? NSNumber)?.stringValue
        } }
    }

    func read(layout: ScoreLayout, detectorVocabulary: DetectorVocabulary) throws -> ScoreReading {
        let tokens = try NativeScoreFeatures.arrays(layout: layout, vocabulary: detectorVocabulary)
        return try read(layout: layout, tokens: tokens, detectorVocabulary: detectorVocabulary)
    }

    func read(layout: ScoreLayout, tokens: EvidenceTokens, detectorVocabulary: DetectorVocabulary) throws -> ScoreReading {
        var readings: [Int: SymbolReading] = [:]
        for system in layout.systems.indices {
            try Task.checkCancellation()
            var lo = max(0, system - 1)
            var indices = tokens.systems.indices.filter { tokens.systems[$0] >= lo && tokens.systems[$0] <= system + 1 }
            if indices.count > 1024 {
                lo = system
                indices = tokens.systems.indices.filter { tokens.systems[$0] == system }
            }
            for start in stride(from: 0, to: indices.count, by: 1024) {
                let selected = Array(indices[start..<min(indices.count, start + 1024)])
                let required = model.model.modelDescription.inputDescriptionsByName
                let inputs = try Self.window(tokens.inputs.filter { required[$0.key] != nil }, indices: selected, systemOffset: lo)
                let out = try model.predict(inputs)
                let values = out.mapValues(CoreMLTensor.values)
                for (j, index) in selected.enumerated() where tokens.systems[index] == system {
                    func row(_ head: String) throws -> [Double] {
                        guard let array = out[head], let flat = values[head],
                              let width = array.shape.last?.intValue, width > 0,
                              array.shape.count == 3, array.shape[0].intValue == 1,
                              array.shape[1].intValue == selected.count,
                              flat.count >= (j + 1) * width else {
                            throw NativeScoreError("The evidence model returned an invalid \(head) tensor.")
                        }
                        return flat[(j * width)..<((j + 1) * width)].map(Double.init)
                    }
                    func probability(_ name: String) throws -> Double {
                        Self.sigmoid(try row(name)[0])
                    }
                    let si = tokens.symbols[index]
                    let classLogits = try row("cls")
                    let predicted = try decode("cls", index: Self.argmax(classLogits))
                    let families = Set([layout.syms[si].fam, predicted?.components(separatedBy: "_").first ?? ""])
                    var reading = SymbolReading(real: try probability("real"))
                    var heads = ["cls"]
                    if !families.isDisjoint(with: ["note", "rest"]) { heads += ["dots", "pos", "voice", "tup"] }
                    if families.contains("note") { heads += ["alter", "grace"] }
                    if families.contains("measure") { heads += ["key", "time", "clef"] }
                    for head in heads {
                        let dist = Self.softmax(try row(head))
                        let best = Self.argmax(dist)
                        reading.heads[head] = ReadingHead(value: try decode(head, index: best), probability: dist[best], distribution: dist)
                    }
                    if families.contains("note") {
                        reading.chord = try probability("chord")
                        reading.tie = try probability("tie")
                    }
                    if !families.isDisjoint(with: ["note", "rest"]) {
                        let beats = Self.softmax(try row("onset_beat"))
                        let fractions = Self.softmax(try row("onset_frac"))
                        let b = Self.argmax(beats), f = Self.argmax(fractions)
                        reading.onset = Double(b) + Double(f) / Double(fractions.count)
                        reading.onsetP = beats[b] * fractions[f]
                        reading.onsetBeatP = beats
                        reading.onsetFracP = fractions
                        reading.tupP = Self.softmax(try row("tup"))
                    }
                    readings[si] = reading
                }
            }
        }
        return ScoreReading(layout: layout, tok: readings, classes: detectorVocabulary.classes)
    }

    private func decode(_ head: String, index: Int) throws -> String? {
        switch head {
        case "pos": return String(index - 24)
        case "voice": return String(index + 1)
        case "dots": return String(index)
        case "grace": return ["none", "acc", "unacc"].indices.contains(index) ? ["none", "acc", "unacc"][index] : nil
        default:
            let key = ["cls": "CLASSES", "alter": "ALTERS", "tup": "TUPLETS", "key": "KEYS", "time": "TIMES", "clef": "CLEFS"][head] ?? ""
            guard let entries = vocabulary[key], entries.indices.contains(index) else {
                throw NativeScoreError("The model manifest has no value for \(head)[\(index)].")
            }
            return entries[index]
        }
    }

    static func window(_ arrays: [String: MLMultiArray], indices: [Int], systemOffset: Int) throws -> [String: MLMultiArray] {
        guard !indices.isEmpty else { throw NativeScoreError("An evidence window cannot be empty.") }
        var result: [String: MLMultiArray] = [:]
        let columns = arrays["col"].map(CoreMLTensor.values) ?? []
        let columnOffset = indices.compactMap { columns.indices.contains($0) ? Int(columns[$0]) : nil }.min() ?? 0
        for (name, array) in arrays {
            let shape = array.shape.map(\.intValue)
            guard shape.count >= 2, shape[0] == 1 else { throw NativeScoreError("Invalid evidence input \(name).") }
            let width = shape.dropFirst(2).reduce(1, *)
            let flat = CoreMLTensor.values(array)
            var values = [Float]()
            values.reserveCapacity(indices.count * width)
            for index in indices {
                guard index >= 0, index < shape[1] else { throw NativeScoreError("Evidence token index is out of range.") }
                for k in 0..<width {
                    let value = flat[index * width + k]
                    values.append(value - Float(name == "sys" ? systemOffset : name == "col" ? columnOffset : 0))
                }
            }
            result[name] = try CoreMLTensor.makeArray(values, shape: [1, indices.count] + shape.dropFirst(2), dataType: array.dataType)
        }
        return result
    }

    static func argmax(_ values: [Double]) -> Int {
        values.indices.max { values[$0] == values[$1] ? $0 > $1 : values[$0] < values[$1] } ?? 0
    }
    static func softmax(_ values: [Double]) -> [Double] {
        guard let maximum = values.max(), maximum.isFinite else { return Array(repeating: 0, count: values.count) }
        let expValues = values.map { exp($0 - maximum) }
        let total = expValues.reduce(0, +)
        return expValues.map { $0 / total }
    }
    static func sigmoid(_ value: Double) -> Double { 1 / (1 + exp(-value)) }
}
#endif

struct NativeScoreError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
