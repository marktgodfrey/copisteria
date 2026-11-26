import Foundation
import CoreML

struct EvidenceTokens {
    let symbols: [Int]
    let systems: [Int]
    let inputs: [String: MLMultiArray]
}

/// Builds the raw arrays consumed by the Python evidence model, in page reading order.
enum NativeScoreFeatures {
    static func arrays(layout: ScoreLayout, vocabulary: DetectorVocabulary) throws -> EvidenceTokens {
        let families = Array(Set(vocabulary.classes.map { String($0.split(separator: "_", maxSplits: 1)[0]) })).sorted()
        let famID = Dictionary(uniqueKeysWithValues: families.enumerated().map { ($0.element, $0.offset) })
        let tokens = layout.syms.filter { $0.staff >= 0 }.sorted { a, b in
            let sa = layout.staves[a.staff], sb = layout.staves[b.staff]
            if sa.system != sb.system { return sa.system < sb.system }
            if sa.pos != sb.pos { return sa.pos < sb.pos }
            if a.bar != b.bar { return a.bar < b.bar }
            if (a.fam == "measure") != (b.fam == "measure") { return a.fam == "measure" }
            return a.cx == b.cx ? a.cy < b.cy : a.cx < b.cx
        }
        guard tokens.allSatisfy({ layout.staves.indices.contains($0.staff) && layout.staves[$0.staff].system >= 0 && layout.staves[$0.staff].system < layout.systems.count && layout.staves[$0.staff].bars.indices.contains($0.bar) }) else {
            let bad = tokens.first { !layout.staves.indices.contains($0.staff) || !layout.staves[$0.staff].bars.indices.contains($0.bar) }
            throw NativeScoreError("Assigned token references a missing staff or bar: symbol=\(bad?.i ?? -1) class=\(bad?.cls ?? "?") staff=\(bad?.staff ?? -1) bar=\(bad?.bar ?? -1) staffCount=\(layout.staves.count) barCount=\(bad.flatMap { layout.staves.indices.contains($0.staff) ? layout.staves[$0.staff].bars.count : nil } ?? -1)")
        }
        var sysOffsets: [Int] = [], off = 0
        for system in layout.systems {
            sysOffsets.append(off)
            let maxCol = system.columns.flatMap { $0 }.max() ?? 0
            off += maxCol + 1
        }
        let n = tokens.count
        var barCounts: [Int: [Int: Int]] = [:]
        for symbol in layout.syms {
            barCounts[symbol.staff, default: [:]][symbol.bar, default: 0] += 1
        }
        var data: [String: [Float]] = [:]
        func make(_ key: String, _ width: Int) { data[key] = [Float](repeating: 0, count: n * width) }
        make("fam", 1); make("cls_ids", 3); make("cls_p", 3); make("p", 1); make("geo", 13)
        make("staffpos", 1); make("nstaves", 1); make("sys", 1); make("col", 1); make("staff", 1); make("pos_v", 1); make("pos_p", 1)
        make("dots_p", 4); make("voice_p", 4); make("grace_p", 3); make("stem_p", 3)
        for (t, s) in tokens.enumerated() {
            let st = layout.staves[s.staff], system = layout.systems[st.system], bar = layout.syms[st.bars[s.bar]]
            guard system.staves.indices.contains(st.pos), system.columns.indices.contains(st.pos), system.columns[st.pos].indices.contains(s.bar) else {
                throw NativeScoreError("Assigned token \(s.i) references missing system column (staff=\(s.staff), bar=\(s.bar), pos=\(st.pos)).")
            }
            let sp = bar.synthetic ? st.sp : max(1, (bar.box[3] - bar.box[1]) / 4)
            let mid = bar.synthetic ? st.mid : (bar.box[1] + bar.box[3]) / 2
            let sx0 = system.staves.map { layout.staves[$0].x0 }.min() ?? st.x0
            let sx1 = system.staves.map { layout.staves[$0].x1 }.max() ?? st.x1
            let sy0 = system.staves.map { layout.staves[$0].y0 }.min() ?? st.y0
            let sy1 = system.staves.map { layout.staves[$0].y1 }.max() ?? st.y1
            let barCount = barCounts[s.staff]?[s.bar] ?? 0
            data["fam"]![t] = Float(famID[s.fam] ?? 0)
            for (j, pair) in s.post.sorted(by: { $0.value > $1.value }).prefix(3).enumerated() {
                data["cls_ids"]![t * 3 + j] = Float(pair.key); data["cls_p"]![t * 3 + j] = Float(pair.value)
            }
            data["p"]![t] = Float(s.synthetic ? 0.5 : s.p)
            let g = [
                (s.cx - bar.box[0]) / sp / 10, (s.cx - bar.box[0]) / max(1, bar.box[2] - bar.box[0]),
                (mid - s.cy) / (sp / 2) / 10, (s.box[2] - s.box[0]) / sp / 10,
                (s.box[3] - s.box[1]) / sp / 10, (bar.box[2] - bar.box[0]) / sp / 50,
                (s.cx - sx0) / max(1, sx1 - sx0), sy1 > sy0 ? (s.cy - sy0) / (sy1 - sy0) : 0,
                s.bar == 0 ? 1 : 0, s.bar == st.bars.count - 1 ? 1 : 0, s.synthetic ? 1 : 0,
                Double(min(s.n, 4)) / 4, Double(min(barCount, 64)) / 64,
            ]
            for j in 0..<13 { data["geo"]![t * 13 + j] = Float(g[j]) }
            data["staffpos"]![t] = Float(min(st.pos, 15)); data["nstaves"]![t] = Float(min(system.staves.count, 16))
            data["sys"]![t] = Float(st.system); data["staff"]![t] = Float(s.staff); data["col"]![t] = Float(sysOffsets[st.system] + system.columns[st.pos][s.bar])
            data["pos_v"]![t] = -99
            if s.fam == "note" || s.fam == "rest" {
                if let p = s.attrs["staff_position"], let v = Int(p), abs(v) < 22 { data["pos_v"]![t] = Float(v); data["pos_p"]![t] = Float(s.attrP["staff_position"] ?? 1) }
                fill(&data["dots_p"]!, t, 4, distribution(s, "dots", vocab: ["<na>", "1", "2", "3", "4"], fold: ["<na>":0,"1":1,"2":2,"3":3,"4":3]))
                fill(&data["voice_p"]!, t, 4, distribution(s, "voice_slot", vocab: ["<na>", "1", "2", "3", "4", "5", "6", "7", "8"], fold: ["1":0,"2":1,"3":2,"4":3,"5":3,"6":3,"7":3,"8":3]))
                fill(&data["grace_p"]!, t, 3, distribution(s, "grace", vocab: ["<na>", "acc", "unacc"], fold: ["<na>":0,"acc":1,"unacc":2]))
                fill(&data["stem_p"]!, t, 3, distribution(s, "stem_dir", vocab: ["<na>", "down", "up", "both"], fold: ["down":0,"up":1,"both":2]))
            }
        }
        var inputs: [String: MLMultiArray] = [:]
        let dimensions: [String: [Int]] = ["fam":[n], "cls_ids":[n,3], "cls_p":[n,3], "p":[n], "geo":[n,13],
            "staffpos":[n], "nstaves":[n], "sys":[n], "col":[n], "staff":[n], "pos_v":[n], "pos_p":[n], "dots_p":[n,4],
            "voice_p":[n,4], "grace_p":[n,3], "stem_p":[n,3]]
        let integerKeys: Set<String> = ["fam", "cls_ids", "staffpos", "nstaves", "sys", "col", "staff", "pos_v"]
        for (key, values) in data {
            let array = try CoreMLTensor.makeArray(values, shape: [1] + dimensions[key]!, dataType: integerKeys.contains(key) ? .int32 : .float32)
            inputs[key] = array
        }
        for key in ["cls_mask", "attr_mask"] {
            let array = try MLMultiArray(shape: [1, NSNumber(value: n)], dataType: .int32)
            for i in 0..<n { array[i] = 0 }
            inputs[key] = array
        }
        let pad = try MLMultiArray(shape: [1, NSNumber(value: n)], dataType: .int32)
        for i in 0..<n { pad[i] = 0 }
        inputs["pad"] = pad
        return EvidenceTokens(symbols: tokens.map(\.i), systems: tokens.map { layout.staves[$0.staff].system }, inputs: inputs)
    }

    private static func distribution(_ s: ScoreSymbol, _ key: String, vocab: [String], fold: [String: Int]) -> [Float] {
        let source = s.attrDist[key] ?? [s.attrs[key] ?? (key == "voice_slot" ? "1" : "<na>"): 1]
        var out = [Float](repeating: 0, count: key == "dots" || key == "voice_slot" ? 4 : 3)
        for (value, p) in source where vocab.contains(value) { if let slot = fold[value], out.indices.contains(slot) { out[slot] += Float(p) } }
        let sum = out.reduce(0, +); return sum > 0 ? out.map { $0 / sum } : out
    }
    private static func fill(_ dst: inout [Float], _ row: Int, _ width: Int, _ values: [Float]) { for j in 0..<width { dst[row * width + j] = values[j] } }
}
