import Foundation

extension NativeScoreWriter {
    static func attachTies(_ rd: ScoreReading, built: [[WriterMeasure]]) {
        let l = rd.layout
        var pairs: [(ScoreEvent, ScoreEvent?, Bool)] = []
        for part in built {
            let count = part.map { $0.staves.count }.max() ?? 0
            for ki in 0..<count {
                var streams: [Int: [ScoreEvent]] = [:]
                for measure in part where measure.staves.indices.contains(ki) {
                    if let staff = measure.staves[ki] { for (voice, evs) in staff.voices { streams[voice, default: []] += evs } }
                }
                for voice in streams.keys.sorted() {
                    let evs = streams[voice]!
                    var group = -1, groups: [Int] = []
                    for e in evs { if !(e.kind == "note" && e.chord) { group += 1 }; groups.append(group) }
                    for (i, e) in evs.enumerated() where e.kind == "note" && e.tie {
                        var partner: ScoreEvent?, next = false
                        if i + 1 < min(i + 12, evs.count) { for j in (i + 1)..<min(i + 12, evs.count) {
                            let f = evs[j]
                            if f.kind == "note" && f.step == e.step && f.octave == e.octave { partner = f; next = groups[j] == groups[i] + 1; break }
                        } }
                        pairs.append((e, partner, next))
                    }
                }
            }
        }
        let curves = l.syms.filter { $0.staff >= 0 && real(rd, $0.i) && cls(rd, $0.i) == "curve" }
        func beside(_ c: ScoreSymbol, _ a: ScoreSymbol, reach: Double = 0.5) -> Bool {
            let sp = l.staves[a.staff].sp
            return max(c.box[1] - a.cy, a.cy - c.box[3]) <= 2 * sp && a.box[0] - reach * sp <= c.box[0] && c.box[0] <= a.box[2] + 1.5 * sp
        }
        var edges: [(Double, Int, Int)] = []
        for (n, pair) in pairs.enumerated() {
            guard let f = pair.1, pair.0.si >= 0, f.si >= 0 else { continue }
            let a = l.syms[pair.0.si], z = l.syms[f.si], st = l.staves[a.staff], sp = st.sp
            let across = l.staves[z.staff].system != st.system
            for c in curves where c.staff == a.staff && beside(c, a) {
                if across && c.box[2] < st.x1 - 3 * sp { continue }
                if !across && !(z.box[0] - 1.5 * sp <= c.box[2] && c.box[2] <= z.box[2] + 0.5 * sp) { continue }
                edges.append(((abs(c.cy - a.cy) + abs(c.box[0] - a.box[2])) / sp, n, c.i))
            }
        }
        edges.sort { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
        var kept = Set<Int>(), used = Set<Int>()
        for (_, n, curve) in edges where !kept.contains(n) && !used.contains(curve) { kept.insert(n); used.insert(curve) }
        for (n, pair) in pairs.enumerated() where !kept.contains(n) {
            guard let f = pair.1 else { continue }
            if pair.0.si < 0 || f.si < 0 { if pair.2 { kept.insert(n) }; continue }
            let a = l.syms[pair.0.si], z = l.syms[f.si], sp = l.staves[a.staff].sp
            let far = l.staves[z.staff].system != l.staves[a.staff].system || z.box[0] - a.box[2] > 6 * sp
            let slur = curves.contains { !used.contains($0.i) && $0.staff == a.staff && beside($0, a, reach: 1.5) }
            if !(far && !pair.2) && !slur { kept.insert(n) }
        }
        for (n, pair) in pairs.enumerated() {
            if !kept.contains(n) { pair.0.tie = false }
            else if let f = pair.1 { f.tieStop = true; f.alter = pair.0.alter }
        }
    }

    static func attachMarks(_ rd: ScoreReading, built: [[WriterMeasure]], plans: [[Int]], places: [[Int: Int]]) {
        let l = rd.layout
        var notesOn: [Int: [ScoreEvent]] = [:]
        for part in built { for measure in part { for st in measure.staves.compactMap({ $0 }) { for events in st.voices.values {
            for e in events where e.kind == "note" && !e.copied && e.si >= 0 { notesOn[l.syms[e.si].staff, default: []].append(e) }
        } } } }
        for staff in notesOn.keys { notesOn[staff]?.sort { $0.x < $1.x } }
        let spanners = l.syms.filter { $0.staff >= 0 && real(rd, $0.i) }
        var slot: [Int: Int] = [:], partOf: [Int: Int] = [:]
        for place in places { for (p, k) in place { slot[k] = p } }
        for (pi, plan) in plans.enumerated() { for p in plan { partOf[p] = pi } }
        let beamLevel = ["eighth": 1, "16th": 2, "32nd": 3, "64th": 4, "128th": 5]
        var claimed = Set<ObjectIdentifier>()
        for beam in spanners.filter({ cls(rd, $0.i) == "beam" }).sorted(by: { $0.box[0] < $1.box[0] }) {
            let st = l.staves[beam.staff], sp = st.sp
            var nearby = [beam.staff]
            for k in [beam.staff - 1, beam.staff + 1] where l.staves.indices.contains(k) && l.staves[k].system == st.system {
                if let a = slot[k], let b = slot[beam.staff], partOf[a] == partOf[b] { nearby.append(k) }
            }
            let under = nearby.flatMap { k in (notesOn[k] ?? []).filter { e in
                guard !e.chord, e.grace == "none", !claimed.contains(ObjectIdentifier(e)), beamLevel[e.typ] != nil else { return false }
                let head = l.syms[e.si], x = beam.cy < head.cy ? head.box[2] : head.box[0]
                return beam.box[0] - 0.7 * sp <= x && x <= beam.box[2] + 0.7 * sp && abs(head.cy - beam.cy) <= (k == beam.staff ? 8 : 4.5) * sp
            } }
            guard under.count >= 2 else { continue }
            let counts = Dictionary(grouping: under, by: \.voice).mapValues(\.count)
            guard let voice = counts.keys.sorted().max(by: { counts[$0]! < counts[$1]! }) else { continue }
            let group = under.filter { $0.voice == voice }.sorted { $0.x < $1.x }
            guard group.count >= 2 else { continue }
            let levels = group.map { beamLevel[$0.typ]! }
            for level in 1...(levels.max() ?? 1) {
                for (i, e) in group.enumerated() where levels[i] >= level {
                    let previous = i > 0 && levels[i - 1] >= level, next = i + 1 < group.count && levels[i + 1] >= level
                    var value = previous && next ? "continue" : next ? "begin" : previous ? "end" : i + 1 < group.count ? "forward hook" : "backward hook"
                    if level == 1 && value.hasSuffix("hook") { value = i == 0 ? "begin" : "end" }
                    e.beams.append((level, value))
                }
            }
            for e in group { claimed.insert(ObjectIdentifier(e)); if e.stem.isEmpty { e.stem = beam.cy < l.syms[e.si].cy ? "up" : "down" } }
        }
        func eventOrder(_ e: ScoreEvent) -> (Int, Double) { (l.staves[l.syms[e.si].staff].system, e.x) }
        func nextFirst(_ staff: Int) -> ScoreEvent? {
            let system = l.staves[staff].system
            guard places.indices.contains(system + 1), let p = places[system].first(where: { $0.value == staff })?.key, let k = places[system + 1][p] else { return nil }
            return notesOn[k]?.first
        }
        var numbers: [Int: [((Int, Double), Int)]] = [:]
        for curve in spanners.filter({ cls(rd, $0.i) == "curve" }).sorted(by: { ($0.staff, $0.box[0]) < ($1.staff, $1.box[0]) }) {
            let st = l.staves[curve.staff], sp = st.sp
            let candidates = (notesOn[curve.staff] ?? []).filter { abs(l.syms[$0.si].cy - curve.cy) <= 7 * sp }
            guard !candidates.isEmpty else { continue }
            let near = candidates.filter { curve.box[0] - sp <= l.syms[$0.si].cx && l.syms[$0.si].cx <= curve.box[2] + sp }.map { l.syms[$0.si].cy }.sorted()
            let over = !near.isEmpty && curve.cy < near[near.count / 2], yEnd = over ? curve.box[3] : curve.box[1]
            func cost(_ e: ScoreEvent, _ x: Double) -> Double { let s = l.syms[e.si]; return abs(s.cx - x) / sp + 0.5 * abs(s.cy - yEnd) / sp }
            let a = candidates.min { cost($0, curve.box[0]) < cost($1, curve.box[0]) }!
            var z = candidates.min { cost($0, curve.box[2]) < cost($1, curve.box[2]) }!
            if abs(l.syms[a.si].cx - curve.box[0]) > 2.5 * sp { continue }
            if abs(l.syms[z.si].cx - curve.box[2]) > 2.5 * sp {
                guard curve.box[2] >= st.x1 - 3 * sp, let next = nextFirst(curve.staff) else { continue }; z = next
            }
            if a === z || (a.tie && a.step == z.step && a.octave == z.octave) { continue }
            let busy = numbers[curve.staff, default: []].filter { $0.0 >= eventOrder(a) }.map(\.1)
            let num = (1...6).first { !busy.contains($0) } ?? 1
            numbers[curve.staff, default: []].append((eventOrder(z), num)); a.slurs.append(("start", num)); z.slurs.append(("stop", num))
        }
        let octaves = ["octave_8a": (1, "down", 8), "octave_8b": (-1, "up", 8), "octave_15a": (2, "down", 15), "octave_15b": (-2, "up", 15)]
        for s in spanners {
            let c = cls(rd, s.i), sp = l.staves[s.staff].sp, events = notesOn[s.staff] ?? []
            if c == "arpeg" {
                for e in events { let head = l.syms[e.si]; if s.box[2] - 0.5 * sp <= head.cx && head.cx <= s.box[2] + 3 * sp && s.box[1] - sp <= head.cy && head.cy <= s.box[3] + sp { e.arpeggiate = true } }
            } else if octaves[c] != nil || c == "octave_8" {
                let (shift, type, size) = octaves[c] ?? (s.cy < l.staves[s.staff].mid ? (1, "down", 8) : (-1, "up", 8))
                let inside = events.filter { s.box[0] - sp <= l.syms[$0.si].cx && l.syms[$0.si].cx <= s.box[2] + sp }
                if let first = inside.first, let last = inside.last {
                    for e in inside { e.octave += shift }
                    first.pre.append(ScoreDirection(x: first.x, kind: "octave", payload: "\(type):\(size)", below: shift < 0))
                    last.post.append(ScoreDirection(x: last.x, kind: "octave", payload: "stop:\(size)", below: shift < 0))
                }
            } else if c == "pedal" {
                let inside = events.filter { s.box[0] - sp <= l.syms[$0.si].cx && l.syms[$0.si].cx <= s.box[2] + sp }
                if let first = inside.first, let last = inside.last { first.pre.append(ScoreDirection(x: first.x, kind: "pedal", payload: "start", below: true)); last.post.append(ScoreDirection(x: last.x, kind: "pedal", payload: "stop", below: true)) }
            } else if ["repeatMark_segno", "repeatMark_coda"].contains(c), let e = events.min(by: { abs(l.syms[$0.si].cx - s.cx) < abs(l.syms[$1.si].cx - s.cx) }) {
                e.pre.append(ScoreDirection(x: e.x, kind: c.hasSuffix("segno") ? "segno" : "coda", payload: "", below: false))
            }
        }
    }
}
