import Foundation

/// Port of write._decode_rhythm and _voices. Time is measured in quarters;
/// the evidence model's onset grid is exactly 48 positions per quarter.
enum NativeScoreRhythm {
    static let quarters: [String: Double] = ["long": 16, "breve": 8, "whole": 4, "half": 2, "quarter": 1,
        "eighth": 0.5, "16th": 0.25, "32nd": 0.125, "64th": 0.0625, "128th": 0.03125, "256": 0.015625, "512": 0.0078125]
    static let tuplets = ["none", "3/2", "2/3", "5/4", "6/4", "4/3", "7/4", "other"]
    static func duration(_ e: ScoreEvent, tuplet: String? = nil) -> Double {
        var d = (quarters[e.typ] ?? 1) * (2 - pow(0.5, Double(e.dots)))
        let ratio = (tuplet ?? e.tup).split(separator: "/").compactMap { Double($0) }
        if ratio.count == 2, ratio[0] > 0 { d *= ratio[1] / ratio[0] }
        return d
    }
    static func length(_ time: String) -> Double { NativeScoreRevision.barLength(time) ?? 4 }
    static func equal(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-8 }
    static func argmax(_ a: [Double]) -> Int {
        var best = 0
        for i in a.indices where a[i] > a[best] { best = i }
        return best
    }
    @discardableResult static func decode(_ order: [ScoreEvent], strict: Bool = false, barLength: Double? = nil) -> Double? {
        let evs = order.filter { $0.grace == "none" && ["note", "rest"].contains($0.kind) && !$0.beatP.isEmpty && !$0.fracP.isEmpty }
        guard !evs.isEmpty else { return nil }
        let k = 768, neg = -1e18
        let end48 = barLength.map { Int(($0 * 48).rounded(.toNearestOrEven)) } ?? k
        func emit(_ e: ScoreEvent) -> [Double] {
            var out = [Double](repeating: log(1e-6) * 2, count: k)
            for b in 0..<min(16, e.beatP.count) {
                for f in 0..<min(48, e.fracP.count) {
                    let i = b * 48 + f
                    out[i] = log(min(1, max(1e-6, e.beatP[b]))) + log(min(1, max(1e-6, e.fracP[f])))
                }
            }
            for i in max(0, end48)..<max(k, end48) where i < k { out[i] += log(0.01) }
            return out
        }
        func duration48(_ e: ScoreEvent, _ t: String) -> Int? {
            guard t != "other" else { return nil }
            let d = duration(e, tuplet: t) * 48
            return equal(d, d.rounded()) ? Int(d.rounded()) : nil
        }
        func endPenalties(_ e: ScoreEvent) -> (over: [Double], short: [Double]) {
            guard let d = duration48(e, e.tup), d != 0 else { return ([Double](repeating: 0, count: k), [Double](repeating: 0, count: k)) }
            return ((0..<k).map { $0 + d > end48 ? log(0.01) : 0 }, (0..<k).map { $0 + d < end48 ? log(0.02) : 0 })
        }
        if evs.count == 1 {
            let em = emit(evs[0]), end = endPenalties(evs[0])
            return (0..<k).map { em[$0] + end.over[$0] + end.short[$0] }.max()
        }
        let choices = evs.map { e -> [String] in
            var ts = ["none", "3/2"]
            if !ts.contains(e.tup) { ts.append(e.tup) }
            return ts.filter { duration48(e, $0).map { $0 != 0 } ?? false }
        }
        var score = emit(evs[0])
        var backs: [[(Int, Int)]] = []
        for i in 1..<evs.count {
            let previous = evs[i - 1], em = emit(evs[i])
            var prefix = score, suffix = score
            var prefixArg = Array(0..<k), suffixArg = Array(0..<k)
            for j in 1..<k {
                if score[j] >= prefix[j - 1] { prefix[j] = score[j]; prefixArg[j] = j }
                else { prefix[j] = prefix[j - 1]; prefixArg[j] = prefixArg[j - 1] }
            }
            for j in stride(from: k - 2, through: 0, by: -1) {
                if score[j] >= suffix[j + 1] { suffix[j] = score[j]; suffixArg[j] = j }
                else { suffix[j] = suffix[j + 1]; suffixArg[j] = suffixArg[j + 1] }
            }
            var best = [Double](repeating: neg, count: k), back = [(Int, Int)](repeating: (0, 0), count: k)
            for (c, t) in choices[i - 1].enumerated() {
                guard let d = duration48(previous, t), d > 0, d < k else { continue }
                let tl: Double
                if previous.tupP.isEmpty { tl = t == previous.tup ? 0 : log(0.05) }
                else { tl = log(max(1e-6, previous.tupP[tuplets.firstIndex(of: t) ?? 0])) }
                for j in 0..<k {
                    if j >= d {
                        let value = score[j - d] + tl
                        if value > best[j] { best[j] = value; back[j] = (j - d, c) }
                    }
                    if j > d {
                        let value = prefix[j - d - 1] + tl + log(0.02)
                        if value > best[j] { best[j] = value; back[j] = (prefixArg[j - d - 1], c) }
                    }
                    if !strict {
                        let lo = max(0, j - d + 1)
                        var value = suffix[lo] + tl + log(0.02), source = suffixArg[lo]
                        let same = score[j] + tl + log(0.05)
                        if same > value { value = same; source = j }
                        if value > best[j] { best[j] = value; back[j] = (source, c) }
                    }
                }
            }
            score = zip(best, em).map(+)
            backs.append(back)
        }
        let end = endPenalties(evs.last!)
        score = zip(score, end.over).map(+)
        var state = argmax(score)
        let total = score[state] + end.short[state]
        var states = [state], picks: [Int] = []
        for back in backs.reversed() { let (prior, choice) = back[state]; picks.append(choice); states.append(prior); state = prior }
        states.reverse(); picks.reverse()
        for i in evs.indices {
            evs[i].onset = Double(states[i]) / 48; evs[i].onsetP = 1
            if i < picks.count, choices[i].indices.contains(picks[i]) { evs[i].tup = choices[i][picks[i]] }
        }
        return total
    }

