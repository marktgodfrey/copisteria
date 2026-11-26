import Foundation

/// Native port of the gallery's write.py. The evidence readings determine musical
/// content; joint rhythm decoding makes those readings consistent within each bar.
enum NativeScoreWriter {
    static let steps = Array("CDEFGAB")
    static let mid: [String: Int] = ["G2":34,"G1":36,"F4":22,"F3":24,"F5":20,"C1":32,"C2":30,"C3":28,"C4":26,"C5":24,
        "G2_8b":27,"G2_8a":41,"G2_15b":20,"G2_15a":48,"F4_8b":15,"F4_8a":29,"F4_15b":8,"F4_15a":36,"perc":34,"other":34]
    static let rightBars = ["barLine_double":"light-light", "barLine_final":"light-heavy", "barLine_repeat_end":"light-heavy", "barLine_dashed":"dashed", "barLine_dotted":"dotted"]
    static let articulations = ["artic_stacc":"staccato", "artic_acc":"accent", "artic_ten":"tenuto", "artic_marc":"strong-accent", "artic_stacciss":"staccatissimo", "artic_acc-soft":"soft-accent", "breath":"breath-mark", "caesura":"caesura"]
    static let technical = ["artic_upbow":"up-bow", "artic_dnbow":"down-bow", "artic_harm":"harmonic", "artic_open":"open-string", "artic_stop":"stopped", "artic_snap":"snap-pizzicato"]
    static let ornaments = ["trill":"trill-mark", "mordent":"mordent"]
    static let accidentalValues = ["sharp":1,"flat":-1,"natural":0,"dsharp":2,"dflat":-2,"natsharp":1,"natflat":-1]
    static let accidentalNames = ["sharp":"sharp","flat":"flat","natural":"natural","dsharp":"double-sharp","dflat":"flat-flat","natsharp":"natural-sharp","natflat":"natural-flat"]
    static let times = ["2/2","3/2","4/2","2/4","3/4","4/4","5/4","6/4","7/4","3/8","5/8","6/8","7/8","9/8","12/8","1/4","1/8","2/8","4/8","8/8","9/4","12/16"]
    static func family(_ cls: String) -> String { cls.components(separatedBy: "_")[0] }
    static func real(_ rd: ScoreReading, _ si: Int) -> Bool { (rd.tok[si]?.real ?? 0) >= 0.5 }
    static func cls(_ rd: ScoreReading, _ si: Int) -> String { rd.tok[si]?.value("cls") ?? rd.layout.syms[si].cls }
    static func clefName(_ cls: String) -> String { let s = String(cls.dropFirst(5)); return mid[s] != nil ? s : "other" }
    static func pitch(_ clef: String, _ position: Int) -> (String, Int) {
        let idx = (mid[clef] ?? 34) + position
        return (String(steps[(idx % 7 + 7) % 7]), Int(floor(Double(idx) / 7)))
    }
    static func keyAlter(_ step: String, _ fifths: Int) -> Int {
        if fifths > 0 { return "FCGDAEB".prefix(fifths).contains(step) ? 1 : 0 }
        if fifths < 0 { return "BEADGCF".prefix(-fifths).contains(step) ? -1 : 0 }
        return 0
    }
    static func plans(_ rd: ScoreReading) -> [[Int]] {
        let l = rd.layout
        guard let template = l.systems.max(by: { $0.staves.count < $1.staves.count }) else { return [] }
        var used = Set<Int>(), result: [[Int]] = []
        for s in l.syms where real(rd, s.i) && cls(rd, s.i) == "grpSym_brace" {
            let covered = template.staves.indices.filter { p in let st = l.staves[template.staves[p]]; return s.box[1] - st.sp <= st.mid && st.mid <= s.box[3] + st.sp }
            if covered.count == 2, covered[1] == covered[0] + 1, used.isDisjoint(with: covered) { used.formUnion(covered); result.append(covered) }
        }
        for p in template.staves.indices where !used.contains(p) { result.append([p]) }
        return result.sorted { $0[0] < $1[0] }
    }
    static func align(_ rd: ScoreReading, plans: [[Int]]) -> [[Int: Int]] {
        let l = rd.layout
        guard let template = l.systems.max(by: { $0.staves.count < $1.staves.count }) else { return [] }
        let k = template.staves.count, pairs = Set(plans.filter { $0.count == 2 }.map { $0[0] })
        let braces = l.syms.filter { real(rd, $0.i) && cls(rd, $0.i) == "grpSym_brace" }
        func openingClef(_ staff: Int) -> String? { l.staves[staff].bars.first.flatMap { rd.tok[$0]?.value("clef") } }
        let templateClefs = template.staves.map(openingClef)
        return l.systems.map { system in
            let n = system.staves.count
            if n == k { return Dictionary(uniqueKeysWithValues: system.staves.enumerated().map { ($0.offset, $0.element) }) }
            var own = Set<Int>()
            for s in braces {
                let covered = system.staves.indices.filter { p in let st = l.staves[system.staves[p]]; return s.box[1] - st.sp <= st.mid && st.mid <= s.box[3] + st.sp }
                if covered.count == 2 && covered[1] == covered[0] + 1 { own.insert(covered[0]) }
            }
            if !own.isEmpty && pairs.isEmpty { return Dictionary(uniqueKeysWithValues: system.staves.enumerated().map { ($0.offset, $0.element) }) }
            let clefs = system.staves.map(openingClef)
            func unary(_ i: Int, _ p: Int) -> Double {
                var v = -0.01 * Double(abs(p - i))
                if let c = clefs[i], let t = templateClefs[p] { v += c == t ? 1 : -1 }
                return v
            }
            func link(_ i: Int, _ q: Int, _ p: Int) -> Double {
                var v = 0.0
                if own.contains(i - 1) && p != q + 1 { v -= 2 }
                else if own.contains(i - 1) && pairs.contains(q) { v += 2 }
                if pairs.contains(q) && p != q + 1 { v -= 2 }
                if pairs.contains(p - 1) && q != p - 1 { v -= 2 }
                return v
            }
            guard n > 0 else { return [:] }
            var best = [[Double]](repeating: [Double](repeating: -.infinity, count: k), count: n)
            var back = [[Int]](repeating: [Int](repeating: -1, count: k), count: n)
            for p in 0...(k - n) { best[0][p] = unary(0, p) - (pairs.contains(p - 1) ? 2 : 0) }
            if n > 1 { for i in 1..<n { for p in i...(k - n + i) {
                for q in (i - 1)..<p { let v = best[i - 1][q] + link(i, q, p); if v > best[i][p] { best[i][p] = v; back[i][p] = q } }
                best[i][p] += unary(i, p)
            } } }
            var p = ((n - 1)..<k).max { best[n - 1][$0] - (pairs.contains($0) ? 2 : 0) < best[n - 1][$1] - (pairs.contains($1) ? 2 : 0) } ?? n - 1
            var places = [p]
            if n > 1 { for i in stride(from: n - 1, through: 1, by: -1) { p = back[i][p]; places.append(p) } }
            return Dictionary(uniqueKeysWithValues: zip(places.reversed(), system.staves))
        }
    }

