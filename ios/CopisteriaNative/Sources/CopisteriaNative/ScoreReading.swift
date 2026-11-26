import Foundation

// Shared intermediate representation for the native port of front.py, features.py and read.py.
// These reference types are confined to NativeScoreScanner's actor while a page is being read.
final class ScoreSymbol {
    var i: Int
    var cls: String
    var post: [Int: Double]
    var p: Double
    var n: Int
    var box: [Double]
    var attrs: [String: String] = [:]
    var attrP: [String: Double] = [:]
    var attrDist: [String: [String: Double]] = [:]
    var staff = -1
    var bar = -1
    var synthetic = false
    var det = -1
    var cand = false
    var fam: String { String(cls.split(separator: "_", maxSplits: 1)[0]) }
    var cx: Double { (box[0] + box[2]) / 2 }
    var cy: Double { (box[1] + box[3]) / 2 }
    init(i: Int, cls: String, post: [Int: Double], p: Double, n: Int, box: [Double]) {
        self.i = i; self.cls = cls; self.post = post; self.p = p; self.n = n; self.box = box
    }
}

final class ScoreStaff {
    var bars: [Int]
    var sp: Double
    var y0: Double
    var y1: Double
    var x0: Double
    var x1: Double
    var system = -1
    var pos = -1
    var lineX0: Double?
    var mid: Double { (y0 + y1) / 2 }
    init(bars: [Int], sp: Double, y0: Double, y1: Double, x0: Double, x1: Double) {
        self.bars = bars; self.sp = sp; self.y0 = y0; self.y1 = y1; self.x0 = x0; self.x1 = x1
    }
}

final class ScoreSystem {
    var staves: [Int]
    var columns: [[Int]] = []
    init(staves: [Int]) { self.staves = staves }
}

struct ScoreLayout {
    var syms: [ScoreSymbol]
    var staves: [ScoreStaff]
    var systems: [ScoreSystem]
    var sp: Double
    var width: Double
    var height: Double
    var ink: Bool
    func barBox(staff: Int, bar: Int) -> [Double] { syms[staves[staff].bars[bar]].box }
    func column(staff: Int, bar: Int) -> Int {
        let st = staves[staff]
        return systems[st.system].columns[st.pos][bar]
    }
}

struct ReadingHead {
    var value: String?
    var probability: Double
    var distribution: [Double] = []
}

struct SymbolReading {
    var real: Double
    var heads: [String: ReadingHead] = [:]
    var chord: Double = 0
    var tie: Double = 0
    var onset: Double?
    var onsetP: Double = 0
    var onsetBeatP: [Double] = []
    var onsetFracP: [Double] = []
    var tupP: [Double] = []
    func value(_ key: String) -> String? { heads[key]?.value }
    func int(_ key: String, default fallback: Int = 0) -> Int { value(key).flatMap(Int.init) ?? fallback }
    func probability(_ key: String) -> Double { heads[key]?.probability ?? 0 }
}

struct ScoreReading {
    var layout: ScoreLayout
    var tok: [Int: SymbolReading]
    var classes: [String] = []
}

struct DetectorVocabulary: Decodable, Sendable {
    let classes: [String]
    let attributes: [String: [String]]
    static let attributeOrder = ["staff_position", "stem_dir", "dots", "grace", "voice_slot"]
}