    static func voices(_ events: [ScoreEvent], spacing: Double, singleStaffPart: Bool, barLength: Double, scores: inout [Double]) -> [Int: [ScoreEvent]] {
        var result = Dictionary(grouping: events.sorted { $0.x < $1.x }, by: \.voice)
        let voiceCount = result.count
        for voice in result.keys.sorted() {
            let evs = result[voice]!
            var timedRoots: [ScoreEvent] = []
            for e in evs where e.kind == "note" && e.grace == "none" && !e.chord && e.onset != nil && e.onsetP >= 0.6 {
                let near = timedRoots.contains { r in
                    abs(r.x - e.x) <= 0.35 * spacing && (r.onset! * 48).rounded(.toNearestOrEven) == (e.onset! * 48).rounded(.toNearestOrEven) &&
                    r.typ == e.typ && r.dots == e.dots && r.tup == e.tup && (r.step != e.step || r.octave != e.octave || r.alter != e.alter)
                }
                if near { e.chord = true } else { timedRoots.append(e) }
            }
            let roots = evs.filter { $0.kind == "note" && $0.grace == "none" && !$0.chord }
            var members: [ObjectIdentifier: [ScoreEvent]] = [:], order: [ScoreEvent] = []
            for e in evs {
                if e.kind == "note", e.chord, e.grace == "none" {
                    if let root = roots.filter({ abs($0.x - e.x) <= 1.5 * spacing }).min(by: { abs($0.x - e.x) < abs($1.x - e.x) }) {
                        members[ObjectIdentifier(root), default: []].append(e); continue
                    }
                    e.chord = false
                }
                order.append(e)
            }
            if let score = decode(order, strict: singleStaffPart && voiceCount == 1, barLength: barLength) { scores.append(score) }
            var out: [ScoreEvent] = [], cursor = 0.0
            for e in order {
                e.dur = e.grace == "none" ? duration(e) : 0
                if e.grace == "none", let onset = e.onset, e.onsetP >= 0.6 {
                    let at = (onset * 48).rounded(.toNearestOrEven) / 48
                    if !equal(at, cursor) { let gap = ScoreEvent(x: e.x - 0.01, kind: "gap"); gap.voice = e.voice; gap.dur = at - cursor; out.append(gap); cursor = at }
                }
                out.append(e); cursor += e.dur
                for m in members[ObjectIdentifier(e)] ?? [] { m.dur = e.dur; m.tup = e.tup; out.append(m) }
            }
            var run: [ScoreEvent] = [], nominal = 0.0, target = 0.0
            func close() { if run.count > 1 { run.last?.tupletMark = "stop" } else { run.first?.tupletMark = "" } }
            for e in out where !e.chord && e.grace == "none" {
                if ["none", "other"].contains(e.tup) { close(); run = []; nominal = 0; target = 0; continue }
                let ratio = e.tup.split(separator: "/").compactMap { Double($0) }
                guard ratio.count == 2 else { continue }
                if run.isEmpty || run[0].tup != e.tup { close(); run = [e]; nominal = 0; target = ratio[0] * (quarters[e.typ] ?? 1); e.tupletMark = "start" }
                else { run.append(e) }
                nominal += (quarters[e.typ] ?? 1) * (2 - pow(0.5, Double(e.dots)))
                if nominal + 1e-8 >= target { close(); run = []; nominal = 0; target = 0 }
            }
            close(); result[voice] = out
        }
        return result
    }
}