    static func events(_ rd: ScoreReading, staff: Int, bar: Int, state: ScoreBarState) -> (events: [ScoreEvent], dirs: [ScoreDirection], marks: ScoreBarMarks) {
        let l = rd.layout, st = l.staves[staff], sp = st.sp
        let symbols = l.syms.filter { $0.staff == staff && $0.bar == bar && real(rd, $0.i) && $0.fam != "measure" }.sorted { $0.cx < $1.cx }
        let changes = symbols.filter { family(cls(rd, $0.i)) == "clef" }.map { ($0.cx, clefName(cls(rd, $0.i))) }
        let firstX = symbols.filter { ["note", "rest"].contains(family(cls(rd, $0.i))) }.map(\.cx).min() ?? .infinity
        let midClefs = changes.filter { $0.0 > firstX }
        var marks = ScoreBarMarks(); marks.endClef = midClefs.last?.1
        marks.meter = symbols.contains { family(cls(rd, $0.i)) == "meterSig" }
        let box = l.barBox(staff: staff, bar: bar)
        var events: [ScoreEvent] = [], dirs: [ScoreDirection] = [], noteMarks: [(Double, String)] = []
        for s in symbols {
            guard let r = rd.tok[s.i] else { continue }
            let c = cls(rd, s.i), f = family(c)
            if f == "note" || f == "rest" {
                let e = ScoreEvent(x: s.cx, kind: f)
                let typ = String(c.split(separator: "_", maxSplits: 1).last ?? "quarter")
                e.typ = NativeScoreRhythm.quarters[typ] != nil ? typ : "quarter"
                e.dots = r.int("dots"); e.voice = r.int("voice", default: 1); e.tup = r.value("tup") ?? "none"; e.si = s.i
                e.onset = r.onset; e.onsetP = r.onsetP; e.beatP = r.onsetBeatP; e.fracP = r.onsetFracP; e.tupP = r.tupP
                if f == "note" {
                    var clef = state.clef
                    for (x, value) in midClefs where x < s.cx { clef = value }
                    (e.step, e.octave) = pitch(clef, r.int("pos"))
                    let alter = r.value("alter") ?? "key"
                    e.alter = alter == "key" ? keyAlter(e.step, state.key) : Int(alter) ?? 0
                    e.chord = r.chord > 0.5; e.tie = r.tie > 0.5; e.grace = r.value("grace") ?? "none"; e.unpitched = clef == "perc"
                    e.stem = ["up", "down"].contains(s.attrs["stem_dir"] ?? "") ? s.attrs["stem_dir"]! : ""
                }
                events.append(e)
            } else if f == "mRest" || f == "multiRest" {
                let e = ScoreEvent(x: s.cx, kind: "mrest"); e.si = s.i; events.append(e)
                if f == "multiRest" { marks.multiRest = 1 }
            } else if f == "mRpt" || f == "multiRpt" { marks.repeatBar = true }
            else if f == "dynam" {
                let dynamic = String(c.dropFirst(6))
                if ["p","pp","ppp","pppp","ppppp","mp","mf","f","ff","fff","ffff","fffff","fp","fz","sf","sfz","sffz","sfp","sfpp","rf","rfz","pf"].contains(dynamic) {
                    dirs.append(ScoreDirection(x: s.cx, kind: "dyn", payload: dynamic, below: s.cy > st.mid))
                }
            } else if ["hairpin_cres", "hairpin_dim"].contains(c) {
                dirs.append(ScoreDirection(x: s.box[0], kind: "wedge", payload: c == "hairpin_cres" ? "crescendo" : "diminuendo", below: s.cy > st.mid))
                dirs.append(ScoreDirection(x: s.box[2], kind: "wedge", payload: "stop", below: s.cy > st.mid))
            } else if ["breath", "caesura"].contains(c) {
                events.filter { $0.kind == "note" && $0.x < s.cx && s.cx - $0.x < 5 * sp }.max { $0.x < $1.x }?.marks.append(c)
            } else if articulations[c] != nil || technical[c] != nil || ornaments[c] != nil || c == "fermata" { noteMarks.append((s.cx, c)) }
            else if f == "barLine" {
                if c == "barLine_repeat_start" && s.cx < (box[0] + box[2]) / 2 { marks.left = "repeat_start" }
                else if rightBars[c] != nil && s.cx >= (box[0] + box[2]) / 2 { marks.right = c }
            } else if f == "ending" { marks.endings.append(String(c.dropFirst(7))) }
            else if f == "clef" && s.cx > firstX { dirs.append(ScoreDirection(x: s.cx, kind: "clef", payload: clefName(c), below: false)) }
        }
        decodeAlters(rd, symbols: symbols, events: events, spacing: sp)
        for (x, c) in noteMarks { events.filter { $0.kind == "note" && abs($0.x - x) < 1.5 * sp }.min { abs($0.x - x) < abs($1.x - x) }?.marks.append(c) }
        return (events, dirs, marks)
    }
    static func decodeAlters(_ rd: ScoreReading, symbols: [ScoreSymbol], events: [ScoreEvent], spacing: Double) {
        let heads = events.filter { $0.kind == "note" && !$0.unpitched }
        var pairs: [(Double, Int, Int, Int, String)] = []
        for s in symbols {
            let c = cls(rd, s.i), kind = String(c.dropFirst(6))
            guard family(c) == "accid", let alter = accidentalValues[kind] else { continue }
            let y = s.cy + (["flat", "dflat", "natflat"].contains(kind) ? 0.46 * spacing : 0)
            for e in heads {
                let h = rd.layout.syms[e.si], gap = h.box[0] - s.box[2], dy = abs(h.cy - y)
                if gap > -0.5 * spacing && gap < 5 * spacing && dy < 0.4 * spacing { pairs.append((3 * dy / spacing + max(0, gap) / spacing, s.i, e.si, alter, kind)) }
            }
        }
        pairs.sort { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
        var glyph: [Int: (Int, String)] = [:], used = Set<Int>(), held: [String: Int] = [:]
        for pair in pairs where !used.contains(pair.1) && glyph[pair.2] == nil { used.insert(pair.1); glyph[pair.2] = (pair.3, pair.4) }
        for e in heads.sorted(by: { rd.layout.syms[$0.si].cx < rd.layout.syms[$1.si].cx }) {
            let line = "\(e.step)\(e.octave)"
            var rule: Int?, kind: String?
            if let g = glyph[e.si] { rule = g.0; kind = g.1; held[line] = g.0 } else { rule = held[line] }
            guard let rule else { continue }
            if rule != e.alter && (rd.tok[e.si]?.probability("alter") ?? 0) < 0.97 { e.alter = rule }
            if let kind, accidentalValues[kind] == e.alter { e.accidental = accidentalNames[kind] ?? "" }
        }
    }

    static func build(_ rd: ScoreReading, plans: [[Int]], places: [[Int: Int]], opening: String?) -> (built: [[WriterMeasure]], scores: [Double]) {
        let l = rd.layout
        let columns = l.systems.enumerated().flatMap { i, s in (0..<(1 + (s.columns.flatMap { $0 }.max() ?? -1))).map { (i, $0) } }
        var built: [[WriterMeasure]] = [], scores: [Double] = []
        for plan in plans {
            var states = [ScoreBarState](repeating: ScoreBarState(), count: plan.count), first = [Bool](repeating: true, count: plan.count)
            var previousEvents: [[ScoreEvent]?] = [nil, nil]
            if plan.count > previousEvents.count { previousEvents += [Array<ScoreEvent>?](repeating: nil, count: plan.count - previousEvents.count) }
            var measures: [WriterMeasure] = []
            for (systemIndex, column) in columns {
                let system = l.systems[systemIndex]
                var measure = WriterMeasure(staves: [])
                for (ki, position) in plan.enumerated() {
                    guard let staff = places[systemIndex][position], let pos = system.staves.firstIndex(of: staff) else { measure.staves.append(nil); continue }
                    let bars = system.columns[pos].indices.filter { system.columns[pos][$0] == column && l.staves[staff].bars.indices.contains($0) }
                    guard let bar = bars.first else { measure.staves.append(nil); continue }
                    if let reading = rd.tok[l.staves[staff].bars[bar]] {
                        if let key = reading.value("key").flatMap(Int.init) { states[ki].key = key }
                        if let time = reading.value("time") { states[ki].time = time }
                        if let clef = reading.value("clef") { states[ki].clef = clef }
                    }
                    if first[ki] { first[ki] = false; if let opening { states[ki].time = opening } }
                    var ev = events(rd, staff: staff, bar: bar, state: states[ki])
                    for more in bars.dropFirst() {
                        let extra = events(rd, staff: staff, bar: more, state: states[ki]); ev.events += extra.events; ev.dirs += extra.dirs
                        ev.marks.right = extra.marks.right ?? ev.marks.right; ev.marks.endings += extra.marks.endings
                        ev.marks.endClef = extra.marks.endClef ?? ev.marks.endClef; ev.marks.repeatBar = ev.marks.repeatBar || extra.marks.repeatBar
                    }
                    if ev.marks.repeatBar && ev.events.isEmpty, let previous = previousEvents[ki] {
                        ev.events = previous.map { event in let e = event.clone(); e.tie = false; e.tieStop = false; e.marks = []; e.beams = []; e.slurs = []; e.pre = []; e.post = []; e.copied = true; return e }
                    }
                    let voices = NativeScoreRhythm.voices(ev.events, spacing: l.staves[staff].sp, singleStaffPart: plan.count == 1,
                                                         barLength: NativeScoreRhythm.length(states[ki].time), scores: &scores)
                    if !ev.events.isEmpty { previousEvents[ki] = ev.events }
                    measure.staves.append(WriterStaffBar(staff: staff, bar: bar, voices: voices, dirs: ev.dirs, marks: ev.marks, state: states[ki]))
                    if let clef = ev.marks.endClef { states[ki].clef = clef }
                }
                measures.append(measure)
            }
            built.append(measures)
        }
        return (built, scores)
    }
    static func pageMeter(_ rd: ScoreReading, plans: [[Int]], places: [[Int: Int]]) -> String? {
        guard let firstSystem = rd.layout.systems.first else { return nil }
        let distributions = firstSystem.staves.compactMap { rd.layout.staves[$0].bars.first }.compactMap { rd.tok[$0]?.heads["time"]?.distribution }.filter { $0.count >= times.count }
        guard !distributions.isEmpty else { return nil }
        let probabilities = times.indices.map { i in distributions.reduce(0) { $0 + $1[i] } / Double(distributions.count) }
        let z = max(1e-12, probabilities.reduce(0, +))
        var lengths: [Double: String] = [:]
        for i in times.indices.sorted(by: { probabilities[$0] == probabilities[$1] ? $0 < $1 : probabilities[$0] > probabilities[$1] }) {
            let len = NativeScoreRhythm.length(times[i]); if lengths[len] == nil && lengths.count < 6 { lengths[len] = times[i] }
        }
        var runs: [Double: [Double]] = [:]
        for (len, time) in lengths { runs[len] = build(rd, plans: plans, places: places, opening: time).scores }
        let n = runs.values.map(\.count).min() ?? 0
        var fit = lengths.mapValues { _ in 0.0 }
        for i in 0..<n {
            let best = runs.values.map { $0[i] }.max() ?? 0
            for len in lengths.keys { fit[len, default: 0] += max((runs[len]?[i] ?? 0) - best, log(0.01)) }
        }
        return times.indices.filter { fit[NativeScoreRhythm.length(times[$0])] != nil }.max { a, b in
            log(max(probabilities[a] / z, 1e-9)) + (fit[NativeScoreRhythm.length(times[a])] ?? 0) < log(max(probabilities[b] / z, 1e-9)) + (fit[NativeScoreRhythm.length(times[b])] ?? 0)
        }.map { times[$0] }
    }

    static func write(_ reading: ScoreReading) throws -> String {
        try writeWithLyrics(reading, text: []).musicXML
    }

    static func writeWithLyrics(_ reading: ScoreReading, text: [LyricTextBox]) throws -> (musicXML: String, lyrics: LyricAlignmentReport) {
        let plans = plans(reading)
        guard !plans.isEmpty else { throw NativeScoreError("No staff systems were detected.") }
        let places = align(reading, plans: plans)
        let built = build(reading, plans: plans, places: places, opening: pageMeter(reading, plans: plans, places: places)).built
        attachTies(reading, built: built)
        attachMarks(reading, built: built, plans: plans, places: places)
        let ends = columnLengths(built)
        for part in built { for (mi, measure) in part.enumerated() { if let end = ends[mi] { for st in measure.staves.compactMap({ $0 }) {
            for voice in st.voices.keys { st.voices[voice] = chop(st.voices[voice]!, at: end) }
        } } } }
        let lyrics = NativeLyricAlignment.attach(text, layout: reading.layout, built: built)
        return (serialize(reading, built: built, plans: plans, ends: ends), lyrics)
    }
}
