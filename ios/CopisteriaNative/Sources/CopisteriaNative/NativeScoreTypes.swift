import Foundation

// Writer IR corresponds to write.Event, preserving identity for chord and spanner attachment.
final class ScoreEvent {
    var x: Double
    var kind: String
    var typ = "quarter"
    var dots = 0
    var voice = 1
    var chord = false
    var grace = "none"
    var tup = "none"
    var step = "C"
    var octave = 4
    var alter = 0
    var tie = false
    var tieStop = false
    var unpitched = false
    var marks: [String] = []
    var dur = 1.0
    var si = -1
    var tupletMark = ""
    var accidental = ""
    var stem = ""
    var beams: [(Int, String)] = []
    var slurs: [(String, Int)] = []
    var arpeggiate = false
    var pre: [ScoreDirection] = []
    var post: [ScoreDirection] = []
    var copied = false
    var onset: Double?
    var onsetP = 0.0
    var beatP: [Double] = []
    var fracP: [Double] = []
    var tupP: [Double] = []
    var lyrics: [ScoreLyric] = []
    init(x: Double, kind: String) { self.x = x; self.kind = kind }
    func clone() -> ScoreEvent {
        let e = ScoreEvent(x: x, kind: kind)
        e.typ = typ; e.dots = dots; e.voice = voice; e.chord = chord; e.grace = grace; e.tup = tup
        e.step = step; e.octave = octave; e.alter = alter; e.tie = tie; e.tieStop = tieStop; e.unpitched = unpitched
        e.marks = marks; e.dur = dur; e.si = si; e.tupletMark = tupletMark; e.accidental = accidental; e.stem = stem
        e.beams = beams; e.slurs = slurs; e.arpeggiate = arpeggiate; e.pre = pre; e.post = post; e.copied = copied
        e.onset = onset; e.onsetP = onsetP; e.beatP = beatP; e.fracP = fracP; e.tupP = tupP
        e.lyrics = lyrics
        return e
    }
}

struct ScoreLyric {
    var verse: Int
    var text: String
    var syllabic: String = "single"
    var extend: String? = nil
}
struct ScoreDirection {
    var x: Double
    var kind: String
    var payload: String
    var below: Bool
}
struct ScoreBarMarks {
    var left: String?
    var right: String?
    var endings: [String] = []
    var multiRest: Int?
    var repeatBar = false
    var endClef: String?
    var meter = false
}
struct ScoreBarState {
    var key = 0
    var time = "4/4"
    var clef = "G2"
}
final class WriterStaffBar {
    let staff: Int
    let bar: Int
    var voices: [Int: [ScoreEvent]]
    let dirs: [ScoreDirection]
    let marks: ScoreBarMarks
    let state: ScoreBarState
    init(staff: Int, bar: Int, voices: [Int: [ScoreEvent]], dirs: [ScoreDirection], marks: ScoreBarMarks, state: ScoreBarState) {
        self.staff = staff; self.bar = bar; self.voices = voices; self.dirs = dirs; self.marks = marks; self.state = state
    }
}
struct WriterMeasure { var staves: [WriterStaffBar?] }

final class ScoreElement {
    let name: String
    var attributes: [String: String]
    var text: String?
    var children: [ScoreElement] = []
    init(_ name: String, _ text: String? = nil, _ attributes: [String: String] = [:]) {
        self.name = name; self.text = text; self.attributes = attributes
    }
    @discardableResult func add(_ name: String, _ text: String? = nil, _ attributes: [String: String] = [:]) -> ScoreElement {
        let e = ScoreElement(name, text, attributes); children.append(e); return e
    }
    func xml() -> String {
        let attrs = attributes.sorted { $0.key < $1.key }.map { " \($0.key)=\"\(Self.escape($0.value))\"" }.joined()
        if children.isEmpty && text == nil { return "<\(name)\(attrs)/>" }
        return "<\(name)\(attrs)>\(text.map(Self.escape) ?? "")\(children.map { $0.xml() }.joined())</\(name)>"
    }
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
