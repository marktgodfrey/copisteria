import Foundation

extension NativeScoreWriter {
    static func voiceStarts(_ events: [ScoreEvent], restLength: Double) -> (starts: [Double?], end: Double) {
        var starts: [Double?] = [], pos = 0.0, end = 0.0, root = 0.0
        for e in events {
            if e.kind == "gap" { starts.append(nil); pos += e.dur }
            else if e.chord { starts.append(root) }
            else { starts.append(pos); root = pos; pos += e.kind == "mrest" ? restLength : e.dur; end = max(end, pos) }
        }
        return (starts, end)
    }
    static func columnLengths(_ built: [[WriterMeasure]]) -> [Double?] {
        let count = built.map(\.count).max() ?? 0
        return (0..<count).map { mi in
            var votes: [Int: Int] = [:], meters = Set<Int>()
            for part in built where part.indices.contains(mi) {
                guard let first = part[mi].staves.compactMap({ $0 }).first else { continue }
                let len = NativeScoreRhythm.length(first.state.time), short = (mi == 0 && first.marks.meter) || ["barLine_final", "barLine_repeat_end"].contains(first.marks.right ?? "")
                meters.insert(Int((len * 13440).rounded()))
                for st in part[mi].staves.compactMap({ $0 }) {
                    let end = st.voices.values.map { voiceStarts($0, restLength: len).end }.max() ?? len
                    let value = short || st.voices.isEmpty ? end : max(end, len)
                    votes[Int((value * 13440).rounded()), default: 0] += 1
                }
            }
            let winner = votes.keys.sorted().max { a, b in
                if votes[a] != votes[b] { return votes[a]! < votes[b]! }
                if meters.contains(a) != meters.contains(b) { return !meters.contains(a) }
                return a > b
            }
            return winner.map { Double($0) / 13440 }
        }
    }
    static func fitValue(_ length: Double) -> (String, Int)? {
        for type in ["long","breve","whole","half","quarter","eighth","16th","32nd","64th","128th","256","512"] {
            for dots in 0..<3 where NativeScoreRhythm.equal((NativeScoreRhythm.quarters[type] ?? 1) * (2 - pow(0.5, Double(dots))), length) { return (type, dots) }
        }
        return nil
    }
    static func chop(_ events: [ScoreEvent], at cut: Double) -> [ScoreEvent] {
        let timeline = voiceStarts(events, restLength: cut)
        guard timeline.end > cut + 1e-8 else { return events }
        var kept: [(ScoreEvent, Double)] = [], dropped: [ScoreEvent] = [], root: ScoreEvent?, shortened = false
        for (e, start) in zip(events, timeline.starts) {
            if e.kind == "gap" { continue }
            if e.chord {
                guard let root else { dropped.append(e); continue }
                if shortened { e.typ = root.typ; e.dots = root.dots; e.dur = root.dur; e.beams = [] }
                kept.append((e, start ?? 0)); continue
            }
            let start = start ?? 0, length = e.kind == "mrest" ? cut : e.dur
            root = nil; shortened = false
            if start >= cut - 1e-8 { dropped.append(e); continue }
            if start + length > cut + 1e-8 {
                guard ["note", "rest"].contains(e.kind), ["none", "other"].contains(e.tup), let fit = fitValue(cut - start) else { dropped.append(e); continue }
                e.typ = fit.0; e.dots = fit.1; e.dur = cut - start; e.beams = []; shortened = true
            }
            root = e; kept.append((e, start))
        }
        var out: [ScoreEvent] = [], cursor = 0.0
        for (e, start) in kept {
            if !e.chord {
                if !NativeScoreRhythm.equal(start, cursor) { let gap = ScoreEvent(x: e.x - 0.01, kind: "gap"); gap.voice = e.voice; gap.dur = start - cursor; out.append(gap); cursor = start }
                cursor += e.kind == "mrest" ? cut : e.dur
            }
            out.append(e)
        }
        let notes = out.filter { $0.kind == "note" }
        for d in dropped {
            if d.tieStop { notes.reversed().first { $0.tie && $0.step == d.step && $0.octave == d.octave }?.tie = false }
            for (type, num) in d.slurs where type == "stop" && !notes.isEmpty {
                let last = notes.reversed().first { !$0.chord } ?? notes.last!
                if last.slurs.contains(where: { $0.0 == "start" && $0.1 == num }) { last.slurs.removeAll { $0.0 == "start" && $0.1 == num } }
                else { last.slurs.append(("stop", num)) }
            }
        }
        let heads = notes.filter { !$0.chord && $0.grace == "none" }
        for level in Set(heads.flatMap { $0.beams.map(\.0) }).sorted() {
            var group: [ScoreEvent] = []
            for e in heads {
                let val = e.beams.first { $0.0 == level }?.1
                if val == "begin" || (val == "continue" && group.isEmpty) { group = [e]; e.beams = e.beams.map { ($0.0, $0.0 == level ? "begin" : $0.1) } }
                else if val == "continue" { group.append(e) }
                else if val == "end" { if group.isEmpty { e.beams.removeAll { $0.0 >= level } }; group = [] }
            }
            if group.count > 1 { group.last!.beams = group.last!.beams.map { ($0.0, $0.0 == level ? "end" : $0.1) } }
            else if let first = group.first { first.beams.removeAll { $0.0 >= level } }
        }
        var run: [ScoreEvent] = []
        for e in out where ["note", "rest"].contains(e.kind) && !e.chord && e.grace == "none" {
            if e.tupletMark == "start" { run = [e] }
            else if !run.isEmpty && e.tup == run[0].tup { run.append(e); if e.tupletMark == "stop" { run = [] } }
            else { run = [] }
        }
        if run.count > 1 { run.last?.tupletMark = "stop" } else { run.first?.tupletMark = "" }
        return out
    }
    static func clefXML(_ parent: ScoreElement, _ clef: String, staff: Int?) {
        let e = parent.add("clef", nil, staff.map { ["number": String($0)] } ?? [:])
        if clef == "perc" { e.add("sign", "percussion"); return }
        let sign = String(clef.prefix(1)), line = Int(String(clef.dropFirst().prefix(1))) ?? 2
        e.add("sign", ["G", "F", "C"].contains(sign) ? sign : "G"); e.add("line", String(line))
        if clef.contains("_") {
            let change = (clef.contains("15") ? 2 : 1) * (clef.hasSuffix("b") ? -1 : 1)
            e.add("clef-octave-change", String(change))
        }
    }
    static func directionXML(_ parent: ScoreElement, _ direction: ScoreDirection, staff: Int?) {
        if direction.kind == "clef" { clefXML(parent.add("attributes"), direction.payload, staff: staff); return }
        let e = parent.add("direction", nil, ["placement": direction.below ? "below" : "above"]), type = e.add("direction-type")
        switch direction.kind {
        case "dyn": type.add("dynamics").add(direction.payload)
        case "wedge": type.add("wedge", nil, ["type": direction.payload])
        case "octave":
            let p = direction.payload.components(separatedBy: ":")
            type.add("octave-shift", nil, ["type": p[0], "size": p.count > 1 ? p[1] : "8"])
        case "pedal": type.add("pedal", nil, ["type": direction.payload, "line": "yes"])
        case "segno", "coda": type.add(direction.kind)
        default: type.add("words", direction.payload)
        }
        if let staff { e.add("staff", String(staff)) }
    }
    static func noteXML(_ parent: ScoreElement, event e: ScoreEvent, duration: Int, voice: Int, staff: Int?, wholeRest: Bool) {
        let note = parent.add("note")
        if e.grace != "none" { note.add("grace", nil, e.grace == "unacc" ? ["slash": "yes"] : [:]) }
        if e.chord { note.add("chord") }
        if ["rest", "mrest"].contains(e.kind) { note.add("rest", nil, e.kind == "mrest" ? ["measure": "yes"] : [:]) }
        else if e.unpitched { let p = note.add("unpitched"); p.add("display-step", e.step); p.add("display-octave", String(e.octave)) }
        else { let p = note.add("pitch"); p.add("step", e.step); if e.alter != 0 { p.add("alter", String(e.alter)) }; p.add("octave", String(e.octave)) }
        if e.grace == "none" { note.add("duration", String(duration)) }
        if e.tieStop { note.add("tie", nil, ["type": "stop"]) }
        if e.tie { note.add("tie", nil, ["type": "start"]) }
        note.add("voice", String(voice))
        if e.kind == "mrest" { if wholeRest { note.add("type", "whole") } }
        else { note.add("type", ["256", "512"].contains(e.typ) ? e.typ + "th" : e.typ); for _ in 0..<max(0, e.dots) { note.add("dot") } }
        if !e.accidental.isEmpty { note.add("accidental", e.accidental) }
        if !["none", "other"].contains(e.tup) && e.grace == "none" {
            let ratio = e.tup.components(separatedBy: "/")
            if ratio.count == 2 { let tm = note.add("time-modification"); tm.add("actual-notes", ratio[0]); tm.add("normal-notes", ratio[1]) }
        }
        if !e.stem.isEmpty && e.kind == "note" { note.add("stem", e.stem) }
        if let staff { note.add("staff", String(staff)) }
        for (level, value) in e.beams { note.add("beam", value, ["number": String(level)]) }
        var notations: [(String, [String: String])] = []
        if e.tieStop { notations.append(("tied", ["type": "stop"])) }
        if e.tie { notations.append(("tied", ["type": "start"])) }
        notations += e.slurs.map { ("slur", ["type": $0.0, "number": String($0.1)]) }
        if !e.tupletMark.isEmpty { notations.append(("tuplet", ["type": e.tupletMark])) }
        if e.arpeggiate { notations.append(("arpeggiate", [:])) }
        let arts = e.marks.compactMap { articulations[$0] }, techs = e.marks.compactMap { technical[$0] }, orns = e.marks.compactMap { ornaments[$0] }
        if !notations.isEmpty || !arts.isEmpty || !techs.isEmpty || !orns.isEmpty || e.marks.contains("fermata") {
            let nn = note.add("notations")
            for (name, attrs) in notations { nn.add(name, nil, attrs) }
            if !orns.isEmpty { let orn = nn.add("ornaments"); for value in orns { orn.add(value) } }
            if !arts.isEmpty { let art = nn.add("articulations"); for value in arts { art.add(value) } }
            if !techs.isEmpty { let tech = nn.add("technical"); for value in techs { tech.add(value) } }
            if e.marks.contains("fermata") { nn.add("fermata") }
        }
        for lyric in e.lyrics.sorted(by: { $0.verse < $1.verse }) {
            let node = note.add("lyric", nil, ["number": String(lyric.verse), "placement": "below"])
            if !lyric.text.isEmpty {
                node.add("syllabic", lyric.syllabic)
                node.add("text", lyric.text, ["font-family": "Baskerville"])
            }
            if let extend = lyric.extend { node.add("extend", nil, ["type": extend]) }
        }
    }
    static func serialize(_ rd: ScoreReading, built: [[WriterMeasure]], plans: [[Int]], ends: [Double?]) -> String {
        func denominator(_ d: Double) -> Int {
            if NativeScoreRhythm.equal(d, 0) { return 1 }
            for n in 1...10080 where abs(d * Double(n) - (d * Double(n)).rounded(.toNearestOrEven)) < 1e-7 { return n }
            return 10080
        }
        func gcd(_ a: Int, _ b: Int) -> Int { var x = a, y = b; while y != 0 { (x, y) = (y, x % y) }; return x }
        var division = 1
        var durations = built.flatMap { $0.flatMap { $0.staves.compactMap { $0 }.flatMap { $0.voices.values.flatMap { $0.map(\.dur) } } } }
        durations += ends.compactMap { $0 }
        durations += built.flatMap { $0.compactMap { $0.staves.first.flatMap { $0 }.map { NativeScoreRhythm.length($0.state.time) } } }
        for d in Set(durations) where abs(d) > 1e-9 { let n = denominator(d); division = min(10080, division / gcd(division, n) * n) }
        func units(_ q: Double) -> Int { max(0, Int((q * Double(division)).rounded(.toNearestOrEven))) }
        let root = ScoreElement("score-partwise", nil, ["version": "4.0"])
        root.add("identification").add("encoding").add("software", "copisteria")
        let list = root.add("part-list")
        for i in plans.indices { list.add("score-part", nil, ["id": "P\(i + 1)"]).add("part-name", "Part \(i + 1)") }
        for (pi, measures) in built.enumerated() {
            let plan = plans[pi], part = root.add("part", nil, ["id": "P\(pi + 1)"])
            var lastKey: Int?, lastTime: String?, lastClefs = [String?](repeating: nil, count: plan.count), meterShown = false
            var number = 0, pendingEndings: [String] = []
            for (mi, measure) in measures.enumerated() {
                number += 1
                let meas = part.add("measure", nil, ["number": String(number)])
                guard let first = measure.staves.compactMap({ $0 }).first else {
                    if mi == 0 { let attrs = meas.add("attributes"); attrs.add("divisions", String(division)); if plan.count > 1 { attrs.add("staves", String(plan.count)) } }
                    continue
                }
                let key = first.state.key, time = first.state.time
                let clefs = measure.staves.enumerated().map { $0.element?.state.clef ?? lastClefs[$0.offset] }
                var attrs: ScoreElement?
                if mi == 0 || key != lastKey || time != lastTime || clefs != lastClefs || first.marks.multiRest != nil {
                    attrs = meas.add("attributes")
                    if mi == 0 { attrs!.add("divisions", String(division)) }
                    if mi == 0 || key != lastKey { attrs!.add("key").add("fifths", String(key)) }
                    if (mi == 0 || time != lastTime) && time != "other" {
                        let printed = measure.staves.compactMap { $0 }.contains { $0.marks.meter }; meterShown = printed
                        let parts = time.components(separatedBy: "/")
                        if parts.count == 2 { let t = attrs!.add("time", nil, printed ? [:] : ["print-object": "no"]); t.add("beats", parts[0]); t.add("beat-type", parts[1]) }
                    }
                    if mi == 0 && plan.count > 1 { attrs!.add("staves", String(plan.count)) }
                    for (i, clef) in clefs.enumerated() { if let clef, mi == 0 || clef != lastClefs[i] { clefXML(attrs!, clef, staff: plan.count > 1 ? i + 1 : nil) } }
                }
                lastKey = key; lastTime = time; lastClefs = clefs
                if let n = first.marks.multiRest, built.count == 1, n > 1 { attrs?.add("measure-style").add("multiple-rest", String(n)) }
                let barLength = NativeScoreRhythm.length(time), barEnd = ends[mi] ?? barLength
                let starts = Array(first.marks.endings.prefix(1))
                if first.marks.left != nil || !starts.isEmpty {
                    let line = meas.add("barline", nil, ["location": "left"])
                    if first.marks.left != nil { line.add("bar-style", "heavy-light") }
                    for num in starts { line.add("ending", nil, ["number": num, "type": "start"]) }
                    if first.marks.left != nil { line.add("repeat", nil, ["direction": "forward"]) }; pendingEndings = starts
                }
                let opening = mi == 0 && first.marks.meter
                let keepShort = opening || ["barLine_final", "barLine_repeat_end"].contains(first.marks.right ?? "")
                var position = 0.0, maxEnd = 0.0
                for (ki, optional) in measure.staves.enumerated() {
                    guard let st = optional else { continue }
                    let staffNo = plan.count > 1 ? ki + 1 : nil
                    if st.voices.isEmpty {
                        if position > 1e-9 { meas.add("backup").add("duration", String(units(position))); position = 0 }
                        let f = meas.add("forward"); f.add("duration", String(units(barEnd))); if let staffNo { f.add("staff", String(staffNo)) }; position = barEnd
                        continue
                    }
                    for (vi, voice) in st.voices.keys.sorted().enumerated() {
                        if position > 1e-9 { meas.add("backup").add("duration", String(units(position))); position = 0 }
                        let voiceNo = voice + 4 * ki, events = st.voices[voice]!
                        var directions = vi == 0 ? st.dirs.sorted { $0.x < $1.x } : []
                        var chordRoot: ScoreEvent?, chordLast: ScoreEvent?, chordMembers: [ScoreEvent] = []
                        for e in events.map(Optional.some) + [nil] {
                            if let e, e.kind == "note", e.chord, let root = chordRoot { root.pre += e.pre; e.pre = []; chordMembers.append(e); chordLast = e; continue }
                            if let last = chordLast, let root = chordRoot {
                                let posts = root.post + chordMembers.flatMap(\.post); root.post = []; for m in chordMembers { m.post = [] }; last.post = posts
                            }
                            chordRoot = e.flatMap { ["note", "rest"].contains($0.kind) ? $0 : nil }; chordLast = nil; chordMembers = []
                        }
                        for e in events {
                            while let d = directions.first, !(e.kind == "note" && e.chord), d.x <= e.x + 0.5 * rd.layout.staves[st.staff].sp { directionXML(meas, d, staff: staffNo); directions.removeFirst() }
                            let duration = e.kind == "mrest" ? barEnd : e.dur
                            if e.kind == "gap" {
                                if duration > 1e-9 { let f = meas.add("forward"); f.add("duration", String(units(duration))); f.add("voice", String(voiceNo)); if let staffNo { f.add("staff", String(staffNo)) } }
                                else if duration < -1e-9 { meas.add("backup").add("duration", String(units(-duration))) }
                                position += duration; continue
                            }
                            for d in e.pre { directionXML(meas, d, staff: staffNo) }
                            noteXML(meas, event: e, duration: units(duration), voice: voiceNo, staff: staffNo, wholeRest: !meterShown)
                            for d in e.post { directionXML(meas, d, staff: staffNo) }
                            if !e.chord { position += duration }
                        }
                        if vi == 0 && position < barEnd - 1e-8 && !keepShort {
                            let ne = meas.add("note", nil, ["print-object": "no"]); ne.add("rest"); ne.add("duration", String(units(barEnd - position))); ne.add("voice", String(voiceNo)); if let staffNo { ne.add("staff", String(staffNo)) }; position = barEnd
                        }
                        maxEnd = max(maxEnd, position)
                        for d in directions { directionXML(meas, d, staff: staffNo) }
                    }
                }
                if opening && maxEnd > 0 && maxEnd < barLength - 1e-8 { meas.attributes["implicit"] = "yes" }
                for (i, st) in measure.staves.enumerated() { if let clef = st?.marks.endClef { lastClefs[i] = clef } }
                if let right = first.marks.right { let line = meas.add("barline", nil, ["location": "right"]); line.add("bar-style", rightBars[right] ?? "regular"); for n in pendingEndings { line.add("ending", nil, ["number": n, "type": "stop"]) }; if right == "barLine_repeat_end" { line.add("repeat", nil, ["direction": "backward"]) }; pendingEndings = [] }
                else if !pendingEndings.isEmpty { let line = meas.add("barline", nil, ["location": "right"]); for n in pendingEndings { line.add("ending", nil, ["number": n, "type": "stop"]) }; pendingEndings = [] }
            }
        }
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + root.xml()
    }
}
